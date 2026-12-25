import Combine
import Foundation

@MainActor
enum BatchModelTests {
    static func run() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let journal = root.appendingPathComponent("journal")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let suite = "org.plims.tests.batch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: defaults)
        preferences.batchLimit = 1
        let bridge = JobBridge(engine: DesktopEngine(stateDir: journal.path))
        let cache = ExportCache(root: root.appending(path: "cache", directoryHint: .isDirectory))
        let desktop = DesktopModel(bridge: bridge, preferences: preferences, cache: cache)
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        var totals = BatchTotals(count: 20, published: 5)
        precondition(totals.remainingSeconds(elapsed: 1) == nil)
        precondition(totals.remainingSeconds(elapsed: 5) == 15)
        totals.cancelled = 1
        precondition(totals.remainingSeconds(elapsed: 8) == nil)
        precondition(DragMonitor.supports([URL(fileURLWithPath: root.path, isDirectory: true)], codecs: desktop.settings.codecs))
        try await checkRouting(desktop, folder: root.appendingPathComponent("route"), bytes: bytes)
        try await checkWorkflow(desktop.batch, folder: root.appendingPathComponent("tree"), bytes: bytes, cache: cache)
        try await checkMixed(desktop.batch, folder: root.appendingPathComponent("mixed"), bytes: bytes, defaults: defaults)
        await desktop.shutdown()
        print("PASS 5/6/30/31 routing, folder discovery, frozen overrides, retry, selected rerun and cache protection")
    }

    private static func checkMixed(_ batch: BatchModel, folder: URL, bytes: Data, defaults: UserDefaults) async throws {
        let files = FileManager.default
        let output = folder.appending(path: "videos", directoryHint: .isDirectory)
        let nested = folder.appendingPathComponent("originals")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        let photo = nested.appendingPathComponent("sample.png")
        let clip = nested.appendingPathComponent("sample.MOV")
        let damaged = Data([0, 0, 0, 20]) + Data("ftypqt  ".utf8)
        try bytes.write(to: photo)
        try damaged.write(to: clip)
        try damaged.write(to: output.appendingPathComponent("earlier.mov"))

        var video = VideoOptions()
        video.container = .mov
        video.directory = output
        video.nameTemplate = "{name}-clip.{ext}"
        let settings = BatchConfiguration(defaults: ImageOptions(), videos: video, preserveFolders: true)
        let presets = [BatchPreset(name: "Both", configuration: settings),
                       BatchPreset(name: "Movie", configuration: settings, scope: .videos),
                       BatchPreset(name: "Still", configuration: settings, scope: .images)]
        batch.preferences.batchPresets = presets
        batch.preferences.recentBatch = settings
        let restored = Preferences(defaults: defaults)
        precondition(restored.batchPresets == presets && restored.recentBatch == settings)
        checkLegacyPresets(defaults: defaults)
        let current = BatchConfiguration(defaults: batch.preferences.imageOptions)
        let movies = restored.batchPresets[1].applying(to: current)
        precondition(movies.effectiveVideo() == video && movies.effective() == current.effective() && !movies.preserveFolders)
        let both = restored.batchPresets[2].applying(to: movies)
        precondition(both.effectiveVideo() == video && both.effective() == settings.effective())
        batch.configuration = restored.batchPresets[0].applying(to: current)
        batch.add([folder])
        try await DesktopTests.waitUntil { !batch.busy }
        precondition(batch.rows.count == 2)
        func row(_ url: URL) -> BatchRow { batch.rows.first { $0.source == url.path }! }
        precondition(row(clip).isVideo && !row(photo).isVideo)
        let expected = row(clip).options(in: settings)
        precondition(expected.video == video && expected.batchRelativeDirectory == "originals")
        precondition(expected.nameTemplate == video.nameTemplate && expected.directory == output)
        batch.selection = Set(batch.rows.map(\.id))
        precondition(batch.selectedCounts == (1, 1))
        var movieEdit = video
        movieEdit.container = .mp4
        movieEdit.nameTemplate = "{name}-edited.{ext}"
        batch.selectedVideoOptions = movieEdit
        precondition(row(photo).override == nil)
        var imageEdit = settings.effective()
        imageEdit.nameTemplate = "{name}-photo.{ext}"
        batch.selectedOptions = imageEdit
        precondition(batch.selectedVideoOptions == movieEdit && batch.selectedOptions == imageEdit)
        batch.selectedVideoOptions = nil
        precondition(row(clip).options(in: settings) == expected && row(photo).override == imageEdit)

        batch.start()
        batch.togglePause()
        batch.configuration.videos = movieEdit
        batch.togglePause()
        try await DesktopTests.waitUntil { !batch.busy }
        precondition(row(clip).submittedOptions == expected && row(clip).result?.status == "failed")
        precondition(row(photo).lastExport == nested.appendingPathComponent("sample-photo.webp").path)
        precondition(batch.totals.published == 1 && batch.totals.failed == 1 && batch.totals.count == 2)
        let originalClip = try Data(contentsOf: clip)
        let originalPhoto = try Data(contentsOf: photo)
        precondition(originalClip == damaged && originalPhoto == bytes)
        batch.remove(batch.selection)
        print("PASS mixed batch presets, per-type edits and independent video failure")
    }

    private static func checkLegacyPresets(defaults: UserDefaults) {
        let key = "Plims.preferences.v1"
        let original = defaults.dictionary(forKey: key)!
        defer { defaults.set(original, forKey: key) }
        var choices = original["recentBatch"] as! [String: Any]
        choices["videos"] = nil
        choices["videoDefaults"] = nil
        let legacy: [String: Any] = [
            "id": UUID().uuidString, "name": "Legacy", "imagesOnly": true, "configuration": choices,
        ]
        choices["videos"] = Data("invalid".utf8)
        defaults.set(["batchPresets": [legacy], "recentBatch": choices], forKey: key)
        let loaded = Preferences(defaults: defaults)
        precondition(loaded.batchPresets.first?.scope == .images && loaded.recentBatch == nil)
    }

    private static func checkRouting(_ desktop: DesktopModel, folder: URL, bytes: Data) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let urls = try (1...31).map { number in
            let url = folder.appendingPathComponent("\(number).png")
            try bytes.write(to: url)
            return url
        }
        var requests: [[URL]] = []
        desktop.onBatch = { urls, _, _ in requests.append(urls) }
        desktop.settings.action = .webReady
        desktop.setVisible(true)
        for count in [5, 6, 30] {
            await desktop.submit(Array(urls.prefix(count)), dropped: true)
            precondition(desktop.items.count == count && desktop.compact == (count >= 6))
            try await DesktopTests.waitUntil { desktop.items.allSatisfy { !$0.pending } }
            precondition(desktop.items.allSatisfy { $0.resultPath != nil })
            desktop.clearFinished()
        }
        precondition(requests.isEmpty)
        let movie = folder.appendingPathComponent("clip.MOV")
        let mixed = [movie, urls[0]]
        precondition(!BatchRouting.hasBatchHint([movie, movie], threshold: 31))
        precondition(BatchRouting.hasBatchHint(mixed.reversed(), threshold: 31))
        await desktop.submit(mixed, dropped: true)
        await desktop.submit(urls, dropped: true)
        let unhintedFolder = URL(fileURLWithPath: folder.path, isDirectory: false)
        await desktop.submit([unhintedFolder], dropped: false)
        desktop.preferences.batchThreshold = 2
        await desktop.submit(Array(urls.prefix(2)), dropped: false)
        precondition(desktop.items.isEmpty && requests == [mixed, urls, [unhintedFolder], Array(urls.prefix(2))])
        desktop.setVisible(false)
        desktop.onBatch = nil

        // Stop after the first page, while the cursor still has work. Verify
        // there are no late rows and a subsequent scan can reuse these paths.
        let batch = desktop.batch
        let cancellation = batch.$rows.dropFirst().sink { page in
            if !page.isEmpty { batch.cancel() }
        }
        batch.add(Array(repeating: urls[0], count: 300))
        try await DesktopTests.waitUntil { !batch.busy }
        cancellation.cancel()
        precondition((1..<300).contains(batch.rows.count) && batch.notice != nil)
        batch.remove(Set(batch.rows.map(\.id)))
        batch.add([urls[0]])
        try await DesktopTests.waitUntil { !batch.busy }
        precondition(batch.rows.count == 1 && batch.rows[0].issue == nil)
        batch.remove([batch.rows[0].id])
    }

    private static func checkWorkflow(_ batch: BatchModel, folder: URL, bytes: Data, cache: ExportCache) async throws {
        let files = FileManager.default
        let nested = folder.appendingPathComponent("фото/set")
        let target = folder.appendingPathComponent("export")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        let top = folder.appendingPathComponent("same.png")
        let child = nested.appendingPathComponent("same.png")
        let alpha = folder.appendingPathComponent("alpha.png")
        let competitor = target.appendingPathComponent("same-web.webp")
        let generated = folder.appendingPathComponent("earlier.plims.webp")
        let unwanted = nested.appendingPathComponent("unwanted.png")
        for url in [top, child, alpha, competitor, generated, unwanted] { try bytes.write(to: url) }
        try files.createSymbolicLink(at: nested.appendingPathComponent("cycle"), withDestinationURL: folder)

        var jpeg = ImageOptions()
        jpeg.action = .convert
        jpeg.format = .jpeg
        jpeg.directory = target
        var web = jpeg
        web.format = .webp
        web.nameTemplate = "{name}-web.{ext}"
        batch.configuration = BatchConfiguration(defaults: jpeg, images: web, preserveFolders: true)
        batch.add([folder, top])
        try await DesktopTests.waitUntil { !batch.busy }
        precondition(batch.rows.count == 6)
        precondition(Set(batch.rows.compactMap(\.issue)) == ["symbolic_link", "duplicate_input"])
        func row(_ url: URL) -> BatchRow { batch.rows.first { $0.source == url.path && $0.issue == nil }! }
        batch.selection = [row(unwanted).id]
        batch.remove(batch.selection)
        precondition(batch.selection.isEmpty && row(child).relativeDirectory == "фото/set")
        var png = jpeg
        png.format = .png
        png.nameTemplate = "{name}-copy.{ext}"
        batch.selection = [row(child).id, row(alpha).id]
        batch.selectedOptions = png
        precondition(row(alpha).override == png && row(child).override == png)
        batch.selection = [row(alpha).id]
        batch.selectedOptions = jpeg
        let transparent = row(alpha)
        let warning = await batch.previews.preview(transparent, options: transparent.options(in: batch.configuration),
                                                   revision: batch.previewRevision)
        precondition(warning?.error == "background_required")
        let selected = row(child)
        let preview = await batch.previews.preview(selected, options: selected.options(in: batch.configuration),
                                                   revision: batch.previewRevision)
        let nestedOutput = target.appendingPathComponent("фото/set/same-copy.png")
        precondition(preview?.path == nestedOutput.path && !files.fileExists(atPath: nestedOutput.path))

        batch.start()
        let first = batch.runID!
        batch.togglePause()
        batch.configuration.images = jpeg
        precondition(batch.phase == .paused && batch.preferences.recentBatch?.images == web)
        batch.togglePause()
        try await DesktopTests.waitUntil { !batch.busy }
        precondition(batch.rows.allSatisfy { $0.runID == first && $0.result?.index == UInt32($0.id) })
        precondition(batch.totals.completed == 5 && batch.totals.skipped == 2 && batch.totals.failed == 1)
        precondition(row(alpha).result?.error == "background_required")
        precondition(row(child).lastExport == nestedOutput.path && row(child).result?.outputFormat == .png)
        precondition(row(top).lastExport == target.appendingPathComponent("same-web-1.webp").path)
        let saved = try Data(contentsOf: nestedOutput)
        let measured = [row(top), row(child)].map { Int64($0.result!.inputBytes!) - Int64($0.result!.outputBytes!) }
        precondition(batch.totals.savings == measured.reduce(0, +))

        jpeg.background = .white
        batch.selectedOptions = jpeg
        batch.start(.failures)
        try await DesktopTests.waitUntil { !batch.busy }
        let retry = batch.runID!
        precondition(retry != first && row(alpha).runID == retry && row(alpha).result?.outputFormat == .jpeg)
        precondition(batch.totals.count == 1 && batch.totals.published == 1 && !batch.canStart(.failures))
        precondition(row(top).runID == first && row(child).runID == first)

        var resized = png
        resized.action = .resize
        resized.pixels = "2"
        resized.temporary = true
        resized.directory = nil
        batch.selection = [row(child).id]
        batch.selectedOptions = resized
        let edited = row(child)
        precondition(edited.submittedOptions != edited.options(in: batch.configuration))
        let revisedPreview = await batch.previews.preview(edited, options: edited.options(in: batch.configuration),
                                                          revision: batch.previewRevision)
        precondition(revisedPreview?.path != nil && revisedPreview?.path != edited.lastExport)
        batch.start(.selected)
        try await DesktopTests.waitUntil { !batch.busy }
        precondition(batch.runID != retry && row(child).runID == batch.runID && row(alpha).runID == retry)
        precondition(row(child).result?.outputWidth == 2 && row(child).result?.inputWidth == 3)
        let temporary = URL(fileURLWithPath: row(child).lastExport!)
        let protected = try await cache.clean(protecting: batch.protectedFiles)
        precondition(protected == 0 && files.fileExists(atPath: temporary.path))
        batch.remove(Set(batch.rows.map(\.id)))
        let cleaned = try await cache.clean(protecting: batch.protectedFiles)
        precondition(cleaned == 1 && !files.fileExists(atPath: temporary.path))
        let previous = try Data(contentsOf: nestedOutput)
        precondition(previous == saved)
        for url in [top, child, alpha, competitor, generated, unwanted] {
            let original = try Data(contentsOf: url)
            precondition(original == bytes)
        }
    }
}
