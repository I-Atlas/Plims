import AVKit
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class CompareController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var session: CompareSession?
    private var exporting = false
    var onClose: (() -> Void)?

    var protectedFiles: Set<URL> {
        guard let session else { return [] }
        return [session.original, session.saved]
    }

    func show(original: URL, saved: URL, options: ImageOptions, bytes: UInt64, export: @escaping (ImageOptions) -> Void) {
        session?.stop()
        let current = CompareSession(original: original, saved: saved, options: options, bytes: bytes)
        session = current
        onClose?()
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 900, height: 640)
        let size = CGSize(width: min(900, screen.width - 32), height: min(610, screen.height - 70))
        let panel = window ?? NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        panel.title = "Compare — \(original.lastPathComponent)"
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: CompareView(session: current, export: { [weak self, weak panel] selection in
            // The new submission takes over the source from this window.
            self?.exporting = true
            panel?.close()
            self?.exporting = false
            export(selection)
        }))
        if window == nil {
            panel.setContentSize(size)
            panel.contentMinSize = CGSize(width: min(size.width, 620), height: min(size.height, 370))
            panel.center()
            panel.setFrameAutosaveName("PlimsCompare")
            window = panel
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        current.load()
    }

    func windowWillClose(_ notification: Notification) {
        session?.stop()
        session = nil
        window = nil
        if !exporting { onClose?() }
    }
}

@MainActor
final class CompareSession: ObservableObject {
    enum Content {
        case loading, unavailable
        case images(NSImage, NSImage)
        case video(AVPlayer)
    }

    typealias Renderer = @MainActor (URL, ImageOptions) async throws -> ComparisonPreview

    let original: URL
    let saved: URL
    let options: ImageOptions
    let bytes: UInt64
    @Published private(set) var content = Content.loading
    @Published private(set) var edited: ImageOptions?
    @Published private(set) var preview: ComparisonPreview?
    @Published private(set) var previewFailed = false
    private var loading: Task<Void, Never>?
    private var rendering: Task<Void, Never>?
    private let render: Renderer

    init(original: URL, saved: URL, options: ImageOptions, bytes: UInt64,
         render: @escaping Renderer = renderComparison) {
        self.original = original
        self.saved = saved
        self.options = options
        self.bytes = bytes
        self.render = render
    }

    func load() {
        loading = Task {
            if options.video != nil {
                do {
                    let (composition, video) = try await CompareVideo.playback(original: original, saved: saved, bytes: bytes)
                    try Task.checkCancellation()
                    let item = AVPlayerItem(asset: composition)
                    item.videoComposition = video
                    content = .video(AVPlayer(playerItem: item))
                } catch {
                    if !Task.isCancelled { content = .unavailable }
                }
            } else {
                let pair = await CardThumbnailLoader.shared.pair(original: original, saved: saved,
                                                                 bytes: bytes, geometry: options.geometry)
                guard !Task.isCancelled else { return }
                if let (left, right) = pair {
                    content = .images(NSImage(cgImage: left, size: .zero), NSImage(cgImage: right, size: .zero))
                } else {
                    content = .unavailable
                }
            }
        }
    }

    var quality: Double { edited?.customQuality ?? Double(options.quality ?? 82) }

    func changeQuality(_ quality: Double) {
        guard quality.isFinite, options.hasTarget, options.target?.quality == true, options.video == nil else { return }
        var copy = options
        copy.compression = .custom
        copy.customQuality = min(100, max(1, quality.rounded()))
        guard edited != copy else { return }
        reset()
        edited = copy
        rendering = Task {
            do {
                try await Task.sleep(for: .milliseconds(180))
                let result = try await render(original, copy)
                // Cancellation can arrive while a codec is inside a blocking call.
                try Task.checkCancellation()
                preview = result
            } catch {
                if !Task.isCancelled { previewFailed = true }
            }
        }
    }

    func reset() {
        rendering?.cancel()
        rendering = nil
        edited = nil
        preview = nil
        previewFailed = false
    }

    func stop() {
        loading?.cancel()
        loading = nil
        reset()
        if case let .video(player) = content {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }
}

private struct CompareView: View {
    @ObservedObject var session: CompareSession
    let export: (ImageOptions) -> Void
    @ViewState private var zoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            switch session.content {
            case .loading:
                ProgressView("Opening comparison…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable:
                ContentUnavailableView("Comparison unavailable", systemImage: "photo.on.rectangle.angled",
                                       description: Text("Check that the original and the saved file are still available."))
            case .images(let original, let saved):
                header
                CompareWipe(original: original, candidate: session.preview?.image ?? saved, zoom: zoom)
                    .background(Color(white: 0.10))
                imageControls
            case .video(let player):
                header
                ComparePlayer(player: player)
                Label("Synchronized playback · Muted", systemImage: "speaker.slash")
                    .foregroundStyle(.secondary).font(.callout).padding(12)
            }
        }
    }

    private var header: some View {
        HStack {
            HStack {
                Text("Original").fontWeight(.semibold)
                if case .crop = session.options.geometry {
                    Text("Center crop").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if session.options.video == nil {
                Picker("Matched zoom", selection: $zoom) {
                    ForEach([CGFloat(1), 2, 4, 8], id: \.self) { value in
                        Text(value == 1 ? "Fit" : "\(Int(value))×").tag(value)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 168)
            }
            Group {
                if let preview = session.preview {
                    Text("Preview · Estimated \(preview.estimatedBytes.formatted()) B")
                } else {
                    Text("Saved · Verified \(session.bytes.formatted()) B")
                        .help(session.saved.lastPathComponent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .monospacedDigit().frame(height: 44).padding(.horizontal, 16)
    }

    private var imageControls: some View {
        let options = session.options
        return VStack(spacing: 8) {
            if options.target?.quality == true {
                HStack(spacing: 12) {
                    if options.quality == nil && session.edited == nil {
                        Text("Lossless \(options.target?.name ?? "")")
                        Spacer()
                        Button("Try Lossy WebP") { session.changeQuality(82) }
                    } else {
                        Text("Quality")
                        Slider(value: Binding(get: { session.quality }, set: session.changeQuality), in: 1...100, step: 1)
                            .accessibilityLabel("Preview quality")
                        Text("\(Int(session.quality))").monospacedDigit().frame(width: 28)
                        Button("Reset", action: session.reset).disabled(session.edited == nil)
                        Button("Export Copy") {
                            if let edited = session.edited, session.preview != nil { export(edited) }
                        }
                        .buttonStyle(.borderedProminent).disabled(session.preview == nil)
                        .keyboardShortcut("s", modifiers: .command)
                        .help("Export a new file from the original with this quality")
                    }
                }
                .frame(height: 26)
            }
            HStack(spacing: 6) {
                if session.previewFailed {
                    Label("Couldn’t render this preview. Try another quality or reset.", systemImage: "exclamationmark.triangle")
                } else if session.edited != nil && session.preview == nil {
                    ProgressView().controlSize(.small)
                    Text("Rendering preview…")
                } else if session.preview != nil {
                    Text("Unsaved preview · Saved file \(session.bytes.formatted()) B")
                } else {
                    Text(zoom > 1 ? "Drag the image to pan both sides." : "Drag the divider to compare.")
                }
                Spacer()
                if let fit = options.fit {
                    if session.edited != nil {
                        Text("Fit to Size may lower quality to stay within \(fit.label).")
                    } else {
                        Text("Fit to Size · \(fit.label) maximum")
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary).frame(minHeight: 16)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}


/// Host AVKit directly so the player view and its macOS framework are linked
/// even in a standalone swiftc build without an Xcode app target.
struct ComparePlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}
