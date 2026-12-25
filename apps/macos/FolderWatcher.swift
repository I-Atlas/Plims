import CoreServices
import Darwin
import Foundation

struct WatchOptions: Codable, Equatable, Sendable {
    static let folderLimit = 16
    var folders: [URL] = []
    var paused = false
    var copyBack = false
    var images = WatchFilter()
    var videos = WatchFilter()

    fileprivate func filter(for url: URL, root: URL) -> WatchFilter? {
        // A nested watch owns its subtree, including when its exclusions differ.
        guard !folders.contains(where: {
            $0.path.hasPrefix(root.path + "/") && url.path.hasPrefix($0.path + "/")
        }) else { return nil }
        return VideoOptions.matches(url.path) ? videos : images
    }
}

struct WatchFilter: Codable, Equatable, Sendable {
    static let limitRange = 1...64
    var enabled = true
    var extensions = ""
    var nameContains = ""
    var minBytes = 0
    var maxBytes = 0
    var minLongEdge = 0
    var maxLongEdge = 0
    var limit = 16
    var excludedPaths = ""

    func accepts(_ file: URL, relative: String, bytes: Int64) -> Bool {
        guard enabled, Self.limitRange.contains(limit),
              minBytes >= 0, maxBytes >= 0, bytes >= minBytes, maxBytes == 0 || bytes <= maxBytes,
              nameContains.isEmpty || file.lastPathComponent.localizedCaseInsensitiveContains(nameContains)
        else { return false }
        let allowed = list(extensions)
        let ext = file.pathExtension.lowercased()
        guard allowed.isEmpty || allowed.contains(ext) || allowed.contains("." + ext) else { return false }
        let path = relative.lowercased()
        return !list(excludedPaths).contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    func accepts(longEdge: Int) -> Bool {
        minLongEdge >= 0 && maxLongEdge >= 0 && longEdge >= minLongEdge &&
            (maxLongEdge == 0 || longEdge <= maxLongEdge)
    }

    private func list(_ text: String) -> [String] {
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "/"))
        return text.lowercased().split { $0 == "," || $0.isNewline }
            .map { $0.trimmingCharacters(in: trim) }.filter { !$0.isEmpty }
    }
}

/// Keep one independent, cancellable observation loop per selected directory.
/// Only pending paths from a paused queue survive launch. A saved path cannot
/// trigger a read: it must also occur in a fresh scan of the selected root.
@MainActor
final class FolderWatcher {
    var onStatus: (([URL], [URL]) -> Void)?
    var onReady: ((URL) async -> Bool)?
    private var options = WatchOptions()
    private var workers: [URL: Task<Void, Never>] = [:]
    private var pending: [URL: [URL]] = [:]
    private var unavailable: Set<URL> = []
    private let interval: Duration
    private let defaults: UserDefaults?
    private static let key = "Plims.pausedFolderQueue.v1"
    private var saved: [String: [String]]

    init(defaults: UserDefaults? = nil, interval: Duration = .seconds(1)) {
        self.interval = interval
        self.defaults = defaults
        saved = defaults?.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
    }

    var isReady: Bool { !workers.isEmpty && pending.count == workers.count && unavailable.isEmpty }

    func update(_ options: WatchOptions) {
        self.options = options
        var paths = Set<String>()
        let roots = options.folders.prefix(WatchOptions.folderLimit).filter { paths.insert($0.path).inserted }
        self.options.folders = roots
        let removed = workers.keys.filter { !roots.contains($0) }
        for root in removed {
            workers.removeValue(forKey: root)?.cancel()
            pending[root] = nil
            unavailable.remove(root)
        }
        for root in roots where workers[root] == nil {
            let restore = Set(saved[root.path] ?? [])
            workers[root] = Task.detached(priority: .utility) { [weak self, interval] in
                var scan = FolderScan(root: root, restore: restore)
                var events: FolderEvents?
                while !Task.isCancelled, let choices = await self?.options {
                    if scan.idle || choices.paused, events?.needsScan() == false {
                        try? await Task.sleep(for: interval)
                        continue
                    }
                    let available = scan.refresh(choices)
                    if !available { events = nil }
                    else if events == nil { events = FolderEvents(root) }
                    await self?.report(scan.paths, root: root, available: available)
                    if available && !choices.paused {
                        for path in scan.paths {
                            guard !Task.isCancelled else { return }
                            guard await self?.options == choices else { break }
                            guard let edge = await scan.probeIfSettled(path) else { continue }
                            guard let accepted = await self?.submit(path, root: root, edge: edge, choices: choices)
                            else { break }
                            scan.finished(path, accepted: accepted)
                        }
                        await self?.report(scan.paths, root: root, available: true)
                    }
                    try? await Task.sleep(for: interval)
                }
            }
        }
        persist()
        if !removed.isEmpty { publish() }
    }

    func stop() {
        for worker in workers.values { worker.cancel() }
        workers.removeAll()
        pending.removeAll()
        unavailable.removeAll()
        publish()
    }

    private func submit(_ path: URL, root: URL, edge: Int, choices: WatchOptions) async -> Bool? {
        guard !Task.isCancelled, choices == options, let onReady else { return nil }
        guard let filter = options.filter(for: path, root: root), filter.accepts(longEdge: edge) else { return true }
        return await onReady(path)
    }

    private func report(_ paths: [URL], root: URL, available: Bool) {
        guard !Task.isCancelled, pending[root] != paths || unavailable.contains(root) == available else { return }
        pending[root] = paths
        if available { unavailable.remove(root) } else { unavailable.insert(root) }
        persist()
        publish()
    }

    private func publish() {
        onStatus?(options.folders.flatMap { pending[$0] ?? [] }, options.folders.filter(unavailable.contains))
    }

    private func persist() {
        guard let defaults else { return }
        var next: [String: [String]] = [:]
        if options.paused {
            for root in options.folders {
                if let paths = pending[root], !unavailable.contains(root) {
                    if !paths.isEmpty { next[root.path] = paths.map { String($0.path.dropFirst(root.path.count + 1)) } }
                } else {
                    next[root.path] = saved[root.path]
                }
            }
        }
        guard next != saved else { return }
        saved = next
        if saved.isEmpty { defaults.removeObject(forKey: Self.key) }
        else { defaults.set(saved, forKey: Self.key) }
    }
}

/// FSEvents are hints only. Collapse bursts, check periodically for missed
/// events and fall back to polling if the service cannot start. No event path
/// is trusted as an input. Start after checking that the root is local.
private final class FolderEvents {
    private let signal = ChangeFlag()
    private var stream: FSEventStreamRef?
    private var lastScan = ContinuousClock.now

    private final class ChangeFlag {
        private let lock = NSLock()
        private var changed = true
        func notify() { lock.withLock { changed = true } }
        func consume() -> Bool {
            lock.withLock {
                defer { changed = false }
                return changed
            }
        }
    }

    init(_ root: URL) {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(signal).toOpaque(),
            retain: { info in
                if let info { _ = Unmanaged<ChangeFlag>.fromOpaque(info).retain() }
                return info
            },
            release: { info in
                if let info { Unmanaged<ChangeFlag>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        guard let source = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            if let info { Unmanaged<ChangeFlag>.fromOpaque(info).takeUnretainedValue().notify() }
        }, &context, [root.path] as CFArray, UInt64.max, 0.15,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return }
        FSEventStreamSetDispatchQueue(source, .global(qos: .utility))
        if FSEventStreamStart(source) { stream = source }
        else {
            FSEventStreamInvalidate(source)
            FSEventStreamRelease(source)
        }
    }

    func needsScan() -> Bool {
        guard stream == nil || signal.consume() || .now - lastScan > .seconds(30) else { return false }
        lastScan = .now
        return true
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

/// Metadata only. File changes replace the candidate and restart its quiet
/// period. Retries on this version stop without hiding later edits.
private struct WatchStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let bytes: off_t
    let seconds: Int
    let nanoseconds: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}

private struct FolderScan {
    let root: URL
    var restore: Set<String>
    private var previous: [URL: WatchStamp]?
    private var directory: WatchStamp?
    private var inaccessible: Set<String> = []
    private struct Candidate {
        var unchanged = 0
        var failures = 0
        var edge: Int?
    }
    private var queue: [URL: Candidate] = [:]
    var idle: Bool { queue.isEmpty }
    var paths: [URL] { queue.keys.sorted { $0.path < $1.path } }

    init(root: URL, restore: Set<String>) {
        self.root = root
        self.restore = restore
    }

    mutating func refresh(_ options: WatchOptions) -> Bool {
        var denied: Set<String> = []
        guard let current = snapshot(denied: &denied) else {
            // Reconnection establishes a new baseline, preserving pending
            // candidates without importing unrelated pre-existing content.
            if previous != nil {
                restore = Set(queue.keys.map(relative))
                previous = nil
            }
            return false
        }
        defer {
            previous = current
            restore.removeAll()
            inaccessible = denied
        }
        var changed: [URL] = []
        for (url, stamp) in current {
            if let previous {
                if previous[url] != stamp,
                   !inaccessible.contains(where: { url.path == $0 || url.path.hasPrefix($0 + "/") }) {
                    changed.append(url)
                }
            } else if restore.contains(relative(url)) {
                changed.append(url)
            }
        }
        for url in queue.keys {
            guard let stamp = current[url], previous?[url] == stamp, matches(url, stamp, options) else {
                queue[url] = nil
                continue
            }
            queue[url]?.unchanged += 1
        }
        // Count limits apply separately to each media type in this wave.
        var images = 0, videos = 0
        for url in changed.sorted(by: { $0.path < $1.path }) {
            guard queue.count < 256 else { break }
            guard let stamp = current[url], matches(url, stamp, options),
                  getxattr(url.path, "org.plims.generated", nil, 0, 0, XATTR_NOFOLLOW) < 0 && errno == ENOATTR
            else { continue }
            if VideoOptions.matches(url.path) {
                guard videos < options.videos.limit || previous == nil else { continue }
                videos += 1
            } else {
                guard images < options.images.limit || previous == nil else { continue }
                images += 1
            }
            queue[url] = Candidate()
        }
        return true
    }

    private func relative(_ url: URL) -> String { String(url.path.dropFirst(root.path.count + 1)) }

    private func matches(_ url: URL, _ stamp: WatchStamp, _ options: WatchOptions) -> Bool {
        options.filter(for: url, root: root)?.accepts(url, relative: relative(url), bytes: stamp.bytes) == true
    }

    mutating func finished(_ url: URL, accepted: Bool) {
        if accepted || (queue[url]?.failures ?? 0) >= 3 { queue[url] = nil }
        else { queue[url]?.failures += 1 }
    }

    mutating func probeIfSettled(_ url: URL) async -> Int? {
        guard let candidate = queue[url], candidate.unchanged >= 2, let stamp = previous?[url] else { return nil }
        let probe = VideoOptions.matches(url.path) ? WatchProbe.movies : WatchProbe.images
        guard let edge = await probe.longEdge(url, stamp: stamp, cached: candidate.edge) else {
            finished(url, accepted: false)
            return nil
        }
        queue[url]?.edge = edge
        return edge
    }

    private static let imageTypes: Set<String> = {
        var types = Set(imageCapabilities().filter(\.read).map(\.fileExtension))
        if types.contains("jpg") { types.insert("jpeg") }
        return types
    }()

    private static func supported(_ url: URL) -> Bool {
        guard imageTypes.contains(url.pathExtension.lowercased()) || VideoOptions.matches(url.path) else { return false }
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        return !stem.hasSuffix("~") &&
            stem.range(of: #"\.(plims(-[0-9]+)?|part|partial|tmp|temp|download|crdownload)$"#,
                       options: .regularExpression) == nil
    }

    /// Physical traversal never follows directory symlinks or crosses volumes.
    /// Refuse oversized trees rather than treating an incomplete scan as a set
    /// of deletions followed by a wave of new files on the next pass.
    private mutating func snapshot(denied: inout Set<String>) -> [URL: WatchStamp]? {
        let staging = "org.plims.Plims.Clipboard"
        guard root.isFileURL, ["", "localhost"].contains(root.host ?? ""), root.path.hasPrefix("/"),
              root.path != "/", !root.pathComponents.contains(".."), !root.path.contains("\0"),
              !root.pathComponents.contains(where: { $0.caseInsensitiveCompare(staging) == .orderedSame })
        else { return nil }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var volume = statfs()
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              fgetxattr(fd, "org.plims.generated", nil, 0, 0, 0) >= 0 || errno == ENOATTR else { return nil }
        if let directory, directory.device != metadata.st_dev || directory.inode != metadata.st_ino {
            previous = nil
            restore.removeAll()
            queue.removeAll()
        }
        directory = WatchStamp(metadata)
        return root.path.withCString { path -> [URL: WatchStamp]? in
            var paths: [UnsafeMutablePointer<CChar>?] = [UnsafeMutablePointer(mutating: path), nil]
            guard let tree = fts_open(&paths, FTS_NOCHDIR | FTS_PHYSICAL | FTS_XDEV, nil) else { return nil }
            defer { fts_close(tree) }
            var files: [URL: WatchStamp] = [:]
            var count = 0
            while let next = fts_read(tree) {
                let entry = next.pointee
                if entry.fts_info == FTS_DP { continue }
                count += 1
                guard count <= 50_000, !Task.isCancelled else { return nil }
                if entry.fts_level == 0 {
                    guard entry.fts_info == FTS_D, entry.fts_statp.pointee.st_dev == metadata.st_dev,
                          entry.fts_statp.pointee.st_ino == metadata.st_ino else { return nil }
                }
                if entry.fts_info == FTS_DNR || entry.fts_info == FTS_NS || entry.fts_info == FTS_ERR {
                    if entry.fts_errno != ENOENT, let path = String(validatingCString: entry.fts_path) {
                        denied.insert(path)
                    }
                    continue
                }
                guard entry.fts_info == FTS_F || entry.fts_info == FTS_D else { continue }
                guard let string = String(validatingCString: entry.fts_path) else { continue }
                let directory = entry.fts_info == FTS_D
                let url = URL(fileURLWithPath: string, isDirectory: directory)
                let hidden = url.lastPathComponent.hasPrefix(".") || entry.fts_statp.pointee.st_flags & UInt32(SF_DATALESS) != 0
                if directory {
                    let privateInputs = url.lastPathComponent.caseInsensitiveCompare(staging) == .orderedSame
                    if entry.fts_level > 0 && (hidden || privateInputs || entry.fts_level >= 64 ||
                            (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true) {
                        fts_set(tree, next, FTS_SKIP)
                    }
                } else if !hidden && Self.supported(url) {
                    files[url] = WatchStamp(entry.fts_statp.pointee)
                }
            }
            return errno == 0 ? files : nil
        }
    }
}

/// One full image probe and one video helper across all roots. Keep both
/// outside the main actor and avoid decoding again when the queue is full.
private actor WatchProbe {
    static let images = WatchProbe()
    static let movies = WatchProbe()

    func longEdge(_ url: URL, stamp: WatchStamp, cached: Int?) -> Int? {
        guard !Task.isCancelled else { return nil }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY | O_SHLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        func unchanged() -> Bool {
            var info = stat()
            return fstat(fd, &info) == 0 && WatchStamp(info) == stamp &&
                fgetxattr(fd, "org.plims.generated", nil, 0, 0, 0) < 0 && errno == ENOATTR
        }
        guard unchanged() else { return nil }
        if let cached { return cached }
        let edge: Int
        if VideoOptions.matches(url.path) {
            // This probe only checks geometry. Do not require AAC passthrough
            // before a user's audio conversion or removal policy is applied.
            var probe = VideoOptions()
            probe.audio = .remove
            guard let info = probeVideo(path: url.path, options: probe.request) else { return nil }
            edge = Int(max(info.width, info.height))
        } else {
            guard case .success(let info) = probeImage(path: url.path) else { return nil }
            edge = Int(max(info.width, info.height))
        }
        var current = stat()
        guard unchanged(), lstat(url.path, &current) == 0, WatchStamp(current) == stamp else { return nil }
        return edge
    }
}
