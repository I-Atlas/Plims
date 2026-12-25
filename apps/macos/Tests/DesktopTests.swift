import AppKit
import Carbon.HIToolbox
import ImageIO

// Pause a snapshot across hide and reopen. A late failure from the old
// presentation must never replace a newer status for the same item.
private final class DelayedEngine: DesktopEngineProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }
    let release = DispatchSemaphore(value: 0)

    func submit(paths: [String], dropped: Bool) -> DesktopSubmission {
        DesktopSubmission(jobId: 7, error: nil)
    }

    func submitRequest(paths: [String], dropped: Bool, request: DesktopExport?) -> DesktopSubmission {
        precondition(request == nil)
        return submit(paths: paths, dropped: dropped)
    }

    func submitConfigured(paths: [String], dropped: Bool, request: DesktopExport?,
                          outputDirectory: String?, nameTemplate: String?, strong: Bool) -> DesktopSubmission {
        precondition(outputDirectory == nil && nameTemplate == nil && !strong)
        return submitRequest(paths: paths, dropped: dropped, request: request)
    }

    func submitVideo(paths: [String], dropped: Bool, export: BatchExport) -> DesktopSubmission {
        preconditionFailure("Unexpected video submission")
    }

    func submitAutomatic(paths: [String], export: BatchExport) -> DesktopSubmission {
        preconditionFailure("Unexpected automatic submission")
    }

    func submitBatchItem(source: String, export: BatchExport) -> DesktopSubmission {
        preconditionFailure("Unexpected batch submission")
    }

    func snapshot(jobId: UInt64) -> [DesktopItem] {
        let first = lock.withLock { reads += 1; return reads == 1 }
        if first { _ = release.wait(timeout: .now() + 5) }
        return [DesktopItem(
            index: 0, source: "input.png", phase: "finished",
            status: first ? "failed" : "cancelled", progress: nil, inputBytes: nil,
            outputBytes: nil, destination: nil, error: first ? "corrupt_media" : nil
        )]
    }

    func cancel(jobId: UInt64) {}
    func forget(jobId: UInt64) {}
    func shutdown() {}
}

@main
@MainActor
struct DesktopTests {
    static func main() async throws {
        _ = NSApplication.shared
        PreferencesTests.run()
        try await WorkflowTests.run()
        try await ClipboardIOTests.run()
        try await FolderWatcherTests.run()
        try await InputAutomationTests.run()
        try await BatchModelTests.run()
        try await BatchRunnerTests.run()
        try await VideoTests.run()
        try await FitTests.run()
        try await CompareTests.run()
        checkPlacement()
        checkMenu()
        checkOptions()
        try await checkSelectableExports()
        try await checkVisibility()
        try await checkDropAndActions()
        try await checkWebReadyParity(in: URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath())
        print("PASS panel placement, fallback, drop intake, hidden jobs, cancellation and result actions")
    }

    static func webReadyModel(bridge: JobBridge? = nil) -> DesktopModel {
        let suite = "org.plims.tests.webReady.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: UserDefaults(suiteName: suite)!)
        let model = DesktopModel(bridge: bridge, preferences: preferences)
        model.settings.action = .webReady
        return model
    }

    static func checkPlacement() {
        // AppKit reports points. These displays have different scales, a
        // negative origin, different menu bars and a Dock on the left screen.
        let screens = [
            (frame: NSRect(x: 0, y: 0, width: 1512, height: 982),
             visible: NSRect(x: 0, y: 0, width: 1512, height: 944)),
            (frame: NSRect(x: -1920, y: -300, width: 1920, height: 1080),
             visible: NSRect(x: -1840, y: -300, width: 1840, height: 1056))
        ]
        for screen in screens {
            for x in [screen.frame.minX, screen.frame.midX, screen.frame.maxX - 0.5] {
                for y in [screen.frame.minY, screen.frame.midY, screen.frame.maxY - 0.5] {
                    let pointer = NSPoint(x: x, y: y)
                    precondition(PanelPlacement.visibleFrame(at: pointer, screens: screens) == screen.visible)
                    for count in [0, 1, 3, 66] {
                        let frame = PanelPlacement.frame(near: pointer, within: screen.visible, count: count)
                        precondition(screen.visible.contains(frame))
                    }
                }
            }
        }
        let expanded = PanelPlacement.frame(near: NSPoint(x: -10, y: 740), within: screens[1].visible,
                                            count: 8, optionRows: 5, expanded: true)
        precondition(screens[1].visible.contains(expanded) && expanded.height == 712)
        precondition(DropPanel.command(key: "O", keyCode: kVK_ANSI_O, modifiers: [.capsLock, .command]) == "o")
        precondition(DropPanel.command(key: "ц", keyCode: kVK_ANSI_W, modifiers: .command) == "w")
        precondition(DropPanel.command(key: "й", keyCode: kVK_ANSI_Q, modifiers: .command) == "q")
        precondition(DropPanel.command(key: "q", keyCode: kVK_ANSI_Q, modifiers: [.command, .shift]) == nil)
        let tiny = NSRect(x: 10, y: -30, width: 280, height: 180)
        precondition(PanelPlacement.frame(near: .zero, within: tiny, count: 10) == tiny)
        precondition(PanelPlacement.visibleFrame(at: .zero, screens: []) == nil)
        let model = webReadyModel()
        let panel = DropPanel(model: model, choose: {})
        precondition(panel.styleMask.contains(.nonactivatingPanel))
        precondition(panel.isFloatingPanel && !panel.hidesOnDeactivate && !panel.canBecomeMain)
        precondition(panel.contentView!.registeredDraggedTypes.contains(.fileURL))
        let visible = screens[1].visible
        let pointer = NSPoint(x: visible.minX, y: visible.maxY)
        panel.attach(near: pointer, within: visible)
        panel.attach(near: pointer, within: visible)
        precondition(!panel.isKeyWindow && visible.contains(panel.frame))
        precondition(panel.contentView!.subviews.count == 1)
        panel.hidePanel()
        precondition(!panel.isVisible && panel.contentView!.subviews.isEmpty)
    }

    static func checkMenu() {
        let suite = "org.plims.tests.menu.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var requests = 0
        let shortcut = ShortcutController(preferences: defaults, register: { _, _, _ in nil },
                                          onReveal: { preconditionFailure("Unavailable shortcut ran") })
        shortcut.start()
        let commands = PlimsMenu(shortcut: shortcut, show: {}, choose: { requests += 1 })
        let menu = commands.menu
        precondition(shortcut.conflict && menu.items.contains { $0.title.contains("unavailable") })
        let index = menu.indexOfItem(withTitle: "Choose Files…")
        precondition(index >= 0 && menu.items[index].isEnabled)
        menu.performActionForItem(at: index)
        precondition(requests == 1)
        commands.openBatch = { requests += 1 }
        let batch = menu.indexOfItem(withTitle: "Open Batch…")
        precondition(batch >= 0 && menu.items[batch].isEnabled)
        menu.performActionForItem(at: batch)
        precondition(requests == 2)
        commands.paste = { requests += 1 }
        commands.optimizeOnce = { requests += 1 }
        commands.togglePause = { requests += 1 }
        for title in ["Paste", "Optimize Once", "Pause Automation"] {
            let item = menu.indexOfItem(withTitle: title)
            precondition(item >= 0 && menu.items[item].isEnabled)
            menu.performActionForItem(at: item)
        }
        commands.updateAutomation(paused: true)
        precondition(requests == 5 && menu.indexOfItem(withTitle: "Resume Automation") >= 0)
        shortcut.stop()
    }

    static func waitUntil(file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Timed out waiting for desktop state", file: file, line: line)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func checkVisibility() async throws {
        let engine = DelayedEngine()
        let model = webReadyModel(bridge: JobBridge(engine: engine))
        model.setVisible(true)
        await model.submit([URL(fileURLWithPath: "/tmp/input.png")], dropped: true)
        try await waitUntil { engine.readCount == 1 }
        model.setVisible(false)
        engine.release.signal()
        try await Task.sleep(for: .milliseconds(350))
        precondition(engine.readCount == 1 && model.items.first?.pending == true)
        model.setVisible(true)
        try await waitUntil { model.items.first?.status == "cancelled" }
        try await Task.sleep(for: .milliseconds(350))
        precondition(engine.readCount == 2)
        model.setVisible(false)
        model.setVisible(true)
        precondition(model.items.first?.status == "cancelled")
        await model.shutdown()
    }

    // The script has already checked the CLI's WebPs with ImageIO. Use the same
    // directory so the two desktop routes must also negotiate real collisions.
    static func checkWebReadyParity(in folder: URL) async throws {
        let files = FileManager.default
        let journal = folder.deletingLastPathComponent().appendingPathComponent("journal")
        try files.createDirectory(at: journal, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let inputs = ["landscape.png", "rotated.jpg", "corrupt.png"].map { folder.appendingPathComponent($0) }
        let originals = try inputs.map { input in
            let source = URL(fileURLWithPath: "specs/fixtures").appendingPathComponent(input.lastPathComponent)
            try files.copyItem(at: source, to: input)
            return try Data(contentsOf: source)
        }
        let references = try inputs.prefix(2).map {
            try Data(contentsOf: $0.deletingPathExtension().appendingPathExtension("plims.webp"))
        }
        let model = webReadyModel(bridge: JobBridge(engine: DesktopEngine(stateDir: journal.path)))
        let panel = DropPanel(model: model, choose: {})
        model.setVisible(true)
        for dropped in [true, false] {
            if dropped {
                let receiver = panel.contentView as! DropReceiver
                precondition(receiver.receive(inputs, sequence: 1))
            } else {
                await model.submit(inputs, dropped: false)
            }
            try await waitUntil { model.items.count == inputs.count && model.items.allSatisfy { !$0.pending } }
            precondition(model.items.map(\.source) == inputs.map(\.path))
            for (index, reference) in references.enumerated() {
                let item = model.items[index]
                let suffix = dropped ? "plims-1.webp" : "plims-2.webp"
                let output = inputs[index].deletingPathExtension().appendingPathExtension(suffix)
                precondition(item.resultPath == output.path)
                precondition(item.inputBytes == UInt64(originals[index].count))
                precondition(item.outputBytes == UInt64(reference.count))
            }
            let failure = model.items[2]
            precondition(failure.status == "failed" && failure.error == "corrupt_media")
            precondition(failure.destination == nil && failure.outputBytes == nil)
            model.clearFinished()
        }
        await model.shutdown()
        for (index, input) in inputs.enumerated() {
            let bytes = try Data(contentsOf: input)
            precondition(bytes == originals[index])
        }
        for (index, reference) in references.enumerated() {
            for suffix in ["plims.webp", "plims-1.webp", "plims-2.webp"] {
                let output = inputs[index].deletingPathExtension().appendingPathExtension(suffix)
                let bytes = try Data(contentsOf: output)
                precondition(bytes == reference)
            }
        }
        let entries = try files.contentsOfDirectory(atPath: folder.path)
        let owners = try files.contentsOfDirectory(atPath: journal.path)
        precondition(entries.count == inputs.count + 3 * references.count && owners.isEmpty)
        print("PASS Web ready parity across the CLI, drop receiver and chooser bridge")
    }

    static func checkDropAndActions() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let journal = folder.appendingPathComponent("journal")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let source = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        let inputs = ["фото 1.png", "photo 2.png", "photo 3.png"].map { folder.appendingPathComponent($0) }
        for file in inputs { try source.write(to: file) }
        let competitor = folder.appendingPathComponent("фото 1.plims.webp")
        try Data("existing".utf8).write(to: competitor)
        let receiver = DropReceiver(frame: .zero)
        var batches: [[URL]] = []
        receiver.onDrop = { batches.append($0) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        receiver.draggingExited(nil)
        precondition(batches.isEmpty)
        board.clearContents()
        let hasPasteboard = board.setString("Local test", forType: .string)
        if hasPasteboard {
            precondition(!receiver.receive(board, sequence: 41))
            board.clearContents()
            precondition(board.writeObjects(inputs.map { $0 as NSURL }))
            precondition(receiver.receive(board, sequence: 42))
        } else {
            print("No pasteboard service. Testing the file URL handoff and a private copy sink.")
            precondition(receiver.receive(inputs, sequence: 42))
        }
        precondition(!receiver.receive(inputs, sequence: 42))
        precondition(batches.count == 1 && batches[0].map(\.path) == inputs.map(\.path))
        precondition(!receiver.receive([URL(string: "https://example.invalid/")!], sequence: 43))
        precondition(!receiver.receive([URL(string: "file://example.invalid/abc")!], sequence: 44))

        let bridge = JobBridge(engine: DesktopEngine(stateDir: journal.path))
        let model = webReadyModel(bridge: bridge)
        model.setVisible(true)
        await model.submit(batches[0], dropped: true)
        try await waitUntil { model.items.allSatisfy { !$0.pending } }
        precondition(model.items.count == 3 && model.items.allSatisfy { $0.status == "published" })
        precondition(Set(model.items.map(\.jobID)).count == 1)
        let first = model.items[0]
        let expected = folder.appendingPathComponent("фото 1.plims-1.webp").resolvingSymlinksInPath()
        var revealed: [URL] = []
        model.reveal(first) { revealed = $0 }
        precondition(revealed.map { $0.resolvingSymlinksInPath().path } == [expected.path], "Unexpected destination \(revealed) expected \(expected)")
        var copiedURL: URL?
        model.copyResult(first) { url in
            copiedURL = url
            if !hasPasteboard { return true }
            board.clearContents()
            return board.writeObjects([url as NSURL])
        }
        precondition(copiedURL?.resolvingSymlinksInPath().path == expected.path)
        if hasPasteboard {
            let copied = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            precondition(copied?.map { $0.resolvingSymlinksInPath().path } == [expected.path])
        }
        model.dismiss(first)
        precondition(model.items.count == 2)
        model.reveal(first) { _ in preconditionFailure("Stale reveal") }
        model.clearFinished()
        precondition(model.items.isEmpty && files.fileExists(atPath: expected.path))
        let previous = try Data(contentsOf: competitor)
        precondition(previous == Data("existing".utf8))
        for file in inputs {
            let bytes = try Data(contentsOf: file)
            precondition(bytes == source)
        }

        let large = folder.appendingPathComponent("large.png")
        try files.copyItem(at: URL(fileURLWithPath: "specs/fixtures/landscape.png"), to: large)
        await model.submit(Array(repeating: large, count: 8), dropped: true)
        let active = model.items[0]
        await model.submit([inputs[1]], dropped: false)
        model.cancel(active)
        try await waitUntil { model.items.allSatisfy { !$0.pending } }
        precondition(model.items.first?.status == "published")
        precondition(model.items.contains { $0.jobID == active.jobID && $0.status == "cancelled" })
        await model.shutdown()
        let partials = try files.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".part") }
        let owners = try files.contentsOfDirectory(atPath: journal.path)
        precondition(partials.isEmpty && owners.isEmpty)
    }
}

extension DesktopTests {
    static func checkOptions() {
        var selection = ImageOptions()
        precondition(selection.request == nil && selection.inputs == "PNG or JPEG")
        precondition(selection.codecs.allSatisfy { $0.read && $0.write && !$0.animation && $0.rgbIcc })
        precondition(Set(selection.codecs.map(\.fileExtension)) == ["png", "jpg", "webp"])
        selection.action = .resize
        precondition(selection.request?.options.geometry == .longEdge(pixels: 1200))
        selection.resize = .percent
        selection.percent = "0"
        precondition(selection.validation != nil)
        selection.percent = "101"
        precondition(selection.validation != nil)
        selection.percent = "25"
        precondition(selection.request?.options.geometry == .percent(percent: 25))
        selection.resize = .fit
        precondition(selection.request?.options.geometry == .fit(width: 1200, height: 800))
        selection.height = ""
        precondition(selection.validation != nil)
        selection.resize = .width
        precondition(selection.request?.options.geometry == .width(pixels: 1200))
        selection.resize = .height
        precondition(selection.request?.options.geometry == .height(pixels: 1200))
        selection.format = .jpeg
        selection.compression = .lossless
        precondition(selection.request?.options.quality == 82 && selection.request?.options.background == nil)
        selection.format = .png
        selection.background = .black
        precondition(selection.request?.options.quality == nil && selection.request?.options.background == nil)
        selection.action = .optimize
        precondition(selection.request?.options.target == nil && selection.request?.options.geometry == .original)
        var reduced = ImageOptions(codecs: selection.codecs.filter { $0.format == .png })
        precondition(reduced.validation != nil)
        reduced.action = .convert
        precondition(reduced.format == .png && reduced.validation == nil)
        precondition(reduced.inputs == "PNG" && reduced.target?.choices == [.lossless])
    }

    static func checkSelectableExports() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let journal = folder.appendingPathComponent("journal")
        let exports = folder.appendingPathComponent("out")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: exports, withIntermediateDirectories: false)
        let source = folder.appendingPathComponent("actual PNG.jpg")
        let data = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/small.png"))
        try data.write(to: source)
        let engine = DesktopEngine(stateDir: journal.path)
        let model = webReadyModel(bridge: JobBridge(engine: engine))
        let panel = DropPanel(model: model, choose: {})
        let receiver = panel.contentView as! DropReceiver
        model.setVisible(true)
        model.settings.action = .resize
        model.settings.compression = .custom
        model.settings.pixels = "319"
        model.settings.directory = exports
        let options = model.settings
        precondition(options.request?.options.quality == 80)
        precondition(receiver.receive([source], sequence: 100))
        model.settings.format = .png
        model.settings.pixels = "1"
        try await waitUntil { model.items.count == 1 && !model.items[0].pending }
        await model.submit([source], dropped: false, selection: options)
        try await waitUntil { model.items.count == 2 && !model.items[0].pending }
        func matches(_ item: CardItem, _ path: URL) -> Bool {
            guard let actual = item.resultPath else { return false }
            return URL(fileURLWithPath: actual).resolvingSymlinksInPath().path == path.resolvingSymlinksInPath().path
        }
        for (index, item) in model.items.enumerated() {
            let name = index == 0 ? "actual PNG.plims-1.webp" : "actual PNG.plims.webp"
            let path = exports.appendingPathComponent(name)
            precondition(matches(item, path), "Unexpected image export \(item) expected \(path.path)")
            let decoder = CGImageSourceCreateWithURL(path as CFURL, nil)!
            let image = CGImageSourceCreateImageAtIndex(decoder, 0, nil)!
            precondition(image.width == 319 && image.height == 239)
            precondition(image.alphaInfo != .none && image.alphaInfo != .noneSkipLast)
        }
        let first = try Data(contentsOf: URL(fileURLWithPath: model.items[0].resultPath!))
        let second = try Data(contentsOf: URL(fileURLWithPath: model.items[1].resultPath!))
        precondition(first == second)
        model.settings.action = .convert
        model.settings.format = .jpeg
        for dropped in [false, true] {
            await model.submit([source], dropped: dropped)
            try await waitUntil { !model.items[0].pending }
            precondition(model.items[0].error == "background_required" && model.items[0].resultPath == nil)
        }
        model.settings.background = .white
        await model.submit([source], dropped: false)
        try await waitUntil { !model.items[0].pending }
        precondition(matches(model.items[0], exports.appendingPathComponent("actual PNG.plims.jpg")))
        model.settings.format = .png
        await model.submit([source], dropped: true)
        try await waitUntil { !model.items[0].pending }
        precondition(matches(model.items[0], exports.appendingPathComponent("actual PNG.plims.png")))
        let badQuality = ImageExport(operation: .convert, target: .webp, geometry: .original,
                                     quality: 0, background: nil, metadata: .stripExif)
        let invalid = DesktopExport(options: badQuality, outputDirectory: nil)
        let refused = engine.submitRequest(paths: [source.path], dropped: true, request: invalid)
        precondition(refused.error == "invalid_export" && refused.jobId == nil)
        let badPath = DesktopExport(options: options.request!.options, outputDirectory: "../")
        precondition(engine.submitRequest(paths: [source.path], dropped: false, request: badPath).error == "invalid_destination")
        await model.shutdown()
        let entries = try files.contentsOfDirectory(atPath: exports.path)
        let original = try Data(contentsOf: source)
        let owners = try files.contentsOfDirectory(atPath: journal.path)
        precondition(entries.count == 4 && original == data && owners.isEmpty)
        print("PASS typed image settings, frozen drop and chooser, WebP alpha, JPEG matte and PNG output")
    }
}
