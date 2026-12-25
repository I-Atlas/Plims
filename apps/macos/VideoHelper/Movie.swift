import AVFoundation

struct VideoInfo: Encodable {
    let width, height: Int
    let durationMs: UInt64
    let rotation: Int
    let fps: Double
    let variable, hdr: Bool
    let codec: String
    let audio: String?
    let color: String?
}

struct Movie {
    struct Audio {
        let track: AVAssetTrack
        let format: CMFormatDescription
        let range: CMTimeRange
        let codec: String
        let channels: UInt32

        init(_ track: AVAssetTrack) async throws {
            let (formats, range) = try await track.load(.formatDescriptions, .timeRange)
            guard formats.count == 1, let format = formats.first,
                  let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  (1...8).contains(description.mChannelsPerFrame),
                  (8_000...192_000).contains(description.mSampleRate)
            else { throw Failure.streams }
            self.track = track
            self.format = format
            self.range = range
            channels = description.mChannelsPerFrame
            codec = Movie.codec(format)
        }
    }

    let asset: AVURLAsset
    let video: AVAssetTrack
    let range: CMTimeRange
    let timeScale: CMTimeScale
    let transform: CGAffineTransform
    let audio: Audio?
    let info: VideoInfo
    let colorTags: [String: String]

    init(url: URL) async throws {
        // Reject playlists and external references, including legacy alias data
        // references. Never select a parser based solely on a name or extension.
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw Failure.unsupported }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              ["ftyp", "moov", "mdat", "wide", "free"].contains(String(decoding: header[4..<8], as: UTF8.self))
        else { throw Failure.unsupported }
        let mp4 = header[4..<8].elementsEqual("ftyp".utf8) && !header[8..<12].elementsEqual("qt  ".utf8)
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetOverrideMIMETypeKey: mp4 ? "video/mp4" : "video/quicktime",
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
        let (tracks, duration, protected) = try await asset.load(.tracks, .duration, .hasProtectedContent)
        guard !protected, let video = tracks.first(where: { $0.mediaType == .video }) else {
            throw Failure.unsupported
        }
        let audioTrack = tracks.first(where: { $0.mediaType == .audio })
        let characteristics = try await video.load(.mediaCharacteristics)
        guard tracks.count == (audioTrack == nil ? 1 : 2),
              !characteristics.contains(.containsAlphaChannel) else { throw Failure.streams }
        for track in tracks {
            guard try await track.load(.isSelfContained) else { throw Failure.unsupported }
        }
        let (formats, range, size, transform, rate, scale) = try await video.load(
            .formatDescriptions, .timeRange, .naturalSize, .preferredTransform, .nominalFrameRate, .naturalTimeScale
        )
        guard formats.count == 1, let format = formats.first else { throw Failure.streams }
        let coded = CMVideoFormatDescriptionGetDimensions(format)
        guard (0.001...86_400).contains(duration.seconds), (0.001...86_400).contains(range.duration.seconds),
              (1...4096).contains(coded.width), (1...4096).contains(coded.height),
              coded.width * coded.height <= 9_000_000, (0...240.1).contains(rate), scale > 0
        else { throw Failure.limit }
        guard size == CGSize(width: Int(coded.width), height: Int(coded.height)) else { throw Failure.streams }
        let rotation = try Self.rotation(transform)
        let display = CGRect(origin: .zero, size: size).applying(transform)
        let tags = Self.colors(format)
        let hdr = characteristics.contains(.containsHDRVideo)
            || tags[AVVideoTransferFunctionKey] == AVVideoTransferFunction_SMPTE_ST_2084_PQ
            || tags[AVVideoTransferFunctionKey] == AVVideoTransferFunction_ITU_R_2100_HLG
        let audio: Audio?
        if let audioTrack { audio = try await Audio(audioTrack) }
        else { audio = nil }
        self.asset = asset
        self.video = video
        self.range = range
        self.timeScale = scale
        self.transform = transform
        self.audio = audio
        colorTags = tags
        info = VideoInfo(
            width: Int(display.width.rounded()), height: Int(display.height.rounded()),
            durationMs: UInt64((duration.seconds * 1000).rounded()), rotation: rotation,
            fps: Double(rate), variable: Self.variableRate(video, range: range), hdr: hdr,
            codec: Self.codec(format), audio: audio?.codec,
            color: tags.isEmpty ? nil : tags.keys.sorted().compactMap { tags[$0] }.joined(separator: " / ")
        )
    }

    private static func codec(_ format: CMFormatDescription) -> String {
        switch CMFormatDescriptionGetMediaSubType(format) {
        case kCMVideoCodecType_H264: "h264"
        case kCMVideoCodecType_HEVC: "hevc"
        case kAudioFormatMPEG4AAC: "aac"
        case let type:
            withUnsafeBytes(of: type.bigEndian) { bytes in
                bytes.allSatisfy { (32...126).contains($0) }
                    ? String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    : "unknown"
            }
        }
    }

    private static func colors(_ format: CMFormatDescription) -> [String: String] {
        let pairs = [
            (AVVideoColorPrimariesKey, kCMFormatDescriptionExtension_ColorPrimaries),
            (AVVideoTransferFunctionKey, kCMFormatDescriptionExtension_TransferFunction),
            (AVVideoYCbCrMatrixKey, kCMFormatDescriptionExtension_YCbCrMatrix)
        ]
        var tags: [String: String] = [:]
        for (key, field) in pairs {
            tags[key] = CMFormatDescriptionGetExtension(format, extensionKey: field) as? String
        }
        return tags
    }

    private static func rotation(_ transform: CGAffineTransform) throws -> Int {
        switch (transform.a, transform.b, transform.c, transform.d) {
        case (1, 0, 0, 1): 0
        case (0, 1, -1, 0): 90
        case (-1, 0, 0, -1): 180
        case (0, -1, 1, 0): 270
        default: throw Failure.streams
        }
    }

    // Sample the presentation timeline without decoding frames. Bound this
    // approximation so that a preview never scans an entire long recording.
    private static func variableRate(_ track: AVAssetTrack, range: CMTimeRange) -> Bool {
        var minimum = Double.infinity, maximum = 0.0
        for offset in [0.0, 0.5, 0.9] {
            let time = range.start + CMTimeMultiplyByFloat64(range.duration, multiplier: offset)
            guard let cursor = track.makeSampleCursor(presentationTimeStamp: time) else { continue }
            for _ in 0..<128 {
                let previous = cursor.presentationTimeStamp
                guard cursor.stepInPresentationOrder(byCount: 1) == 1 else { break }
                let interval = cursor.presentationTimeStamp - previous
                minimum = min(minimum, interval.seconds)
                maximum = max(maximum, interval.seconds)
                if maximum - minimum > 1.01 / Double(interval.timescale) { return true }
            }
        }
        return false
    }
}
