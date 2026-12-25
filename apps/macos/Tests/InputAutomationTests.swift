import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// Observe actual Rust admissions. Hold the first automatic job's completion
/// so the clipboard can deterministically change between submit and write.
private final class ObservedEngine: DesktopEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var sources: [[String]] = []
    let release = DispatchSemaphore(value: 0)
    var automatic: [[String]] { lock.withLock { sources } }

    override func submitAutomatic(paths: [String], export: BatchExport) -> DesktopSubmission {
        let submission = super.submitAutomatic(paths: paths, export: export)
        if submission.jobId != nil {
            let first = lock.withLock { sources.append(paths); return sources.count == 1 }
            if first { precondition(release.wait(timeout: .now() + 10) == .success) }
        }
        return submission
    }
}

@MainActor
enum InputAutomationTests {
    private struct OutputBoard: ResultClipboard {
        var io: ClipboardIO
        var revision: Int { io.revision }
        func write(_ urls: [URL], revision: Int) -> Bool { io.writeFiles(urls, revision: revision) }
        func referencedFiles() -> [URL]? { [] }
    }

    static func run() async throws {
        let suite = "org.plims.tests.automation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let journal = root.appendingPathComponent("journal")
        let inbox = root.appending(path: "Inbox", directoryHint: .isDirectory)
        let output = inbox.appending(path: "Exports", directoryHint: .isDirectory)
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        let engine = ObservedEngine(stateDir: journal.path)
        let board = TestClipboardBoard()
        let io = ClipboardIO(pasteboard: board)
        let cache = ExportCache(root: root.appending(path: "cache", directoryHint: .isDirectory))
        let desktop = DesktopModel(bridge: JobBridge(engine: engine), preferences: prefs, cache: cache,
                                   clipboard: OutputBoard(io: io))
        let watcher = FolderWatcher(defaults: defaults, interval: .milliseconds(65))
        let automation = InputAutomation(desktop: desktop, clipboard: io, folders: watcher, source: { "test.fixture" })
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        func copyImage() {
            let item = NSPasteboardItem()
            item.setData(bytes, forType: .png)
            precondition(board.replace([item], revision: io.revision))
        }
        var notice: String?
        automation.onClipboardNotice = { notice = $0 }
        automation.start()
        copyImage()
        let original = io.revision
        automation.poll()
        precondition(!automation.isProcessing && !prefs.clipboardOptions.automatic)
        prefs.clipboardOptions.image.action = .resize
        prefs.clipboardOptions.image.resize = .width
        prefs.clipboardOptions.image.pixels = "2"
        automation.perform(.optimizeOnce)
        try await DesktopTests.waitUntil { !automation.isProcessing }
        precondition(io.revision == original + 1 && desktop.items.isEmpty && !prefs.clipboardOptions.automatic,
                     notice ?? "Missing result")
        let result = board.pasteboardItems!.first!
        precondition(result.types.contains(NSPasteboard.PasteboardType(UTType.webP.identifier)))
        precondition(NSBitmapImageRep(data: result.data(forType: .png)!)?.pixelsWide == 2)

        // Paste is explicit and independent of the clipboard conversion policy.
        copyImage()
        let panel = DropPanel(model: desktop, choose: {})
        panel.pasteImage = { automation.perform(.paste) }
        desktop.settings.action = .webReady
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "v",
                                     charactersIgnoringModifiers: "v", isARepeat: false, keyCode: UInt16(kVK_ANSI_V))!
        precondition(panel.performKeyEquivalent(with: event))
        try await DesktopTests.waitUntil { desktop.items.first?.pending == false }
        let pasted = desktop.items[0]
        precondition(pasted.outputWidth == 3 && io.revision == original + 2 && !prefs.clipboardOptions.automatic)
        precondition(files.fileExists(atPath: pasted.source))
        // Resetting the destination during an edit must never turn the
        // private input directory into an export destination.
        var edited = desktop.options(for: pasted)
        edited.temporary = false
        edited.action = .convert
        edited.format = .png
        desktop.rerun(pasted, options: edited)
        try await DesktopTests.waitUntil {
            desktop.items.first?.outputFormat == .png && desktop.items.count == 1
        }
        let replacement = desktop.items[0]
        precondition(desktop.options(for: replacement).temporary)
        desktop.dismiss(replacement)
        try await DesktopTests.waitUntil { !files.fileExists(atPath: pasted.source) }
        precondition(!desktop.canRestore && files.fileExists(atPath: pasted.resultPath!))
        precondition(files.fileExists(atPath: replacement.resultPath!))

        // Neither enabling monitoring nor resuming it consumes a previous copy.
        prefs.clipboardOptions.automatic = true
        automation.poll()
        precondition(!automation.isProcessing)
        prefs.watchOptions.paused = true
        copyImage()
        automation.poll()
        prefs.watchOptions.paused = false
        automation.poll()
        precondition(!automation.isProcessing && engine.automatic.isEmpty)
        prefs.clipboardOptions.excludedBundleIDs = ["test.fixture"]
        copyImage()
        automation.poll()
        try await DesktopTests.waitUntil { !automation.isProcessing }
        precondition(engine.automatic.isEmpty)
        prefs.clipboardOptions.excludedBundleIDs = []
        copyImage()
        automation.poll()
        try await DesktopTests.waitUntil { engine.automatic.count == 1 }
        let newer = NSPasteboardItem()
        newer.setString("more recent", forType: .string)
        precondition(board.replace([newer], revision: io.revision))
        engine.release.signal()
        try await DesktopTests.waitUntil { !automation.isProcessing }
        precondition(board.pasteboardItems?.first?.string(forType: .string) == "more recent")
        precondition(!files.fileExists(atPath: engine.automatic[0][0]))
        copyImage()
        let atCopy = io.revision
        try await DesktopTests.waitUntil { !automation.isProcessing && io.revision != atCopy }
        automation.poll()
        precondition(!automation.isProcessing && engine.automatic.count == 2 && desktop.items.isEmpty)
        for source in engine.automatic.flatMap({ $0 }) {
            precondition(!files.fileExists(atPath: (source as NSString).deletingLastPathComponent))
        }

        // Watch a custom output in the input tree. Its generated marker and
        // copied file reference must each prevent a second job.
        prefs.imageOptions.action = .convert
        prefs.imageOptions.format = .png
        prefs.folder = output
        prefs.outputPolicy = .folder
        prefs.nameTemplate = "{name}-ready.{ext}"
        prefs.presentation = .silent
        desktop.settings.action = .webReady
        prefs.watchOptions = WatchOptions(folders: [inbox], copyBack: true)
        try await DesktopTests.waitUntil { watcher.isReady }
        let file = inbox.appendingPathComponent("test.png")
        let revision = io.revision
        try bytes.write(to: file)
        try await DesktopTests.waitUntil { desktop.items.first?.pending == false }
        let saved = output.appendingPathComponent("test-ready.png")
        precondition(desktop.items.first?.resultPath == saved.path && io.revision != revision)
        precondition(board.pasteboardItems?.first?.string(forType: .fileURL) == saved.absoluteString)
        try await Task.sleep(for: .milliseconds(650))
        precondition(desktop.items.count == 1 && engine.automatic.count == 3 && engine.automatic.last == [file.path])
        let intact = try Data(contentsOf: file)
        let exports = try files.contentsOfDirectory(atPath: output.path)
        precondition(intact == bytes && exports == [saved.lastPathComponent])
        await automation.stop()
        await desktop.shutdown()
        print("PASS one-shot and automatic clipboard, newer copy wins, paste cleanup, isolated watched job and copy-back")
    }
}
