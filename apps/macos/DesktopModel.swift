import AppKit
import Combine

/// Keep filesystem work and blocking calls into Rust off the app's main actor.
actor JobBridge {
    private var engine: (any DesktopEngineProtocol)?
    private var stopped = false
    private let workers: UInt32
    private let memory: UInt32

    init(engine: (any DesktopEngineProtocol)? = nil, workers: Int = 2, memory: Int = 256) {
        self.engine = engine
        self.workers = UInt32(workers)
        self.memory = UInt32(memory)
    }

    func submit(_ paths: [String], dropped: Bool, options: ImageOptions) -> DesktopSubmission {
        guard !stopped else { return DesktopSubmission(jobId: nil, error: "shutdown") }
        if engine == nil {
            do {
                let support = try FileManager.default.url(
                    for: .applicationSupportDirectory, in: .userDomainMask,
                    appropriateFor: nil, create: true
                )
                let journal = support.appending(path: "Plims/Stages", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(
                    at: journal, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                engine = DesktopEngine.configured(stateDir: journal.path, workers: workers, memoryMib: memory)
            } catch {
                return DesktopSubmission(jobId: nil, error: "storage_failed")
            }
        }
        guard let engine else { return DesktopSubmission(jobId: nil, error: "worker_failed") }
        return engine.submitConfigured(
            paths: paths, dropped: dropped, request: options.request, outputDirectory: options.directory?.path,
            nameTemplate: options.nameTemplate.isEmpty ? nil : options.nameTemplate,
            strong: options.action == .optimize && options.strongOptimize
        )
    }

    func snapshot(_ jobID: UInt64) -> [DesktopItem] {
        engine?.snapshot(jobId: jobID) ?? []
    }

    func cancel(_ jobID: UInt64) { engine?.cancel(jobId: jobID) }
    func forget(_ jobID: UInt64) { engine?.forget(jobId: jobID) }

    func shutdown() {
        stopped = true
        engine?.shutdown()
        engine = nil
    }
}

/// Clipboard reads are limited to file references during explicit cache
/// cleanup. Auto-copy checks only the revision observed when the user dropped.
@MainActor
protocol ResultClipboard {
    var revision: Int { get }
    func write(_ urls: [URL]) -> Bool
    func referencedFiles() -> [URL]?
}

@MainActor
struct SystemClipboard: ResultClipboard {
    var revision: Int { NSPasteboard.general.changeCount }

    func write(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let board = NSPasteboard.general
        board.clearContents()
        return board.writeObjects(urls.map { $0 as NSURL })
    }

    func referencedFiles() -> [URL]? {
        let board = NSPasteboard.general
        let before = board.changeCount
        guard let types = board.types else { return nil }
        guard types.contains(.fileURL) else { return [] }
        guard let urls = board.readObjects(forClasses: [NSURL.self],
                                           options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, board.changeCount == before else { return nil }
        return urls
    }
}

@MainActor
final class DesktopModel: ObservableObject {
    @Published private(set) var items: [CardItem] = []
    @Published var notice: String?
    @Published var settings: ImageOptions {
        didSet {
            if oldValue.rows != settings.rows { onLayoutChange?() }
            if notice != nil { notice = nil }
        }
    }
    @Published var shortcut = ""
    @Published var hovering = false
    @Published var strongDrop = false
    @Published var dropPreview: String?
    @Published var selectedID: String?
    @Published var previewURL: URL?
    @Published var editingItem: CardItem?
    @Published var optionsExpanded = false { didSet { onLayoutChange?() } }
    @Published var passive = false { didSet { onLayoutChange?() } }
    @Published private(set) var lastDismissed: CardItem?

    let preferences: Preferences
    private let bridge: JobBridge
    private let cache: ExportCache
    private let clipboard: any ResultClipboard
    private var watch: Task<Void, Never>?
    private var visible = false
    private var stopped = false
    private var activeDrags: Set<URL> = []
    private var copyRevisions: [UInt64: Int] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private struct Run {
        let options: ImageOptions
        let initial: ImageOptions
        let previousID: String?
    }
    private var runs: [String: Run] = [:]
    var onLayoutChange: (() -> Void)?
    var onSubmission: (() -> Void)?
    var onFinished: ((_ copied: Bool) -> Void)?

    init(bridge: JobBridge? = nil, preferences: Preferences = Preferences(), cache: ExportCache = ExportCache(),
         clipboard: any ResultClipboard = SystemClipboard()) {
        self.bridge = bridge ?? JobBridge(workers: preferences.workers, memory: preferences.memoryMB)
        self.preferences = preferences
        self.cache = cache
        self.clipboard = clipboard
        settings = preferences.imageOptions
        configureOutput(preferences.outputPolicy, folder: preferences.folder, template: preferences.nameTemplate)
        preferences.$imageOptions.dropFirst().sink { [weak self] value in
            guard let self else { return }
            settings = value
            configureOutput(preferences.outputPolicy, folder: preferences.folder, template: preferences.nameTemplate)
        }.store(in: &subscriptions)
        Publishers.CombineLatest3(preferences.$outputPolicy, preferences.$folder, preferences.$nameTemplate)
            .dropFirst().sink { [weak self] policy, folder, name in
                self?.configureOutput(policy, folder: folder, template: name)
            }.store(in: &subscriptions)
    }

    private func configureOutput(_ policy: OutputPolicy, folder: URL?, template: String) {
        settings.directory = policy == .folder ? folder : nil
        settings.temporary = policy == .temporary
        settings.nameTemplate = template
    }

    var compact: Bool {
        preferences.presentation == .compact ||
            (preferences.presentation == .automatic && items.count >= preferences.compactThreshold)
    }

    var canRestore: Bool { lastDismissed != nil }
    var dragging: Bool { !activeDrags.isEmpty }
    var showsOptions: Bool { items.isEmpty || optionsExpanded }
    var selected: CardItem? { items.first { $0.id == selectedID } }
    var dropOptions: ImageOptions { settings.forDrop(strong: strongDrop) }

    func selectNext(by offset: Int) {
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == selectedID } ?? (offset > 0 ? -1 : items.count)
        selectedID = items[max(0, min(items.count - 1, current + offset))].id
    }

    func options(for item: CardItem) -> ImageOptions { runs[item.id]?.options ?? settings }
    func initialOptions(for item: CardItem) -> ImageOptions { runs[item.id]?.initial ?? settings }

    func setVisible(_ value: Bool) {
        visible = value
        if !value {
            if !needsCompletion {
                watch?.cancel()
                watch = nil
            }
            hovering = false
            strongDrop = false
            dropPreview = nil
        } else {
            watchIfNeeded()
        }
    }

    /// Keep a headless snapshot consumer only when completion has a side effect
    /// or Silent was chosen. The hosting view is detached while hidden.
    private var needsCompletion: Bool {
        !copyRevisions.isEmpty || preferences.presentation == .silent ||
            items.contains { $0.pending && runs[$0.id]?.options.temporary == true }
    }

    func submit(_ urls: [URL], dropped: Bool, selection: ImageOptions? = nil, replacing item: CardItem? = nil) async {
        guard !stopped, !urls.isEmpty else { return }
        let options = selection ?? settings
        notice = options.validation
        guard notice == nil else { return }
        let paths = urls.map(\.path)
        let revision = dropped && preferences.autoCopy ? clipboard.revision : nil
        let initial = item.map { initialOptions(for: $0) } ?? options
        var resolved = options
        if options.temporary {
            do {
                resolved.directory = try await cache.directory()
            } catch {
                notice = "Can’t open temporary storage. Choose an output folder."
                return
            }
        }
        let submission = await bridge.submit(paths, dropped: dropped, options: resolved)
        guard !stopped else { return }
        guard let jobID = submission.jobId else {
            switch submission.error {
            case "capacity": notice = "Queue full. Try a smaller batch or wait for current jobs."
            case "storage_failed": notice = "Can’t open Plims storage in Application Support."
            case "invalid_export": notice = "Check format, size and quality."
            case "invalid_template": notice = "Check the filename template in Settings."
            case "invalid_destination": notice = "Select a local output folder."
            case "unavailable_codec": notice = "This format is unavailable."
            default: notice = "Can’t start the job. Try reopening Plims."
            }
            return
        }
        copyRevisions[jobID] = revision
        let cards = paths.enumerated().map { index, path in
            CardItem(jobID: jobID, index: UInt32(index), source: path, phase: "queued",
                     status: "pending", progress: nil, inputBytes: nil, outputBytes: nil,
                     destination: nil, error: nil)
        }
        for card in cards {
            runs[card.id] = Run(options: options, initial: initial, previousID: item?.id)
        }
        items.insert(contentsOf: cards, at: 0)
        selectedID = cards.first?.id
        optionsExpanded = false
        onSubmission?()
        watchIfNeeded()
    }

    func rerun(_ item: CardItem, options: ImageOptions) {
        guard !item.pending, items.contains(where: { $0.id == item.id }) else { return }
        Task { await submit([URL(fileURLWithPath: item.source)], dropped: false, selection: options, replacing: item) }
    }

    private func watchIfNeeded() {
        guard visible || needsCompletion, !stopped, watch == nil, items.contains(where: \.pending) else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let pending = Set(items.lazy.filter(\.pending).map(\.jobID))
                if pending.isEmpty || !(visible || needsCompletion) {
                    watch = nil
                    return
                }
                for jobID in pending {
                    let updates = await bridge.snapshot(jobID)
                    // Closing and reopening may have installed a different task.
                    guard !Task.isCancelled, !stopped else { return }
                    apply(updates, to: jobID)
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private func apply(_ snapshot: [DesktopItem], to jobID: UInt64) {
        guard !snapshot.isEmpty else { return }
        var updated = items
        var replaced: Set<String> = []
        var temporary: [URL] = []
        for i in items.indices where items[i].jobID == jobID && items[i].pending {
            let index = Int(items[i].index)
            guard snapshot.indices.contains(index), snapshot[index].index == items[i].index else { continue }
            let item = snapshot[index]
            updated[i] = CardItem(
                jobID: jobID, index: item.index, source: item.source,
                phase: item.phase, status: item.status, progress: item.progress,
                inputBytes: item.inputBytes, outputBytes: item.outputBytes,
                destination: item.destination, error: item.error,
                inputWidth: item.inputWidth, inputHeight: item.inputHeight,
                outputWidth: item.outputWidth, outputHeight: item.outputHeight,
                inputFormat: item.inputFormat, outputFormat: item.outputFormat, inputTransparent: item.inputTransparent
            )
            if let path = updated[i].resultPath, let run = runs[updated[i].id] {
                if let id = run.previousID { replaced.insert(id) }
                if run.options.temporary { temporary.append(URL(fileURLWithPath: path)) }
            }
        }
        if !temporary.isEmpty { Task { [cache, temporary] in await cache.mark(temporary) } }
        if !replaced.isEmpty {
            updated.removeAll { replaced.contains($0.id) }
            for id in replaced where id != lastDismissed?.id { runs.removeValue(forKey: id) }
        }
        if updated != items {
            let changed = updated.count != items.count
            items = updated
            if changed {
                if selected == nil { selectedID = items.first?.id }
                onLayoutChange?()
            }
        }
        if !snapshot.contains(where: { $0.status == "pending" }) {
            Task { await bridge.forget(jobID) }
            var copied = false
            if let revision = copyRevisions.removeValue(forKey: jobID), clipboard.revision == revision {
                copied = copyFiles(items.filter { $0.jobID == jobID })
            }
            if !items.contains(where: \.pending) { onFinished?(copied) }
        }
    }

    func cancel(_ item: CardItem) {
        guard items.contains(where: { $0.id == item.id && $0.pending }) else { return }
        Task { await bridge.cancel(item.jobID) }
    }

    func dismiss(_ item: CardItem) {
        guard let current = items.first(where: { $0.id == item.id }), !current.pending else { return }
        removeFinished([current])
    }

    func clearFinished() { removeFinished(items.filter { !$0.pending }) }

    private func removeFinished(_ finished: [CardItem]) {
        guard let first = finished.first else { return }
        notice = nil
        if let old = lastDismissed { runs.removeValue(forKey: old.id) }
        lastDismissed = first
        let ids = Set(finished.map(\.id))
        items.removeAll { ids.contains($0.id) }
        for card in finished.dropFirst() { runs.removeValue(forKey: card.id) }
        if selected == nil { selectedID = items.first?.id }
        onLayoutChange?()
    }

    func restoreLast() {
        guard let item = lastDismissed else { return }
        items.insert(item, at: 0)
        selectedID = item.id
        lastDismissed = nil
        onLayoutChange?()
    }

    func renamed(_ item: CardItem, to url: URL) {
        guard let index = items.firstIndex(where: { $0.id == item.id && $0.resultPath == item.resultPath }) else { return }
        items[index].destination = url.path
    }

    func dragChanged(_ url: URL, active: Bool) {
        if active { activeDrags.insert(url) } else { activeDrags.remove(url) }
    }

    func cleanCache() async -> String {
        var protected = activeDrags
        for card in items + [lastDismissed].compactMap({ $0 }) {
            protected.insert(URL(fileURLWithPath: card.source))
            if let path = card.resultPath { protected.insert(URL(fileURLWithPath: path)) }
        }
        if let previewURL { protected.insert(previewURL) }
        guard let references = clipboard.referencedFiles() else {
            return "Cleanup paused. Couldn’t verify clipboard files."
        }
        protected.formUnion(references)
        do {
            let count = try await cache.clean(protecting: protected)
            return count == 1 ? "Removed 1 temporary export." : "Removed \(count) temporary exports."
        } catch {
            return "Couldn’t open temporary storage."
        }
    }

    private func committedURL(_ item: CardItem) -> URL? {
        guard let current = items.first(where: { $0.id == item.id }),
              let path = current.resultPath else { return nil }
        return URL(fileURLWithPath: path)
    }

    func reveal(_ item: CardItem, select: ([URL]) -> Void = NSWorkspace.shared.activateFileViewerSelecting) {
        if let url = committedURL(item) { select([url]) }
    }

    private func copyFiles(_ cards: [CardItem]) -> Bool {
        let urls = cards.compactMap { $0.resultPath.map { URL(fileURLWithPath: $0) } }
        guard !urls.isEmpty else { return false }
        return clipboard.write(urls)
    }

    func copyAll() {
        let copied = copyFiles(items)
        notice = copied ? "Results copied to the clipboard." : "No results to copy."
        if copied { onFinished?(true) }
    }

    func copyResult(_ item: CardItem, write: ((URL) -> Bool)? = nil) {
        guard let url = committedURL(item) else { return }
        let copied = write?(url) ?? clipboard.write([url])
        notice = copied ? "Result copied to the clipboard." : "Can’t copy this file."
        if copied { onFinished?(true) }
    }

    func shutdown() async {
        stopped = true
        watch?.cancel()
        setVisible(false)
        await bridge.shutdown()
    }
}
