import AVFoundation

/// Keep all test writes, including damaged inputs, in a disposable directory.
/// Copy pre-encoded samples so a Mac without an encoder can exercise probing.
struct VideoFixtures {
    let mixed: URL
    let image: URL
    let silent: URL
    let rotated: URL
    let corrupt: URL
    let hdr: URL
    let long: URL

    static func make(in folder: URL) async throws -> Self {
        let mixed = folder.appendingPathComponent("mixed", isDirectory: true)
        let clips = Self(
            mixed: mixed, image: mixed.appendingPathComponent("small.png"),
            silent: mixed.appendingPathComponent("silent.mp4"), rotated: mixed.appendingPathComponent("rotated.mov"),
            corrupt: folder.appendingPathComponent("corrupt.mp4"), hdr: folder.appendingPathComponent("hdr.mov"),
            long: folder.appendingPathComponent("long.mp4")
        )
        let source = URL(fileURLWithPath: "specs/fixtures", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: mixed, withIntermediateDirectories: true)
        try files.copyItem(at: source.appendingPathComponent("small.png"), to: clips.image)
        for url in [clips.silent, clips.rotated, clips.hdr, clips.long] {
            try files.copyItem(at: source.appendingPathComponent("video/\(url.lastPathComponent)"), to: url)
        }
        try Data(contentsOf: clips.silent).prefix(40).write(to: clips.corrupt, options: .withoutOverwriting)
        try await clips.checkInputs()
        return clips
    }

    struct Info {
        let width, height, audioCount: Int
        let duration, audioDuration, audioStart: Double
        let codec, audioCodec, transfer, primaries: String
        let times: [Double]
    }

    private enum InspectionError: Error { case tracks, samples }

    /// Read the encoded sample timestamps directly, independently of the
    /// production probe. This also works when hardware decoding is unavailable.
    static func inspect(_ url: URL) async throws -> Info {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        let video = tracks.filter { $0.mediaType == .video }
        let audio = tracks.filter { $0.mediaType == .audio }
        guard video.count == 1 else { throw InspectionError.tracks }
        let track = video[0]
        let (size, transform, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        guard let format = formats.first else { throw InspectionError.tracks }
        let display = size.applying(transform)
        let audioRange = try await audio.first?.load(.timeRange) ?? .zero
        let audioFormat = try await audio.first?.load(.formatDescriptions).first

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { throw InspectionError.tracks }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? InspectionError.samples }
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            // Compressed streams can include zero-sample boundary markers.
            if sample.numSamples > 0 { times.append(sample.presentationTimeStamp.seconds) }
        }
        guard reader.status == .completed, !times.isEmpty, times.allSatisfy(\.isFinite) else {
            throw reader.error ?? InspectionError.samples
        }
        return Info(
            width: Int(abs(display.width).rounded()), height: Int(abs(display.height).rounded()), audioCount: audio.count,
            duration: try await asset.load(.duration).seconds, audioDuration: audioRange.duration.seconds,
            audioStart: audioRange.start.seconds, codec: fourCC(format), audioCodec: audioFormat.map(fourCC) ?? "",
            transfer: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String ?? "",
            primaries: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String ?? "",
            times: times.sorted()
        )
    }

    private static func fourCC(_ format: CMFormatDescription) -> String {
        let code = CMFormatDescriptionGetMediaSubType(format).bigEndian
        return withUnsafeBytes(of: code) { String(decoding: $0, as: UTF8.self) }
    }

    private func checkInputs() async throws {
        let portrait = try await Self.inspect(rotated)
        precondition(portrait.width == 180 && portrait.height == 320 && portrait.codec == "avc1")
        precondition(portrait.audioCount == 1 && portrait.audioCodec == "aac " && portrait.audioStart == 0)
        precondition(portrait.audioDuration == 2 && portrait.duration == 2 && portrait.times.count == 60)
        precondition(abs(portrait.times[1] - 1.0 / 60) < 0.001 && abs(portrait.times[2] - 4.0 / 60) < 0.001)
        let landscape = try await Self.inspect(silent)
        precondition(landscape.width == 320 && landscape.height == 180 && landscape.audioCount == 0)
        precondition(landscape.codec == "avc1" && landscape.duration == 2 && landscape.times.count == 60)
        precondition(landscape.primaries == "ITU_R_709_2" && landscape.transfer == "ITU_R_709_2")
        let pq = try await Self.inspect(hdr)
        precondition(pq.codec == "hvc1" && pq.primaries == "ITU_R_2020" && pq.transfer == "SMPTE_ST_2084_PQ")
        let recording = try await Self.inspect(long)
        precondition(recording.duration == 10 && recording.times.count == 300 && recording.width == 640 && recording.height == 360)
    }
}

#if GENERATE_VIDEO_FIXTURES
@main
private struct GenerateVideoFixtures {
    static func main() async throws {
        precondition(CommandLine.arguments.count == 2, "Pass a fresh output directory")
        _ = try await VideoFixtures.make(in: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
    }
}
#endif
