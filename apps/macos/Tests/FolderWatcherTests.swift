import Darwin
import Foundation

@MainActor
enum FolderWatcherTests {
    static func run() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let inbox = root.appending(path: "Inbox", directoryHint: .isDirectory)
        let nested = inbox.appending(path: "Screenshots", directoryHint: .isDirectory)
        let output = inbox.appending(path: "Output", directoryHint: .isDirectory)
        let missing = root.appending(path: "Missing", directoryHint: .isDirectory)
        let linked = root.appending(path: "Linked", directoryHint: .isDirectory)
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: linked, withDestinationURL: inbox)
        let suite = "org.plims.tests.watcher.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!
        let image = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/corners.png"))
        let movie = try Data(contentsOf: URL(fileURLWithPath: "specs/fixtures/video/rotated.mov"))
        let before = inbox.appendingPathComponent("existing.png")
        try image.write(to: before)
        var pending: [URL] = []
        var unavailable: [URL] = []
        var accepted: [URL] = []
        var full = false
        func start() -> FolderWatcher {
            let watcher = FolderWatcher(defaults: defaults, interval: .milliseconds(60))
            watcher.onStatus = { pending = $0; unavailable = $1 }
            watcher.onReady = {
                if full { full = false; return false }
                accepted.append($0)
                return true
            }
            return watcher
        }
        let watcher = start()
        defer { watcher.stop() }
        var options = WatchOptions(folders: [inbox, nested])
        watcher.update(options)
        try await DesktopTests.waitUntil { watcher.isReady }
        options.folders += [missing, linked]
        watcher.update(options)
        try await DesktopTests.waitUntil { unavailable == [missing, linked] }
        let item = nested.appendingPathComponent("Снимок.png")
        try image.write(to: item)
        try await DesktopTests.waitUntil { accepted.count == 1 }
        precondition(accepted == [item])

        // Several writes to a partially saved recording must coalesce into
        // one event, only after the actual movie is readable.
        let recording = inbox.appendingPathComponent("recording.MOV")
        try movie.prefix(12).write(to: recording)
        try await DesktopTests.waitUntil { pending.contains(recording) }
        try await Task.sleep(for: .milliseconds(150))
        precondition(accepted == [item])
        try movie.prefix(60).write(to: recording)
        try await Task.sleep(for: .milliseconds(70))
        try movie.write(to: recording)
        try await DesktopTests.waitUntil { accepted.count >= 2 }
        precondition(accepted == [item, recording])

        let generated = output.appendingPathComponent("custom.png")
        try image.write(to: generated)
        precondition(setxattr(generated.path, "org.plims.generated", "1", 1, 0, 0) == 0)
        let privateInputs = inbox.appending(path: "org.plims.Plims.Clipboard", directoryHint: .isDirectory)
        try files.createDirectory(at: privateInputs, withIntermediateDirectories: false)
        try image.write(to: privateInputs.appendingPathComponent("clipboard.png"))
        for name in [".hidden.png", "photo.plims-97.png", "pic.partial.png", "pic.tmp.png", "movie.mov.part"] {
            try image.write(to: inbox.appendingPathComponent(name))
        }
        try files.createSymbolicLink(at: inbox.appendingPathComponent("link.png"), withDestinationURL: before)
        let locked = inbox.appendingPathComponent("locked.png")
        let fd = open(locked.path, O_WRONLY | O_CREAT | O_EXLOCK, 0o600)
        precondition(fd >= 0)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: image)
        try await DesktopTests.waitUntil { pending.contains(locked) }
        try await DesktopTests.waitUntil { pending.isEmpty }
        try handle.close()
        precondition(accepted == [item, recording])

        // Save just the paused queue, including an entry which goes away
        // before restart. Do not replay old files or trust stale paths.
        options.paused = true
        watcher.update(options)
        let paused = inbox.appendingPathComponent("paused.png")
        try image.write(to: paused)
        let abandoned = inbox.appendingPathComponent("abandoned.png")
        try image.write(to: abandoned)
        try await DesktopTests.waitUntil { Set(pending) == [paused, abandoned] }
        watcher.stop()
        try files.removeItem(at: abandoned)
        let restarted = start()
        defer { restarted.stop() }
        restarted.update(options)
        try await DesktopTests.waitUntil { pending == [paused] }
        precondition(accepted == [item, recording])
        full = true
        options.paused = false
        restarted.update(options)
        try await DesktopTests.waitUntil { accepted.count == 3 && pending.isEmpty }
        precondition(accepted == [item, recording, paused])
        restarted.stop()
        let again = start()
        defer { again.stop() }
        options.folders = [inbox]
        again.update(options)
        try await DesktopTests.waitUntil { again.isReady }
        precondition(pending.isEmpty)
        options.images.extensions = ".png, jpg"
        options.images.nameContains = "screenshot"
        options.images.excludedPaths = "output, other\nfolder"
        options.images.minBytes = image.count
        options.images.maxBytes = image.count
        options.images.minLongEdge = 3
        options.images.maxLongEdge = 3
        options.images.limit = 1
        options.videos.minLongEdge = 321
        again.update(options)
        let staging = root.appendingPathComponent("staging")
        let batch = inbox.appending(path: "batch", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        for name in ["Screenshot-A.PNG", "screenshot-b.png", "other.png", "Screenshot.webp"] {
            try image.write(to: staging.appendingPathComponent(name))
        }
        try image.write(to: output.appendingPathComponent("screenshot.png"))
        try movie.write(to: inbox.appendingPathComponent("too-small.mov"))
        try files.moveItem(at: staging, to: batch)
        try await DesktopTests.waitUntil { accepted.count >= 4 && pending.isEmpty }
        precondition(accepted == [item, recording, paused, batch.appendingPathComponent("Screenshot-A.PNG")])
        let shot = batch.appendingPathComponent("Screenshot-A.PNG")
        precondition(options.images.accepts(shot, relative: "batch/Screenshot-A.PNG", bytes: Int64(image.count)))
        precondition(!options.images.accepts(shot, relative: "Output/Screenshot-A.PNG", bytes: Int64(image.count)))
        precondition(!options.images.accepts(shot, relative: "batch/Screenshot-A.PNG", bytes: Int64(image.count + 1)))
        precondition(!options.images.accepts(item, relative: "photo.png", bytes: Int64(image.count)))
        precondition(!options.images.accepts(longEdge: 4))
        precondition(options.images.accepts(longEdge: 3))
        print("PASS independent folder watches, settling, deduplication, filters, locks and paused queue recovery")
    }
}
