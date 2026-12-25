import AVFoundation

private let decodedVideo: [String: any Sendable] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    AVVideoAllowWideColorKey: true
]

private let decodedAudio: [String: any Sendable] = [AVFormatIDKey: kAudioFormatLinearPCM]

/// Drive both inputs on one worker and honor writer backpressure. A bounded
/// lookahead lets the final retained frame cover the original video timeline.
private struct Track {
    let source: AVAssetReaderTrackOutput
    let sink: AVAssetWriterInput
    var finished = false
    var count = 0

    init(
        reader: AVAssetReader, writer: AVAssetWriter, track: AVAssetTrack,
        decode: [String: Any]?, encode: [String: Any]?,
        hint: CMFormatDescription? = nil, transform: CGAffineTransform? = nil, timeScale: CMTimeScale? = nil
    ) throws {
        source = AVAssetReaderTrackOutput(track: track, outputSettings: decode)
        source.alwaysCopiesSampleData = false
        if let encode, !writer.canApply(outputSettings: encode, forMediaType: track.mediaType) {
            throw Failure.encode
        }
        sink = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: encode, sourceFormatHint: hint)
        if let transform { sink.transform = transform }
        if let timeScale { sink.mediaTimeScale = timeScale }
        guard reader.canAdd(source), writer.canAdd(sink) else { throw Failure.encode }
        reader.add(source)
        writer.add(sink)
    }

    var ready: Bool { !finished && sink.isReadyForMoreMediaData }

    mutating func append(_ sample: CMSampleBuffer?) throws {
        guard let sample else {
            sink.markAsFinished()
            finished = true
            return
        }
        guard sink.append(sample) else { throw Failure.encode }
        count += 1
    }
}

/// Keep the first presentation timestamp in each interval. Splitting on a
/// fixed grid avoids cumulative drift for fractional and variable rates.
struct FrameSchedule {
    let rate: UInt32?
    let range: CMTimeRange
    private var lastInterval: Int64?

    init(rate: UInt32?, range: CMTimeRange) {
        self.rate = rate
        self.range = range
    }

    mutating func accepts(_ time: CMTime) -> Bool {
        guard let rate else { return true }
        let interval = CMTimeConvertScale(time - range.start, timescale: Int32(rate), method: .roundTowardNegativeInfinity)
        if let lastInterval, interval.value <= lastInterval { return false }
        lastInterval = interval.value
        return true
    }
}

/// Walk the original presentation timestamps again at verification time.
/// This checks for drift without keeping a recording-sized frame table.
struct SourceTimeline {
    private var cursor: AVSampleCursor?
    private var schedule: FrameSchedule

    init(_ plan: Plan) {
        let movie = plan.movie
        cursor = movie.video.makeSampleCursor(presentationTimeStamp: movie.range.start)
        schedule = FrameSchedule(rate: plan.options.fps, range: movie.range)
    }

    mutating func next() -> CMTime? {
        while let current = cursor {
            let pts = current.presentationTimeStamp
            if current.stepInPresentationOrder(byCount: 1) != 1 { cursor = nil }
            if pts >= schedule.range.start, pts < schedule.range.end, schedule.accepts(pts) { return pts }
        }
        return nil
    }
}

private struct FrameFilter {
    var schedule: FrameSchedule
    var frame: CMSampleBuffer?

    mutating func consume(_ sample: CMSampleBuffer?, to track: inout Track) throws {
        guard schedule.rate != nil else {
            try track.append(sample)
            return
        }
        guard let sample else {
            guard let frame else {
                try track.append(nil)
                return
            }
            // Dropping the last input frames must not shorten the track.
            let pts = frame.presentationTimeStamp
            var timing = CMSampleTimingInfo(duration: schedule.range.end - pts, presentationTimeStamp: pts,
                                            decodeTimeStamp: .invalid)
            var last: CMSampleBuffer?
            guard timing.duration > .zero,
                  CMSampleBufferCreateCopyWithNewTiming(
                    allocator: nil, sampleBuffer: frame, sampleTimingEntryCount: 1,
                    sampleTimingArray: &timing, sampleBufferOut: &last
                  ) == noErr, let last else { throw Failure.encode }
            try track.append(last)
            try track.append(nil)
            return
        }
        guard schedule.accepts(sample.presentationTimeStamp) else { return }
        if let frame { try track.append(frame) }
        frame = sample
    }
}

extension Plan {
    func encode(to url: URL, using encoder: Encoder) async throws -> Int {
        let reader = try AVAssetReader(asset: movie.asset)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        } catch { throw Self.writeFailure(error, fallback: .write) }
        writer.directoryForTemporaryFiles = url.deletingLastPathComponent()
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        var video = try Track(
            reader: reader, writer: writer, track: movie.video, decode: decodedVideo,
            encode: videoSettings(encoder), transform: outputTransform, timeScale: movie.timeScale
        )
        var sound: Track?
        if let audio {
            let convert = options.audio == .aac
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: audio.channels,
                AVSampleRateKey: 48_000, AVEncoderBitRateKey: 96_000 * audio.channels
            ]
            let decode = convert ? decodedAudio : nil
            sound = try Track(
                reader: reader, writer: writer, track: audio.track,
                decode: decode, encode: convert ? settings : nil,
                hint: convert ? nil : audio.format
            )
        }
        guard writer.startWriting() else { throw Self.writeFailure(writer.error) }
        guard reader.startReading() else { throw Failure.corrupt }
        writer.startSession(atSourceTime: .zero)
        var filter = FrameFilter(schedule: FrameSchedule(rate: options.fps, range: movie.range))
        var progress = -1
        do {
            while !video.finished || sound?.finished == false {
                guard writer.status == .writing else { throw Failure.encode }
                guard reader.status != .failed else { throw Failure.corrupt }
                if !video.ready && sound?.ready != true {
                    try await Task.sleep(for: .milliseconds(2))
                    continue
                }
                try autoreleasepool {
                    if video.ready {
                        let sample = video.source.copyNextSampleBuffer()
                        // A size search has no known pass count. Leave progress
                        // indeterminate instead of restarting at 0% on retries.
                        if let sample, options.fit == nil {
                            let seconds = sample.presentationTimeStamp.seconds
                            guard seconds.isFinite else { throw Failure.corrupt }
                            let percent = Int(min(99, max(0, seconds * 100_000 / Double(movie.info.durationMs))))
                            if percent > progress {
                                progress = percent
                                emit(["progress": percent])
                            }
                        }
                        try filter.consume(sample, to: &video)
                    }
                    if sound?.ready == true {
                        let sample = sound?.source.copyNextSampleBuffer()
                        if sample?.numSamples != 0 { try sound?.append(sample) }
                    }
                }
            }
        } catch Failure.encode { throw Self.writeFailure(writer.error) }
        guard reader.status == .completed, video.count > 0, sound?.count != 0 else { throw Failure.corrupt }
        let end = max(movie.range.end, audio?.range.end ?? .zero)
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw Self.writeFailure(writer.error) }
        return video.count
    }

    private static func writeFailure(_ error: Error?, fallback: Failure = .encode) -> Failure {
        guard let error = error as NSError? else { return fallback }
        if (error.domain == AVFoundationErrorDomain && error.code == AVError.diskFull.rawValue)
            || (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError)
            || (error.domain == NSPOSIXErrorDomain && error.code == ENOSPC) { return .full }
        return fallback
    }

    /// Reopen independently and decode all tracks before Rust may stage the
    /// output. Compare the actual number of frames sent, even for VFR input.
    func verify(_ candidate: Movie, frames: Int) throws {
        let info = candidate.info
        guard info.width == width, info.height == height, info.codec == options.codec.rawValue,
              info.rotation == movie.info.rotation, !info.hdr,
              movie.colorTags.allSatisfy({ candidate.colorTags[$0.key] == $0.value }),
              abs((candidate.range.start - movie.range.start).seconds) <= 0.02,
              abs((candidate.range.end - movie.range.end).seconds) <= 0.05,
              info.audio == (audio == nil ? nil : "aac")
        else { throw Failure.verification }
        if let audio {
            guard let other = candidate.audio, audio.channels == other.channels,
                  abs((audio.range.start - other.range.start).seconds) <= 0.05,
                  abs((audio.range.end - other.range.end).seconds) <= 0.05
            else { throw Failure.verification }
        }
        var timeline = SourceTimeline(self)
        for track in [candidate.video, candidate.audio?.track].compactMap({ $0 }) {
            let reader = try AVAssetReader(asset: candidate.asset)
            let video = track.mediaType == .video
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: video ? decodedVideo : decodedAudio)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw Failure.verification }
            reader.add(output)
            guard reader.startReading() else { throw Failure.verification }
            var count = 0
            var previous: CMTime?
            while try autoreleasepool(invoking: {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard sample.numSamples > 0 else { return true }
                let pts = sample.presentationTimeStamp
                guard pts.isNumeric, previous.map({ $0 < pts }) ?? true,
                      !video || sample.imageBuffer != nil else { throw Failure.verification }
                if video {
                    guard let expected = timeline.next(), abs((expected - pts).seconds) <= 0.003 else {
                        throw Failure.verification
                    }
                }
                previous = pts
                count += 1
                return true
            }) {}
            guard reader.status == .completed, count > 0, !video || (frames == count && timeline.next() == nil) else {
                throw Failure.verification
            }
        }
    }
}
