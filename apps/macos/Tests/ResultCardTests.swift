import AppKit
import SwiftUI

@main
struct ResultCardTests {
    static func card(
        job: UInt64 = 10, index: UInt32 = 0, status: String = "published",
        phase: String = "finished", progress: Double? = nil, input: UInt64? = 94,
        output: UInt64? = 85, path: String? = "/tmp/фото.plims-1.webp", error: String? = nil
    ) -> CardItem {
        CardItem(
            jobID: job, index: index, source: "/tmp/фото.png", phase: phase,
            status: status, progress: progress, inputBytes: input, outputBytes: output,
            destination: path, error: error
        )
    }

    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        var saved = card()
        precondition(saved.id != card(job: 11).id && saved.id != card(index: 1).id)
        precondition(saved.name == "фото.png")
        precondition(saved.resultPath == "/tmp/фото.plims-1.webp")
        precondition(saved.detail == "Ready · 9 B saved" && saved.sizes == "94 B → 85 B")
        precondition(card(output: 204).detail == "Ready · 110 B larger")
        precondition(card(output: 94).detail == "Ready · Same size")
        precondition(card(input: nil).sizes == nil && card(input: 0).sizes == "0 B → 85 B")
        precondition(card(input: .max, output: 1).detail.contains((UInt64.max - 1).formatted()))
        precondition(card(input: 100, output: 60).change == "−40 B (−40%)")
        precondition(card(input: 100, output: 105).change == "+5 B (+5%)")
        precondition(card(input: 100, output: 100).change == "0 B (0%)")
        precondition(card(input: 0, output: 100).change == "+100 B")
        precondition(card(input: .max, output: 0).change?.hasSuffix("(−100%)") == true)
        saved.inputFormat = .png
        saved.inputWidth = 3000
        saved.inputHeight = 1500
        saved.outputFormat = .webp
        saved.outputWidth = 1920
        saved.outputHeight = 960
        precondition(saved.dimensions == "PNG 3000×1500 → WebP 1920×960")
        let active = card(status: "pending", phase: "processing", progress: 0.25)
        precondition(active.pending && active.fraction == 0.25 && active.resultPath == nil)
        for value in [Double.nan, .infinity, -0.5, 1.01] {
            precondition(card(status: "pending", progress: value).fraction == nil)
        }
        for (phase, label) in [
            ("queued", "Queued"), ("inspecting", "Inspecting image"),
            ("processing", "Processing image"), ("verifying", "Verifying output"),
            ("committing", "Saving image")
        ] {
            let item = card(status: "pending", phase: phase, input: nil)
            precondition(item.detail == label && item.fraction == nil && item.sizes == nil)
        }
        let failed = card(status: "failed", error: "corrupt_media")
        let cancelled = card(status: "cancelled")
        let skipped = card(status: "skipped")
        let background = card(status: "failed", error: "background_required")
        precondition(failed.detail == "Failed · Damaged image data")
        precondition(cancelled.detail == "Cancelled")
        precondition(skipped.detail == "Skipped · No space saved")
        precondition(background.detail.contains("Choose a background"))
        for path in [nil, "", "/", "image.webp", "/a\0b"] {
            let malformed = card(path: path)
            precondition(malformed.resultPath == nil && malformed.detail.hasPrefix("Failed"))
        }
        // Old output metadata must never advertise an unpublished candidate.
        for item in [active, failed, cancelled, skipped, background] {
            precondition(item.resultPath == nil && item.sizes == "94 B" && item.change == nil)
            if !item.pending { precondition(item.fraction == nil) }
        }
        try await checkThumbnails()
        try await checkFileActions()
        try await checkReruns()
        let large = card(input: 32 * 1024 * 1024, output: 64 * 1024 * 1024)
        for item in [saved, active, failed, cancelled, skipped, background, large] {
            for compact in [true, false] {
                let view = ResultCard(
                    item: item, selected: true, compact: compact,
                    buttons: Set(ResultButton.allCases), codecs: imageCapabilities(),
                    select: {}, perform: { _ in }, convert: { _ in }, dragChanged: { _, _, _ in }
                )
                let renderer = ImageRenderer(content: view.frame(width: 388))
                guard let image = renderer.cgImage else { preconditionFailure("Card rendering failed") }
                precondition(image.width == 388 && image.height == (compact ? 56 : 104))
            }
        }
        print("PASS full and compact cards, signed metrics, exclusive save and rename, progress and thumbnails")
    }

    @MainActor
    static func checkReruns() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let journal = folder.appendingPathComponent("journal")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let original = folder.appendingPathComponent("corners.png")
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        try bytes.write(to: original)
        let suite = "org.plims.tests.results.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = DesktopEngine(stateDir: journal.path)
        let model = DesktopModel(bridge: JobBridge(engine: engine), preferences: Preferences(defaults: defaults))
        func next(after prior: CardItem? = nil) async throws -> CardItem {
            let deadline = ContinuousClock.now + .seconds(10)
            while model.items.first?.pending != false || model.items.first?.id == prior?.id {
                precondition(ContinuousClock.now < deadline, "Missing rerun completion")
                try await Task.sleep(for: .milliseconds(10))
            }
            return model.items[0]
        }
        model.setVisible(true)
        model.settings.action = .webReady
        await model.submit([original], dropped: false)
        let webp = try await next()
        precondition(webp.resultPath != nil && webp.dimensions == "PNG 3×2 → WebP 3×2")
        model.perform(.quickLook, on: webp)
        precondition(model.previewURL?.path == webp.resultPath)
        model.perform(.quickLook, on: webp)
        precondition(model.previewURL == nil)
        model.convert(webp, to: model.settings.codecs.first { $0.format == .png }!)
        let png = try await next(after: webp)
        precondition(png.outputFormat == .png && png.source == original.path && model.items.count == 1)
        precondition(model.options(for: png).geometry == .fit(width: 1920, height: 1920))
        precondition(files.fileExists(atPath: webp.resultPath!))
        model.perform(.edit, on: png)
        precondition(model.editingItem == png)
        model.editingItem = nil
        var invalid = model.options(for: png)
        invalid.format = .jpeg
        invalid.background = nil
        model.rerun(png, options: invalid)
        let failure = try await next(after: png)
        precondition(failure.error == "background_required" && model.items.last == png)
        precondition(files.fileExists(atPath: png.resultPath!))
        model.perform(.dismiss, on: failure)
        model.perform(.quickLook, on: failure)
        precondition(model.previewURL == nil && model.items == [png])
        model.restoreLast()
        precondition(model.items.first == failure)
        model.perform(.dismiss, on: failure)
        model.perform(.reset, on: png)
        let reset = try await next(after: png)
        precondition(reset.outputFormat == .webp && model.options(for: reset).action == .webReady)
        model.perform(.retry, on: reset)
        let retry = try await next(after: reset)
        precondition(retry.outputFormat == .webp && retry.resultPath != reset.resultPath)
        let untouched = try Data(contentsOf: original)
        precondition(untouched == bytes)
        await model.shutdown()
        print("PASS result command routing, original-source reruns, previous export retention and reset")
    }

    static func checkFileActions() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let data = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        let result = folder.appendingPathComponent("export.png")
        let copy = folder.appendingPathComponent("copy.png")
        let competing = folder.appendingPathComponent("other.png")
        let competitor = Data("unchanged".utf8)
        try data.write(to: result)
        try competitor.write(to: competing)
        let saved = card(output: UInt64(data.count), path: result.path)
        let actions = ResultFiles.shared
        try await actions.save(saved, to: copy)
        for conflict in [result, competing, copy] {
            do {
                try await actions.save(saved, to: conflict)
                preconditionFailure("Replaced a file")
            } catch is CocoaError {}
        }
        for stem in ["other", "../escape", "/absolute", "sub/file", "  ", ".hidden", "a\0b"] {
            do {
                _ = try await actions.rename(saved, stem: stem)
                preconditionFailure("Accepted an unsafe or existing name")
            } catch is CocoaError {}
        }
        let renamed = try await actions.rename(saved, stem: "новое имя")
        precondition(renamed.lastPathComponent == "новое имя.png" && !files.fileExists(atPath: result.path))
        try files.createSymbolicLink(at: result, withDestinationURL: renamed)
        do {
            try await actions.save(saved, to: folder.appendingPathComponent("alias.png"))
            preconditionFailure("Followed a replacement symlink")
        } catch is CocoaError {}
        let entries = try files.contentsOfDirectory(atPath: folder.path)
        precondition(entries.count == 4 && !entries.contains { $0.hasSuffix(".part") })
        let copied = try Data(contentsOf: copy)
        let output = try Data(contentsOf: renamed)
        let existing = try Data(contentsOf: competing)
        precondition(copied == data && output == data && existing == competitor)
    }

    static func checkThumbnails() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let fixture = URL(fileURLWithPath: "specs/fixtures/corners.png")
        let path = folder.appendingPathComponent("фото.plims-1.png")
        try files.copyItem(at: fixture, to: path)
        let loader = CardThumbnailLoader.shared
        let preview = await loader.load(card(output: 94, path: path.path))
        precondition(preview?.width == 3 && preview?.height == 2)
        let rotated = URL(fileURLWithPath: "specs/fixtures/rotated.jpg")
        let rotatedBytes = try files.attributesOfItem(atPath: rotated.path)[.size] as! UInt64
        let jpeg = await loader.load(card(output: rotatedBytes, path: rotated.path))
        precondition(jpeg?.width == 96 && jpeg?.height == 48)
        let link = folder.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: path)
        for skipped in [
            card(status: "failed", output: 94, path: path.path),
            card(output: 94, path: link.path),
            card(output: 93, path: path.path),
            card(output: .max, path: path.path),
            card(output: 8, path: URL(fileURLWithPath: "specs/fixtures/corrupt.png").path),
            card(output: 33, path: URL(fileURLWithPath: "specs/fixtures/oversize.png").path),
        ] {
            let invalid = await loader.load(skipped)
            precondition(invalid == nil)
        }
        if let webp = CommandLine.arguments.dropFirst().first {
            let bytes = try files.attributesOfItem(atPath: webp)[.size] as! UInt64
            let image = await loader.load(card(output: bytes, path: webp))
            precondition(image?.width == 96 && image?.height == 48)
        }
    }
}
