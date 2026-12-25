import AppKit
import Carbon.HIToolbox

@MainActor
enum WorkflowTests {
    private final class Clipboard: ResultClipboard {
        var files: [URL] = []
        var revision = 0
        var available = true
        func write(_ urls: [URL], revision expected: Int) -> Bool {
            guard expected == revision else { return false }
            files = urls
            revision += 1
            return true
        }
        func referencedFiles() -> [URL]? { available ? files : nil }
    }

    static func run() async throws {
        let suite = "org.plims.tests.workflow.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: defaults)
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let journal = root.appendingPathComponent("journal")
        try files.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let cache = ExportCache(root: root.appending(path: "cache", directoryHint: .isDirectory))
        let bridge = JobBridge(engine: DesktopEngine.configured(stateDir: journal.path, workers: 1, memoryMib: 256))
        let board = Clipboard()
        let model = DesktopModel(bridge: bridge, preferences: preferences, cache: cache, clipboard: board)
        let panel = DropPanel(model: model, choose: {})
        checkReveal(model)
        checkPlacement()
        precondition(model.settings.action == .optimize)
        let strong = model.settings.forDrop(strong: true)
        precondition(strong.strongOptimize && !model.settings.strongOptimize)
        preferences.imageOptions.action = .convert
        precondition(model.settings.forDrop(strong: true).quality == 60 && model.settings.quality == 82)
        preferences.imageOptions.format = .png
        precondition(model.settings.forDrop(strong: true).quality == nil)
        preferences.imageOptions.action = .webReady
        preferences.nameTemplate = "../outside.{ext}"
        precondition(model.settings.validation != nil)
        preferences.nameTemplate = "{name}-{width}x{height}.{ext}"
        preferences.outputPolicy = .temporary
        preferences.presentation = .silent
        preferences.autoCopy = true
        let input = root.appendingPathComponent("input.png")
        let bytes = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        try bytes.write(to: input)
        await model.submit([input, input], dropped: true)
        precondition(model.items.count == 2, model.notice ?? "Missing submission")
        try await DesktopTests.waitUntil { model.items.allSatisfy { !$0.pending } }
        let directory = try await cache.directory()
        let paths = model.items.compactMap(\.resultPath)
        precondition(board.files.map(\.path) == paths)
        precondition(!panel.isVisible && Set(paths) == Set(["input-3x2.webp", "input-3x2-1.webp"].map {
            directory.appendingPathComponent($0).path
        }))
        precondition(model.items.allSatisfy { $0.inputFormat == .png && $0.outputFormat == .webp })
        preferences.presentation = .automatic
        precondition(!model.compact)
        preferences.compactThreshold = 2
        precondition(model.compact)
        preferences.presentation = .full
        precondition(!model.compact)
        preferences.presentation = .compact
        precondition(model.compact)
        func key(_ key: Int, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: 0, context: nil, characters: "",
                                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key))!
            precondition(panel.performKeyEquivalent(with: event))
        }
        let second = model.items[1]
        key(kVK_DownArrow)
        precondition(model.selected == second)
        key(kVK_Space)
        precondition(model.previewURL?.path == second.resultPath)
        key(kVK_Escape)
        precondition(model.previewURL == nil)
        key(kVK_Delete)
        precondition(model.items.count == 1 && model.canRestore)
        key(kVK_ANSI_Z, flags: .command)
        precondition(model.selected == second && model.items.count == 2)
        key(kVK_Escape)
        precondition(model.selected == nil)
        model.copyAll()
        precondition(board.files.map(\.path) == model.items.compactMap(\.resultPath))
        model.clearFinished()
        precondition(paths.allSatisfy { files.fileExists(atPath: $0) })
        let untouched = try Data(contentsOf: input)
        precondition(untouched == bytes)
        try await checkCleanup(cache, in: directory, protecting: Set(paths.map { URL(fileURLWithPath: $0) }))
        // Keep the dismissed file and its sibling safe while either has an
        // active drag or clipboard reference, even without any visible cards.
        let other = URL(fileURLWithPath: paths[0])
        precondition(model.lastDismissed?.resultPath == paths[1])
        let retained = await model.cleanCache()
        precondition(retained == "Removed 0 temporary exports.")
        board.files = []
        model.dragChanged(other, active: true)
        let held = await model.cleanCache()
        precondition(held == retained)
        model.dragChanged(other, active: false)
        board.available = false
        let unavailable = await model.cleanCache()
        precondition(unavailable.contains("paused") && files.fileExists(atPath: other.path))
        board.available = true
        let released = await model.cleanCache()
        precondition(released == "Removed 1 temporary export." && !files.fileExists(atPath: other.path))
        // A newer clipboard value wins while the job is in flight.
        preferences.presentation = .silent
        await model.submit([input], dropped: true)
        board.revision += 1
        try await DesktopTests.waitUntil { model.items.first?.pending == false }
        precondition(board.files.isEmpty && model.items.first?.resultPath != nil)
        await model.shutdown()
        print("PASS reveal policy, placement, modifiers, Silent, compact threshold, keyboard, cache protections and naming")
    }

    private static func checkReveal(_ model: DesktopModel) {
        let supported = DragMonitor.supports([URL(fileURLWithPath: "/tmp/Photo.JPEG")], codecs: model.settings.codecs)
        precondition(supported)
        precondition(DragMonitor.supports([URL(fileURLWithPath: "/tmp/clip.MOV")], codecs: model.settings.codecs))
        precondition(!DragMonitor.supports([URL(string: "https://example.invalid/a.png")!,
                                           URL(fileURLWithPath: "/tmp/movie.m3u8")], codecs: model.settings.codecs))
        func allows(_ mode: RevealMode, flags: NSEvent.ModifierFlags = [], excluded: Bool = false) -> Bool {
            DragMonitor.shouldReveal(mode: mode, flags: flags, modifier: .option,
                                     source: "Finder", exclusions: excluded ? ["Finder"] : [], supported: supported)
        }
        precondition(allows(.automatic) && !allows(.automatic, excluded: true))
        precondition(!allows(.manual, flags: .option) && allows(.optionOnly, flags: [.option, .command]))
        precondition(!allows(.optionOnly) && !allows(.optionOnly, flags: .option, excluded: true))
    }

    private static func checkPlacement() {
        let area = NSRect(x: -1600, y: -300, width: 1440, height: 900)
        for point in [NSPoint(x: -1600, y: -300), NSPoint(x: -800, y: 120), NSPoint(x: -160, y: 600)] {
            let frame = PanelPlacement.passiveFrame(near: point, within: area, atPointer: false)
            precondition(area.contains(frame) && !frame.contains(point))
            let targeted = PanelPlacement.passiveFrame(near: point, within: area, atPointer: true)
            precondition(area.contains(targeted))
            for placement in ResultPlacement.allCases {
                let frame = PanelPlacement.frame(near: point, within: area, count: 15, optionRows: 5,
                                                 compact: true, expanded: true, placement: placement)
                precondition(area.contains(frame))
                if placement == .bottomRight { precondition(frame.maxX == area.maxX - 16 && frame.minY == area.minY + 16) }
            }
        }
    }

    private static func checkCleanup(_ cache: ExportCache, in directory: URL, protecting urls: Set<URL>) async throws {
        let files = FileManager.default
        let inputs = ["disposable", "active", "clipboard", "unfamiliar", "edited", "replaced"].map {
            directory.appendingPathComponent($0)
        }
        for file in inputs { try Data("export".utf8).write(to: file) }
        await cache.mark(inputs.filter { $0 != inputs[3] })
        try Data("modified".utf8).write(to: inputs[4])
        try files.removeItem(at: inputs[5])
        try files.createSymbolicLink(at: inputs[5], withDestinationURL: inputs[3])
        let removed = try await cache.clean(protecting: urls.union([inputs[1], inputs[2]]))
        precondition(removed == 1 && !files.fileExists(atPath: inputs[0].path))
        precondition(inputs.dropFirst().allSatisfy { files.fileExists(atPath: $0.path) })
        let released = try await cache.clean(protecting: urls)
        precondition(released == 2 && urls.allSatisfy { files.fileExists(atPath: $0.path) })
    }
}
