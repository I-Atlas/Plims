import AppKit
import QuickLook
import SwiftUI

struct ResultsView: View {
    @ObservedObject var model: DesktopModel
    @ObservedObject var preferences: Preferences
    let compact: Bool

    var body: some View {
        VStack(spacing: 8) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.items) { item in
                            ResultCard(
                                item: item, selected: model.selectedID == item.id, compact: compact,
                                buttons: preferences.buttons, codecs: model.settings.codecs,
                                select: { model.selectedID = item.id },
                                perform: { model.perform($0, on: item) },
                                convert: { model.convert(item, to: $0) },
                                dragChanged: { url, active, success in
                                    model.dragChanged(url, active: active)
                                    if success && preferences.dismissAfterDrag { model.dismiss(item) }
                                }
                            )
                        }
                    }
                }
                .onChange(of: model.items.first?.jobID) {
                    if let first = model.items.first { proxy.scrollTo(first.id, anchor: .top) }
                }
                .onChange(of: model.selectedID) {
                    if let id = model.selectedID { proxy.scrollTo(id) }
                }
            }
        }
        .quickLookPreview($model.previewURL)
        .sheet(item: $model.editingItem) { item in
            ResultEditor(item: item, settings: model.fittingResult
                         ? model.options(for: item).fittingOptions() : model.options(for: item), fitting: model.fittingResult,
                         pasted: model.isPasted(URL(fileURLWithPath: item.source))) { options in
                model.rerun(item, options: options)
            }
        }
        .onDisappear {
            model.previewURL = nil
            model.editingItem = nil
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Results (\(model.items.count))")
                .font(.system(size: 12, weight: .semibold))
            Spacer()
            if model.canRestore {
                Button(action: model.restoreLast) {
                    Image(systemName: "arrow.uturn.backward")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Restore last result")
                .help("Restore last result  ⌘Z")
            }
            if model.items.contains(where: { $0.resultPath != nil }) {
                Button("Copy All", action: model.copyAll)
                    .help("Copy all saved files to the clipboard")
            }
            if model.items.contains(where: { !$0.pending }) {
                Button(model.items.contains(where: \.pending) ? "Clear Finished" : "Clear All",
                       action: model.clearFinished)
                    .help("Dismiss finished results and keep their files")
            }
        }
        .frame(height: 24)
        .buttonStyle(.link)
        .font(.system(size: 12))
    }
}

/// A copy of the original request keeps edits to a single result local.
private struct ResultEditor: View {
    let item: CardItem
    typealias ViewState<Value> = SwiftUI.State<Value>
    @ViewState var settings: ImageOptions
    let fitting: Bool
    let pasted: Bool
    let run: (ImageOptions) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(fitting ? "Fit to Size" : "Edit export").font(.headline)
            Text(verbatim: item.name).lineLimit(1).truncationMode(.middle).help(item.source)
            if let video = settings.video {
                VideoControls(settings: Binding(
                    get: { settings.video ?? video }, set: { settings = settings.forVideo($0) }
                ))
            } else {
                ExportControls(settings: $settings, chooseFolder: chooseFolder, defaultTemporary: pasted)
            }
            HStack {
                Text(settings.validation ?? "Export a new file from the original.")
                    .font(.caption)
                    .foregroundStyle(settings.validation == nil ? Color.secondary : .orange)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export") {
                    dismiss()
                    var edited = settings
                    if edited.action != .optimize { edited.strongOptimize = false }
                    run(edited)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(settings.validation != nil)
            }
        }
        .frame(width: 388)
        .padding(20)
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.directoryURL = settings.directory
        picker.prompt = "Select Folder"
        if picker.runModal() == .OK, let url = picker.url {
            settings.temporary = false
            settings.directory = url
        }
    }
}

/// SwiftUI's onDrag has no completion callback. Retain the accepted URL until
/// AppKit reports the operation so a cancelled drag never dismisses a card.
struct ResultDragSource: NSViewRepresentable {
    let url: URL
    let thumbnail: CGImage?
    let select: () -> Void
    let preview: () -> Void
    let changed: (URL, Bool, Bool) -> Void

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.source = self }

    final class DragView: NSView, NSDraggingSource {
        var source: ResultDragSource?
        private var start: NSPoint?
        private var sessionSource: ResultDragSource?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            source?.select()
            start = event.locationInWindow
            if event.clickCount == 2 { source?.preview() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let source, sessionSource == nil,
                  hypot(start.x - event.locationInWindow.x, start.y - event.locationInWindow.y) >= 3 else { return }
            self.start = nil
            sessionSource = source
            source.changed(source.url, true, false)
            let item = NSDraggingItem(pasteboardWriter: source.url as NSURL)
            let image = source.thumbnail.map { NSImage(cgImage: $0, size: .zero) }
                ?? NSWorkspace.shared.icon(for: .image)
            item.setDraggingFrame(bounds, contents: image)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
            guard let active = sessionSource else { return }
            sessionSource = nil
            active.changed(active.url, false, operation.contains(.copy))
        }
    }
}
