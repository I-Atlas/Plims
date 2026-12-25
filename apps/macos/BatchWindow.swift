import AppKit
import QuickLook
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class BatchWindowController: NSObject, NSWindowDelegate {
    private let desktop: DesktopModel
    private var window: NSWindow?

    init(desktop: DesktopModel) {
        self.desktop = desktop
        super.init()
        desktop.batch.onStart = { [weak desktop] in desktop?.watchIfNeeded() }
    }

    func show(_ urls: [URL] = [], options: ImageOptions? = nil, video: VideoOptions? = nil) {
        let model = desktop.batch
        if model.rows.isEmpty && !model.busy && (window == nil || options != nil) {
            model.configuration = BatchConfiguration(defaults: options ?? desktop.settings,
                                                     videoDefaults: video ?? desktop.videoSettings,
                                                     preserveFolders: desktop.preferences.preserveFolders)
        }
        if window == nil {
            let frame = NSRect(x: 0, y: 0, width: 1110, height: 640)
            let panel = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
            panel.title = "Plims Batch"
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: BatchView(model: model, preferences: desktop.preferences,
                                                                  choose: { [weak self] in self?.choose() }))
            panel.setContentSize(frame.size)
            panel.contentMinSize = NSSize(width: 940, height: 480)
            panel.center()
            panel.setFrameAutosaveName("PlimsBatch")
            window = panel
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if !urls.isEmpty { model.add(urls) }
    }

    private func choose() {
        guard let window else { return }
        let dialog = NSOpenPanel()
        dialog.title = "Add files and folders"
        dialog.prompt = "Add to Batch"
        dialog.canChooseFiles = true
        dialog.canChooseDirectories = true
        dialog.allowsMultipleSelection = true
        dialog.resolvesAliases = false
        dialog.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.desktop.batch.add(dialog.urls) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        desktop.batch.previewURL = nil
        window = nil
    }
}

private enum BatchFilter: String, CaseIterable {
    case all = "All files", ready = "Not run", pending = "Pending", published = "Saved"
    case skipped = "Skipped", failed = "Failed", cancelled = "Cancelled"
    case images = "Images", videos = "Videos"

    func matches(_ row: BatchRow) -> Bool {
        switch self {
        case .all: true
        case .ready: row.status == "ready"
        case .pending: row.status == "pending"
        case .published: row.status == "published"
        case .skipped: row.status == "skipped" || row.issue != nil
        case .failed: row.status == "failed"
        case .cancelled: row.status == "cancelled"
        case .images: !row.isVideo && row.issue == nil
        case .videos: row.isVideo && row.issue == nil
        }
    }
}

private struct BatchView: View {
    @ObservedObject var model: BatchModel
    @ObservedObject var preferences: Preferences
    let choose: () -> Void
    @ViewState private var query = ""
    @ViewState private var filter = BatchFilter.all
    @ViewState private var sort: [KeyPathComparator<BatchRow>] = []
    @ViewState private var targeted = false

    private var visible: [BatchRow] {
        let rows = filter == .all && query.isEmpty ? model.rows : model.rows.filter {
            filter.matches($0) && (query.isEmpty || $0.source.localizedStandardContains(query))
        }
        return sort.isEmpty ? rows : rows.sorted(using: sort)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    if model.rows.isEmpty {
                        empty
                    } else {
                        table
                    }
                    if let notice = model.notice {
                        Divider()
                        HStack {
                            Text(notice).lineLimit(2)
                            Spacer()
                            Button { model.notice = nil } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).accessibilityLabel("Dismiss message")
                        }
                        .font(.callout).padding(10)
                    }
                }
                .overlay {
                    if targeted {
                        RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(4).allowsHitTesting(false)
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                    model.add(urls)
                    return true
                } isTargeted: { targeted = $0 }
                Divider()
                BatchOptionsView(preferences: preferences, configuration: $model.configuration,
                                 selection: $model.selectedOptions, videoSelection: $model.selectedVideoOptions,
                                 selected: model.selectedCounts)
                    .frame(width: 386)
                    .disabled(model.busy)
                    .background(.bar)
            }
            Divider()
            footer
        }
        .frame(minWidth: 940, minHeight: 480)
        .quickLookPreview($model.previewURL)
        .onChange(of: model.rows.isEmpty) { _, empty in
            if empty { filter = .all; query = "" }
        }
        .onChange(of: query) { model.selection = [] }
        .onChange(of: filter) { model.selection = [] }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button(action: choose) { Label("Add…", systemImage: "plus") }
                .keyboardShortcut("o")
                .help("Add files and folders  ⌘O")
            Button { model.remove(model.selection) } label: { Image(systemName: "minus") }
                .disabled(model.busy || model.selection.isEmpty)
                .help("Remove selected rows").accessibilityLabel("Remove selected rows")
            Button("Clear") { model.remove(Set(model.rows.map(\.id))) }
                .disabled(model.busy || model.rows.isEmpty)
                .help("Clear the list and keep all files")
            Spacer()
            Picker("Filter files", selection: $filter) {
                ForEach(BatchFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().frame(width: 115)
            TextField("Filter by name or path", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 138, idealWidth: 175, maxWidth: 215)
        }
        .padding(12)
    }

    private var empty: some View {
        ScrollView {
            VStack(spacing: 18) {
                Button(action: choose) {
                    VStack(spacing: 9) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 38, weight: .light)).foregroundStyle(.tint)
                        Text("Drop files or folders here").font(.title2.weight(.semibold))
                        Text("Review the list and export settings before you start.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 200)
                    .background(Color.accentColor.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color.accentColor.opacity(0.48), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !preferences.batchPresets.isEmpty {
                    Text("Drop on a preset or click to apply it").font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180))]) {
                        ForEach(preferences.batchPresets) { preset in
                            BatchPresetTarget(preset: preset) { urls in
                                guard !model.busy else { return }
                                model.configuration = preset.applying(to: model.configuration)
                                if !urls.isEmpty { model.add(urls) }
                            }
                        }
                    }
                }
            }.padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    private var table: some View {
        let rows = visible
        return Table(rows, selection: $model.selection, sortOrder: $sort) {
            TableColumn("Original", value: \.name) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.name).fontWeight(.medium)
                    Text(verbatim: (row.source as NSString).deletingLastPathComponent)
                        .font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle).help(row.source).padding(.vertical, 4)
            }.width(min: 120, ideal: 190)
            TableColumn("Export") { row in
                BatchExportCell(row: row, options: row.options(in: model.configuration),
                                revision: model.previewRevision, previews: model.previews)
            }.width(min: 160, ideal: 240)
            TableColumn("Status", value: \.status) { row in
                BatchStatusCell(row: row)
            }.width(min: 130, ideal: 188)
        }
        .overlay {
            if rows.isEmpty { Text("No matching files").foregroundStyle(.secondary) }
        }
        .onDeleteCommand { model.remove(model.selection) }
        .contextMenu(forSelectionType: Int.self) { ids in
            if let row = model.rows.first(where: { ids.contains($0.id) }) {
                if row.issue == nil {
                    Button("Preview Original") { preview(row.source) }
                }
                if let path = row.lastExport {
                    Button("Preview Saved File") { preview(path) }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: false)])
                    }
                }
                Divider()
                Button("Run Selected") { model.selection = ids; model.start(.selected) }.disabled(model.busy)
                Button("Remove from Batch") { model.remove(ids) }.disabled(model.busy)
            }
        } primaryAction: { ids in
            if let row = model.rows.first(where: { ids.contains($0.id) }), row.issue == nil {
                preview(row.lastExport ?? row.source)
            }
        }
    }

    private func preview(_ path: String) {
        model.previewURL = URL(fileURLWithPath: path, isDirectory: false)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if model.phase == .discovering || model.phase == .stopping {
                        ProgressView().controlSize(.small)
                        Text(model.phase == .discovering ? "Scanning folders…" : "Stopping…")
                    }
                    Text(model.rows.count == 1 ? "1 file" : "\(model.rows.count) files").fontWeight(.semibold)
                    if !model.running && model.totals.count != 0 && model.totals.count != model.rows.count {
                        Text(model.totals.count == 1 ? "·  Last run included 1 file" : "·  Last run included \(model.totals.count) files")
                    }
                    if !model.selection.isEmpty { Text("·  \(model.selection.count) selected") }
                    if model.phase == .paused { Text("Paused").foregroundStyle(.orange) }
                    if let seconds = model.remainingSeconds {
                        Text("About \(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds]))) left")
                    }
                }
                if model.totals.count > 0 {
                    progress
                } else {
                    Text("Originals stay in place. Each export gets a separate file.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.busy {
                if model.phase == .working || model.phase == .paused {
                    Button(model.phase == .paused ? "Resume" : "Pause") { model.togglePause() }
                }
                Button(model.phase == .discovering ? "Stop Scan" : "Cancel") { model.cancel() }
                    .disabled(model.phase == .stopping)
            } else {
                if model.canStart(.failures) { Button("Retry Failed") { model.start(.failures) } }
                if !model.selection.isEmpty {
                    Button("Run Selected") { model.start(.selected) }.disabled(!model.canStart(.selected))
                }
                if model.canStart(.unprocessed) || model.rows.isEmpty {
                    Button("Start Batch") { model.start() }
                        .buttonStyle(.borderedProminent).disabled(!model.canStart(.unprocessed))
                }
            }
        }
        .frame(minHeight: 50)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var progress: some View {
        let t = model.totals
        let delta = ByteCountFormatter.string(fromByteCount: abs(t.savings), countStyle: .file)
        return VStack(alignment: .leading, spacing: 3) {
            if model.running {
                HStack {
                    ProgressView(value: Double(t.completed), total: Double(t.count)).frame(maxWidth: 230)
                    Text("\(t.completed) of \(t.count)")
                }
            }
            HStack(spacing: 6) {
                Text("\(t.published) saved  ·  \(t.skipped) skipped  ·  \(t.failed) failed  ·  \(t.cancelled) cancelled")
                if t.savings != 0 { Text("·  \(delta) \(t.savings < 0 ? "larger" : "saved")") }
            }
        }
        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
    }
}

private struct BatchPresetTarget: View {
    let preset: BatchPreset
    let apply: ([URL]) -> Void
    @ViewState private var targeted = false

    var body: some View {
        Button { apply([]) } label: {
            Label(preset.name, systemImage: preset.scope.symbol)
                .lineLimit(1).frame(maxWidth: .infinity).padding(12)
                .background(Color.accentColor.opacity(targeted ? 0.22 : 0.07), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(preset.description)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            apply(urls)
            return true
        } isTargeted: { targeted = $0 }
    }
}

private struct BatchExportCell: View {
    let row: BatchRow
    let options: ImageOptions
    let revision: Int
    let previews: BatchPreviews
    @ViewState private var preview: BatchPreview?

    private var summary: String {
        if row.issue != nil { return "Excluded" }
        if let video = options.video { return video.shortSummary }
        var title = options.title
        if options.action != .webReady, let fit = options.fit { title += " · ≤ " + fit.label }
        if options.adaptive { title += " · Adaptive" }
        else if options.hasTarget {
            title += options.quality.map { " · Q\($0)" } ?? " · Lossless"
        } else if options.strongOptimize { title += " · Strong" }
        if options.action == .resize {
            switch options.resize {
            case .percent: title += " · \(options.percent)%"
            case .crop, .fit: title += " · \(options.pixels)×\(options.height)"
            default: title += " · \(options.resize.rawValue) \(options.pixels)"
            }
        }
        return title
    }

    private var path: String {
        if let result = row.result?.resultPath, row.submittedOptions == options { return result }
        if let label = row.issueLabel { return label }
        if let issue = options.validation { return issue }
        if let path = preview?.path { return path }
        if let error = preview?.error { return CardItem.reason(for: error, isVideo: row.isVideo) }
        return "Checking destination…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if row.override != nil { Image(systemName: "slider.horizontal.3").accessibilityLabel("Custom settings") }
                Text(verbatim: summary).help(options.video.map { $0.title + " · " + $0.summary } ?? summary)
            }
            Text(verbatim: path).font(.caption)
                .foregroundStyle(preview?.error == nil ? Color.secondary : Color.orange).help(path)
        }
        .lineLimit(1).truncationMode(.middle)
        .task(id: "\(row.id)-\(revision)") {
            preview = nil
            guard row.issue == nil, row.result?.resultPath == nil || row.submittedOptions != options else { return }
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { return }
            let value = await previews.preview(row, options: options, revision: revision)
            if !Task.isCancelled { preview = value }
        }
    }
}

private struct BatchStatusCell: View {
    let row: BatchRow

    var body: some View {
        HStack {
            if let label = row.issueLabel {
                Label(label, systemImage: "minus.circle").foregroundStyle(.secondary)
            } else if let result = row.result {
                VStack(alignment: .leading, spacing: 2) {
                    let encoder = result.video?.encoder
                    let detail = [result.detail, result.dimensions, result.sizes, result.video?.details, result.compressionReason].compactMap { $0 }
                        .joined(separator: "\n")
                    Text(result.detail)
                        .foregroundStyle(result.status == "failed" ? Color.orange : Color.primary)
                        .help(detail)
                    if let fraction = result.fraction {
                        ProgressView(value: fraction)
                    } else if let note = encoder ?? result.sizes {
                        Text(note).font(.caption).foregroundStyle(.secondary).help(detail)
                    }
                }
                if let path = row.lastExport {
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: false)])
                    } label: { Image(systemName: "folder") }
                        .buttonStyle(.borderless)
                        .help(path).accessibilityLabel("Show saved file in Finder")
                }
            } else {
                Text("Not run").foregroundStyle(.secondary)
            }
        }.lineLimit(1)
    }
}
