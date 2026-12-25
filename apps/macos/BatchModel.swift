import Combine
import Foundation

enum BatchRouting {
    static func hasBatchHint(_ urls: [URL], threshold: Int) -> Bool {
        let first = urls.first.map { VideoOptions.matches($0.path) }
        return urls.count >= threshold || urls.contains {
            $0.hasDirectoryPath || VideoOptions.matches($0.path) != first
        }
    }

    static func requiresWindow(_ urls: [URL], threshold: Int) async -> Bool {
        if hasBatchHint(urls, threshold: threshold) { return true }
        // Some drag providers omit the directory hint. Avoid a synchronous
        // volume lookup in the drag receiver or on the main actor.
        return urls.contains { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }
}

struct BatchRow: Identifiable {
    let id: Int
    let source: String
    let relativeDirectory: String
    let issue: String?
    let isVideo: Bool
    var override: ImageOptions?
    var result: CardItem?
    var lastExport: String?
    var submittedOptions: ImageOptions?
    var runID: UUID?

    var name: String { (source as NSString).lastPathComponent }
    var status: String { result?.status ?? (issue == nil ? "ready" : "excluded") }
    var issueLabel: String? {
        switch issue {
        case nil: nil
        case "duplicate_input": "Duplicate path"
        case "symbolic_link": "Symbolic link"
        case "unsupported_entry": "Unsupported entry"
        case "depth_limit": "Folder too deep"
        case "invalid_path": "Invalid path"
        default: "Can’t read entry"
        }
    }

    func options(in configuration: BatchConfiguration) -> ImageOptions {
        var options = isVideo
            ? configuration.defaults.forVideo(configuration.effectiveVideo(for: override?.video))
            : configuration.effective(for: override)
        let hasRoot = options.directory != nil || options.temporary
        options.batchRelativeDirectory = hasRoot && configuration.preserveFolders ? relativeDirectory : ""
        return options
    }
}

struct BatchTotals {
    var count = 0
    var published = 0
    var skipped = 0
    var failed = 0
    var cancelled = 0
    var savings: Int64 = 0
    var completed: Int { published + skipped + failed + cancelled }

    mutating func record(_ item: CardItem) {
        switch item.status {
        case "published":
            published += 1
            if let before = item.inputBytes, let after = item.outputBytes {
                savings += Int64(before) - Int64(after)
            }
        case "failed": failed += 1
        case "skipped": skipped += 1
        case "cancelled": cancelled += 1
        default: break
        }
    }

    func remainingSeconds(elapsed: TimeInterval) -> Int? {
        guard elapsed >= 3, completed >= 5, completed < count, published + skipped >= 5,
              cancelled == 0 else { return nil }
        return max(1, Int((elapsed * Double(count - completed) / Double(completed)).rounded()))
    }
}

/// Visible cells request advisory output paths. Serialize decodes even across
/// changes of revision, and reuse earlier proposals when scrolling back.
actor BatchPreviews {
    private var revision = -1
    private var planner: BatchPlanner?
    private var results: [Int: BatchPreview] = [:]
    private let cache: ExportCache
    private let memory: UInt32

    init(cache: ExportCache, memory: Int) {
        self.cache = cache
        self.memory = UInt32(memory)
    }

    func preview(_ row: BatchRow, options: ImageOptions, revision: Int) async -> BatchPreview? {
        var options = options
        if options.temporary {
            guard let folder = try? await cache.directory() else {
                return BatchPreview(path: nil, error: "invalid_destination")
            }
            options.directory = folder
        }
        guard !Task.isCancelled, revision >= self.revision else { return nil }
        if revision != self.revision {
            self.revision = revision
            planner = BatchPlanner(memoryMib: memory)
            results.removeAll()
        }
        if let result = results[row.id] { return result }
        guard row.issue == nil, options.validation == nil else { return nil }
        let result = planner?.preview(source: row.source, export: options.batchExport)
        results[row.id] = result
        return result
    }
}

@MainActor
final class BatchModel: ObservableObject {
    enum Phase { case idle, discovering, working, paused, stopping }
    enum Scope { case unprocessed, failures, selected }

    let preferences: Preferences
    let previews: BatchPreviews
    private let bridge: JobBridge
    private let cache: ExportCache
    private var nextIndex = 0
    private var seen: Set<String> = []
    private var pending: [URL] = []
    private var discovery: Task<Void, Never>?
    private var execution: Task<Void, Never>?
    private var runner: BatchRunner?
    private var stopped = false
    private var includesVideo = false
    private var started = ProcessInfo.processInfo.systemUptime
    private var accumulated = 0.0
    private var temporaryOutputs: Set<URL> = []
    private(set) var runID: UUID?
    private(set) var previewRevision = 0
    var onStart: (() -> Void)?

    @Published private(set) var rows: [BatchRow] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var totals = BatchTotals()
    @Published var configuration: BatchConfiguration {
        didSet { if oldValue != configuration { previewRevision += 1 } }
    }
    @Published var selection: Set<Int> = []
    @Published var notice: String?
    @Published var previewURL: URL?

    init(bridge: JobBridge, preferences: Preferences, cache: ExportCache, defaults: ImageOptions) {
        self.bridge = bridge
        self.preferences = preferences
        self.cache = cache
        previews = BatchPreviews(cache: cache, memory: preferences.memoryMB)
        configuration = BatchConfiguration(defaults: defaults, videoDefaults: preferences.videoOptions,
                                           preserveFolders: preferences.preserveFolders)
    }

    var busy: Bool { phase != .idle }
    var running: Bool { runner != nil }
    var protectedFiles: Set<URL> {
        var urls = temporaryOutputs
        for row in rows { urls.insert(URL(fileURLWithPath: row.source, isDirectory: false)) }
        if let previewURL { urls.insert(previewURL) }
        return urls
    }
    var remainingSeconds: Int? {
        // A handful of stills cannot predict an unprobed recording's duration.
        guard phase == .working, !includesVideo else { return nil }
        return totals.remainingSeconds(elapsed: accumulated + ProcessInfo.processInfo.systemUptime - started)
    }

    // A mixed selection has two independent editors. Neither may copy the
    // first row's codec, destination or template onto the other media type.
    var selectedCounts: (images: Int, videos: Int) {
        var counts = (images: 0, videos: 0)
        guard !selection.isEmpty else { return counts }
        for row in rows where selection.contains(row.id) && row.issue == nil {
            if row.isVideo { counts.videos += 1 } else { counts.images += 1 }
        }
        return counts
    }

    var selectedOptions: ImageOptions? {
        get { rows.first { !$0.isVideo && $0.issue == nil && selection.contains($0.id) }?.override }
        set { setOverrides(newValue, videos: false) }
    }

    var selectedVideoOptions: VideoOptions? {
        get { rows.first { $0.isVideo && $0.issue == nil && selection.contains($0.id) }?.override?.video }
        set { setOverrides(newValue.map(configuration.defaults.forVideo), videos: true) }
    }

    private func setOverrides(_ options: ImageOptions?, videos: Bool) {
        guard !busy else { return }
        var changed = rows
        for i in rows.indices where selection.contains(rows[i].id) && rows[i].issue == nil && rows[i].isVideo == videos {
            changed[i].override = options
        }
        previewRevision += 1
        rows = changed
    }

    func add(_ urls: [URL]) {
        guard !stopped, !urls.isEmpty, urls.allSatisfy({
            $0.isFileURL && ["", "localhost"].contains($0.host ?? "")
        }) else { return }
        pending += urls
        if busy {
            notice = "New files will be added after the current operation."
        } else {
            scan()
        }
    }

    private func scan() {
        guard !pending.isEmpty, !stopped else { return }
        let roots = pending.map(\.path)
        pending.removeAll()
        var excluded = rows.compactMap(\.lastExport)
        if let folder = configuration.effective().directory { excluded.append(folder.path) }
        if let folder = configuration.effectiveVideo().directory { excluded.append(folder.path) }
        phase = .discovering
        notice = nil
        let previousCount = rows.count
        discovery = Task {
            await Self.scan(roots: roots, excluded: excluded) { [weak self] page in
                self?.append(page)
            }
            if Task.isCancelled {
                notice = "Scan stopped. Files already listed are available for review."
            } else if rows.count == previousCount {
                notice = "No new files found."
            }
            phase = .idle
            discovery = nil
            scan()
        }
    }

    private nonisolated static func scan(roots: [String], excluded: [String],
                                         append: @MainActor ([DiscoveredInput]) -> Void) async {
        let cursor = BatchDiscovery(roots: roots, excluding: excluded)
        while !Task.isCancelled && !cursor.isDone() {
            let page = cursor.nextPage(limit: 96)
            if !Task.isCancelled && !page.isEmpty { await append(page) }
        }
    }

    private func append(_ page: [DiscoveredInput]) {
        guard !stopped, !Task.isCancelled else { return }
        rows.append(contentsOf: page.map { file in
            var issue = file.issue
            if issue == nil && !seen.insert(file.source).inserted { issue = "duplicate_input" }
            defer { nextIndex += 1 }
            return BatchRow(id: nextIndex, source: file.source, relativeDirectory: file.relativeDirectory,
                            issue: issue, isVideo: VideoOptions.matches(file.source))
        })
    }

    func remove(_ ids: Set<Int>) {
        guard !busy, !ids.isEmpty else { return }
        selection.subtract(ids)
        rows.removeAll { ids.contains($0.id) }
        seen = Set(rows.filter { $0.issue == nil }.map(\.source))
        previewRevision += 1
        notice = nil
        if rows.isEmpty {
            totals = BatchTotals()
            runID = nil
            temporaryOutputs.removeAll()
        }
    }

    private func includes(_ row: BatchRow, scope: Scope) -> Bool {
        switch scope {
        case .unprocessed: row.result == nil
        case .failures: row.result?.status == "failed"
        case .selected: selection.contains(row.id) && row.issue == nil
        }
    }

    func canStart(_ scope: Scope) -> Bool {
        !stopped && !busy && rows.contains { includes($0, scope: scope) }
    }

    func start(_ scope: Scope = .unprocessed) {
        guard canStart(scope) else { return }
        let settings = configuration
        let limit = preferences.batchLimit
        let run = UUID()
        var inputs: [BatchInput] = []
        var validated = Set<BatchExport>()
        var positions: [Int: Int] = [:]
        var snapshot = rows
        var summary = BatchTotals()
        // Freeze the UTC naming tokens once, including rows still waiting for a slot.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let instant = Date()
        let year = String(format: "%04d", calendar.component(.year, from: instant))
        let month = String(format: "%02d", calendar.component(.month, from: instant))
        for i in rows.indices where includes(rows[i], scope: scope) {
            let row = rows[i]
            var options = row.options(in: settings)
            if row.issue == nil, (options.geometry == nil || validated.insert(options.batchExport).inserted),
               let error = options.validation {
                notice = "\(row.name) · \(error)"
                return
            }
            snapshot[i].submittedOptions = options
            options.nameTemplate = options.nameTemplate
                .replacingOccurrences(of: "{year}", with: year)
                .replacingOccurrences(of: "{month}", with: month)
            let excluded = row.issue != nil
            let status = excluded ? "skipped" : "pending"
            let item = CardItem(jobID: 0, index: UInt32(row.id), source: row.source,
                                phase: excluded ? "finished" : "queued", status: status, progress: nil,
                                inputBytes: nil, outputBytes: nil, destination: nil, error: row.issue)
            snapshot[i].result = item
            snapshot[i].runID = run
            summary.count += 1
            if excluded {
                summary.record(item)
            } else {
                inputs.append(BatchInput(index: row.id, source: row.source, options: options))
                positions[row.id] = i
            }
        }

        let runner = BatchRunner(bridge: bridge)
        self.runner = runner
        runID = run
        includesVideo = inputs.contains { $0.options.video != nil }
        phase = .working
        rows = snapshot
        totals = summary
        started = ProcessInfo.processInfo.systemUptime
        accumulated = 0
        notice = nil
        preferences.recentBatch = settings
        onStart?()
        execution = Task { [self] in
            var prepared: [BatchInput] = []
            var unavailable: [(Int, CardItem)] = []
            let usesCache = inputs.contains { $0.options.temporary }
            let folder = usesCache ? try? await cache.directory() : nil
            for input in inputs {
                var options = input.options
                if options.temporary {
                    guard let folder else {
                        unavailable.append((input.index, input.finished(error: "invalid_destination")))
                        continue
                    }
                    options.directory = folder
                }
                prepared.append(BatchInput(index: input.index, source: input.source, options: options))
            }
            if !unavailable.isEmpty { apply(unavailable, positions: positions) }
            await runner.run(prepared, limit: limit) { [weak self] changes in
                self?.apply(changes, positions: positions)
            }
            if usesCache {
                let urls = inputs.compactMap { input -> URL? in
                    guard input.options.temporary, let i = positions[input.index],
                          let path = rows[i].result?.resultPath else { return nil }
                    return URL(fileURLWithPath: path, isDirectory: false)
                }
                temporaryOutputs.formUnion(urls)
                await cache.mark(urls)
            }
            self.runner = nil
            execution = nil
            previewRevision += 1
            phase = .idle
            scan()
        }
    }

    private func apply(_ changes: [(Int, CardItem)], positions: [Int: Int]) {
        var updated = rows
        var summary = totals
        for (index, item) in changes {
            guard let i = positions[index], rows[i].result?.pending == true else { continue }
            updated[i].result = item
            if let path = item.resultPath { updated[i].lastExport = path }
            summary.record(item)
        }
        rows = updated
        totals = summary
    }

    func togglePause() {
        if phase == .working {
            runner?.pause()
            accumulated += ProcessInfo.processInfo.systemUptime - started
            phase = .paused
        } else if phase == .paused {
            started = ProcessInfo.processInfo.systemUptime
            phase = .working
            runner?.resume()
        }
    }

    func cancel() {
        guard busy else { return }
        phase = .stopping
        runner?.cancel()
        discovery?.cancel()
    }

    func shutdown() async {
        stopped = true
        cancel()
        await execution?.value
    }
}
