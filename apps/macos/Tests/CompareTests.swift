import AVFoundation
import SwiftUI

@MainActor
enum CompareTests {
    static func run() async throws {
        let fixtures = URL(fileURLWithPath: "specs/fixtures", isDirectory: true)
        let png = fixtures.appendingPathComponent("landscape.png")
        let jpeg = fixtures.appendingPathComponent("rotated.jpg")
        let input = try Data(contentsOf: png)
        guard let (left, right) = await CardThumbnailLoader.shared.pair(
            original: jpeg, saved: png, bytes: UInt64(input.count), geometry: .original
        ) else { preconditionFailure("Missing comparison images") }
        precondition(left.width == 2048 && left.height == 1024 && right.width == left.width)
        let crop = CardThumbnailLoader.still(fixtures.appendingPathComponent("small.png").path,
                                             bytes: nil, limit: 2048, geometry: .crop(width: 400, height: 100))
        precondition(crop?.width == 400 && crop?.height == 100)
        checkWipe(left: left, right: right)
        try await checkQuality(input: input)
        try await checkVideo(fixtures.appendingPathComponent("video/rotated.mov"))
        print("PASS comparison geometry, transparency, stale previews and synchronized movie timeline")
    }

    private static func checkWipe(left: CGImage, right: CGImage) {
        let canvas = CGSize(width: 600, height: 300)
        let zoomed = CompareViewport(canvas: canvas, source: canvas, zoom: 2, pan: CGSize(width: 800, height: -300))
        precondition(zoomed.image == CGRect(x: 0, y: -300, width: 1200, height: 600))
        precondition(zoomed.fraction(at: -10) == 0 && zoomed.fraction(at: 300) == 0.5 && zoomed.fraction(at: 610) == 1)
        let wipe = CompareWipe(original: NSImage(cgImage: left, size: .zero),
                               candidate: NSImage(cgImage: right, size: .zero), zoom: 1)
        let rendered = ImageRenderer(content: wipe.frame(width: 600, height: 300))
        guard let output = rendered.cgImage else { preconditionFailure("Could not draw the wipe") }
        let bitmap = NSBitmapImageRep(cgImage: output)
        let blue = bitmap.colorAt(x: 80, y: 80)!.usingColorSpace(.sRGB)!
        let yellow = bitmap.colorAt(x: 520, y: 220)!.usingColorSpace(.sRGB)!
        precondition(blue.blueComponent > 0.9 && blue.redComponent < 0.1)
        precondition(yellow.greenComponent > 0.9 && yellow.redComponent > 0.9)
        // The middle fifth of the right-hand image is transparent. The visible
        // grid is neutral, without any color leaking from the original.
        let grid = bitmap.colorAt(x: 345, y: 145)!.usingColorSpace(.sRGB)!
        precondition(grid.alphaComponent == 1 && grid.redComponent > 0.5 &&
                     abs(grid.redComponent - grid.greenComponent) < 0.01 &&
                     abs(grid.greenComponent - grid.blueComponent) < 0.01)
    }

    private static func checkQuality(input: Data) async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let path = folder.appendingPathComponent("photo.png")
        try input.write(to: path)
        var options = ImageOptions()
        options.action = .convert
        options.format = .webp
        options.fit = FitOptions()
        let preview = try await renderComparison(original: path, options: options)
        precondition(preview.image.size == CGSize(width: 1280, height: 640) && preview.estimatedBytes > 0)
        var first: CheckedContinuation<Void, Never>?
        var cancelled = false
        var renders: [UInt8] = []
        let session = CompareSession(original: path, saved: path, options: options, bytes: UInt64(input.count)) { url, selection in
            precondition(url == path && selection.fit == options.fit && selection.compression == .custom)
            let quality = selection.quality!
            renders.append(quality)
            if quality == 40 {
                await withCheckedContinuation { first = $0 }
                cancelled = Task.isCancelled
            }
            return ComparisonPreview(image: preview.image, estimatedBytes: UInt64(quality))
        }
        session.changeQuality(40)
        try await DesktopTests.waitUntil { first != nil }
        for value in 41...90 { session.changeQuality(Double(value)) }
        precondition(session.preview == nil)
        try await DesktopTests.waitUntil { session.preview?.estimatedBytes == 90 }
        first?.resume()
        try await DesktopTests.waitUntil { cancelled }
        precondition(session.preview?.estimatedBytes == 90 && session.edited?.quality == 90 && renders == [40, 90])
        session.changeQuality(38)
        session.stop()
        precondition(session.preview == nil && session.edited == nil)
        let entries = try files.contentsOfDirectory(atPath: folder.path)
        let unchanged = try Data(contentsOf: path)
        precondition(entries == ["photo.png"] && unchanged == input)
    }

    private static func checkVideo(_ url: URL) async throws {
        let bytes = UInt64(try Data(contentsOf: url).count)
        let (timeline, picture) = try await CompareVideo.playback(original: url, saved: url, bytes: bytes)
        let player = AVPlayer()
        let hosted = NSHostingView(rootView: ComparePlayer(player: player).frame(width: 360, height: 320))
        hosted.layoutSubtreeIfNeeded()
        precondition(hosted.fittingSize == CGSize(width: 360, height: 320))
        let tracks = try await timeline.load(.tracks)
        precondition(tracks.count == 2 && tracks.allSatisfy { $0.mediaType == .video })
        for track in tracks {
            let range = try await track.load(.timeRange)
            precondition(range.start == .zero && range.duration.seconds == 2)
        }
        precondition(picture.renderSize == CGSize(width: 360, height: 320))
        let instruction = picture.instructions.first as? AVVideoCompositionInstruction
        precondition(instruction?.layerInstructions.count == 2)
    }
}
