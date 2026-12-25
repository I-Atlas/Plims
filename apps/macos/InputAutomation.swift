import AppKit
import Combine

/// System events are opt-in. The menu and panel use the same intake without
/// installing a monitor or changing the user's saved choices.
@MainActor
final class InputAutomation {
    enum Action { case paste, optimizeOnce, automatic }

    let folders: FolderWatcher
    private let desktop: DesktopModel
    private let clipboard: ClipboardIO
    private let source: () -> String?
    private var preferences: Preferences { desktop.preferences }
    private var subscriptions: Set<AnyCancellable> = []
    private var monitor: Task<Void, Never>?
    private var processing: Task<Void, Never>?
    private var automaticJob = false
    private var observed: Int?
    private var stopped = false
    var onClipboardNotice: ((String?) -> Void)?
    var onFolderNotice: ((String?) -> Void)?
    var isProcessing: Bool { processing != nil }
    var onManualResult: (() -> Void)?

    init(desktop: DesktopModel, clipboard: ClipboardIO = ClipboardIO(),
         folders: FolderWatcher = FolderWatcher(defaults: .standard),
         source: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }) {
        self.desktop = desktop
        self.clipboard = clipboard
        self.folders = folders
        self.source = source
    }

    func start() {
        guard subscriptions.isEmpty, !stopped else { return }
        folders.onReady = { [weak self] url in
            guard let self, !stopped else { return true }
            guard !preferences.watchOptions.paused else { return false }
            let result = await desktop.submitWatched(url)
            switch result {
            case .busy:
                onFolderNotice?("Queue full. Plims will retry waiting files up to three times.")
                return false
            case .rejected(let issue): onFolderNotice?(issue)
            case .accepted: onFolderNotice?(nil)
            }
            return true
        }
        preferences.$watchOptions.removeDuplicates().sink { [weak self] options in
            self?.folders.update(options)
        }.store(in: &subscriptions)
        preferences.$clipboardOptions.combineLatest(preferences.$watchOptions.map(\.paused).removeDuplicates())
            .sink { [weak self] options, paused in
                self?.setMonitoring(options.automatic && !paused)
            }.store(in: &subscriptions)
    }

    private func setMonitoring(_ enabled: Bool) {
        if enabled {
            guard monitor == nil else { return }
            // Existing copies, including those made while paused, are private.
            observed = clipboard.revision
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                    guard let self else { return }
                    poll()
                }
            }
        } else {
            monitor?.cancel()
            monitor = nil
            observed = nil
            if automaticJob { processing?.cancel() }
        }
    }

    /// Keep a revision number only. If a copy arrives during a job, the next
    /// poll sees the latest value and the older job cannot replace it.
    func poll() {
        guard monitor != nil, processing == nil, !stopped, observed != clipboard.revision else { return }
        perform(.automatic)
    }

    func perform(_ action: Action) {
        guard !stopped else { return }
        let automatic = action == .automatic
        guard !automatic || monitor != nil else { return }
        guard processing == nil else {
            if !automatic { report("Plims is already processing a copy.", manual: true) }
            return
        }
        let revision = clipboard.revision
        if monitor != nil { observed = revision }
        let options = preferences.clipboardOptions
        let image = action == .paste ? desktop.settings : options.image
        let app = source()
        if !automatic { onClipboardNotice?(action == .paste ? "Preparing images…" : "Optimizing…") }
        automaticJob = automatic
        processing = Task { [weak self] in
            guard let self else { return }
            defer { processing = nil; automaticJob = false }
            guard !Task.isCancelled else { return }
            if let issue = image.validation {
                report(issue, manual: !automatic)
                return
            }
            let input: ClipboardInput
            do {
                input = try await clipboard.read(revision: revision, limit: options.limit, allowPhotos: options.allowPhotos,
                                                 excluded: options.excludedBundleIDs, source: app)
            } catch {
                guard !Task.isCancelled else { return }
                let problem = error as? ClipboardError
                // Ordinary text copies and privacy exclusions are silent.
                if automatic, problem == .noImage || problem == .excluded || problem == .changed || problem == .photosDisabled {
                    return
                }
                report(problem?.errorDescription ?? "Can’t read this copy.", manual: !automatic)
                return
            }
            if action == .paste {
                let admission = await desktop.submitPaste(input, selection: image)
                if let issue = admission.error {
                    await input.remove()
                    report(issue, manual: true)
                } else {
                    desktop.notice = nil
                    onClipboardNotice?("Pasted into Plims. Find your temporary exports in Results.")
                    onManualResult?()
                }
            } else {
                let message = await optimize(input, revision: revision, options: options, automatic: automatic)
                await input.remove()
                if !Task.isCancelled { report(message, manual: !automatic) }
            }
        }
    }

    private func report(_ message: String, manual: Bool) {
        guard !stopped else { return }
        onClipboardNotice?(message)
        if manual {
            desktop.notice = message
            onManualResult?()
        }
    }

    /// Keep clipboard-only jobs out of Results, recent batch settings and
    /// export caches. Both sides of the conversion live in one private lease.
    private func optimize(_ input: ClipboardInput, revision: Int, options: ClipboardOptions,
                          automatic: Bool) async -> String {
        func permitted() -> Bool {
            !stopped && !Task.isCancelled && (!automatic ||
                (preferences.clipboardOptions.automatic && !preferences.watchOptions.paused &&
                 preferences.clipboardOptions.excludedBundleIDs == options.excludedBundleIDs &&
                 preferences.clipboardOptions.allowPhotos == options.allowPhotos))
        }
        let changed = "Clipboard changed. Plims left the newer copy untouched."
        guard permitted(), clipboard.revision == revision else { return changed }
        var image = options.image
        image.directory = input.directory
        let bridge = desktop.bridge
        let submission = await bridge.submit(input.urls.map(\.path), dropped: false, options: image, automatic: automatic)
        guard let id = submission.jobId else { return DesktopModel.submissionError(submission.error) }
        var results: [DesktopItem]
        var cancelled = false
        repeat {
            if !cancelled && (!permitted() || clipboard.revision != revision) {
                cancelled = true
                await bridge.cancel(id)
            }
            results = await bridge.snapshot(id)
            if !results.contains(where: { $0.status == "pending" }) { break }
            // Drain even after cancellation. The worker must release its
            // source and any staged output before the lease can be removed.
            if Task.isCancelled {
                await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
            } else {
                try? await Task.sleep(for: .milliseconds(50))
            }
        } while true
        await bridge.forget(id)
        guard !cancelled, permitted(), clipboard.revision == revision else { return changed }
        let cards = results.map { CardItem(jobID: id, item: $0) }
        if let failure = cards.first(where: { $0.resultPath == nil }) { return failure.detail }
        let urls = cards.compactMap { $0.resultPath.map { URL(fileURLWithPath: $0) } }
        guard urls.count == input.urls.count,
              await clipboard.writeImages(urls, revision: revision, permitted: permitted) else {
            return clipboard.revision == revision ? "Can’t copy the optimized images." : changed
        }
        if monitor != nil { observed = clipboard.revision }
        return urls.count == 1 ? "Optimized image copied." : "Optimized \(urls.count) images copied."
    }

    func stop() async {
        stopped = true
        subscriptions.removeAll()
        folders.stop()
        setMonitoring(false)
        processing?.cancel()
        await processing?.value
    }
}
