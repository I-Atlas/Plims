import AVFoundation

/// Both pictures are rendered on one timeline. Seeking, pausing and replaying
/// never require synchronizing independent player clocks or audio tracks.
enum CompareVideo {
    private struct Clip {
        // A track holds a weak reference to its asset until inserted.
        let asset: AVURLAsset
        let track: AVAssetTrack
        let range: CMTimeRange
        let transform: CGAffineTransform
        let display: CGRect
        let fps: Float

        init(_ url: URL, bytes: UInt64?) async throws {
            guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
                  let count = attributes.fileSize, (12...32 * 1024 * 1024 * 1024).contains(count),
                  bytes == nil || bytes == UInt64(count) else { throw CocoaError(.fileReadCorruptFile) }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let header = try file.read(upToCount: 12), header.count == 12,
                  ["ftyp", "moov", "mdat", "wide", "free"].contains(String(decoding: header[4..<8], as: UTF8.self))
            else { throw CocoaError(.fileReadCorruptFile) }
            let mp4 = header[4..<8].elementsEqual("ftyp".utf8) && !header[8..<12].elementsEqual("qt  ".utf8)
            let asset = AVURLAsset(url: url, options: [
                AVURLAssetOverrideMIMETypeKey: mp4 ? "video/mp4" : "video/quicktime",
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                AVURLAssetShouldSupportAliasDataReferencesKey: false,
                AVURLAssetPreferPreciseDurationAndTimingKey: true
            ])
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard tracks.count == 1, let track = tracks.first, try await track.load(.isSelfContained) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let (size, transform, range, fps) = try await track.load(
                .naturalSize, .preferredTransform, .timeRange, .nominalFrameRate
            )
            let display = CGRect(origin: .zero, size: size).applying(transform)
            guard (1...4096).contains(display.width), (1...4096).contains(display.height),
                  display.width * display.height <= 9_000_000, (0.001...86_400).contains(range.duration.seconds)
            else { throw CocoaError(.fileReadCorruptFile) }
            self.asset = asset
            self.track = track
            self.range = range
            self.transform = transform
            self.display = display
            self.fps = fps
        }
    }

    static func playback(original: URL, saved: URL, bytes: UInt64) async throws -> (AVComposition, AVVideoComposition) {
        let left = try await Clip(original, bytes: nil)
        try Task.checkCancellation()
        let right = try await Clip(saved, bytes: bytes)
        try Task.checkCancellation()

        let composition = AVMutableComposition()
        defer { withExtendedLifetime((left.asset, right.asset)) {} }
        let range = CMTimeRangeGetIntersection(left.range, otherRange: right.range)
        guard range.duration > .zero else { throw CocoaError(.fileReadCorruptFile) }
        let scale = min(1, 960 / max(left.display.width, left.display.height))
        let width = max(2, floor(left.display.width * scale / 2) * 2)
        let height = max(2, floor(left.display.height * scale / 2) * 2)

        var layers: [AVVideoCompositionLayerInstruction] = []
        for (index, clip) in [left, right].enumerated() {
            guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CocoaError(.fileReadCorruptFile) }
            try track.insertTimeRange(range, of: clip.track, at: .zero)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            let transform = clip.transform
                .concatenating(.init(translationX: -clip.display.minX, y: -clip.display.minY))
                .concatenating(.init(scaleX: width / clip.display.width, y: height / clip.display.height))
                .concatenating(.init(translationX: CGFloat(index) * width, y: 0))
            layer.setTransform(transform, at: .zero)
            layers.append(layer)
        }
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: range.duration)
        instruction.layerInstructions = layers
        let video = AVMutableVideoComposition()
        video.renderSize = CGSize(width: width * 2, height: height)
        video.frameDuration = CMTime(value: 1, timescale: Int32(max(30, min(60, max(left.fps, right.fps).rounded(.up)))))
        video.instructions = [instruction]
        return (composition, video)
    }
}
