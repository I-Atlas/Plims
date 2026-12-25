import AppKit
import AVFoundation
import Darwin
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct CardItem: Identifiable, Equatable, Sendable {
    let jobID: UInt64
    let index: UInt32
    let source: String
    let phase: String
    let status: String
    let progress: Double?
    let inputBytes: UInt64?
    let outputBytes: UInt64?
    var destination: String?
    let error: String?
    var inputWidth: UInt32?
    var inputHeight: UInt32?
    var outputWidth: UInt32?
    var outputHeight: UInt32?
    var inputFormat: Format?
    var outputFormat: Format?
    var inputTransparent: Bool?
    var compressionReason: String?
    var imageQuality: UInt8?
    var video: DesktopVideoResult?
    var isVideo: Bool { video != nil || VideoOptions.matches(source) }

    var id: String { "\(jobID)-\(index)" }
    var pending: Bool { status == "pending" }
    var name: String { (source as NSString).lastPathComponent }

    var resultPath: String? {
        guard status == "published", let destination, destination.hasPrefix("/"),
              destination != "/", !destination.contains("\0") else { return nil }
        return destination
    }

    var fraction: Double? {
        guard pending, let progress, (0...1).contains(progress) else { return nil }
        return progress
    }

    var detail: String {
        if pending {
            switch phase {
            case "queued": return "Queued"
            case "inspecting": return isVideo ? "Inspecting video" : "Inspecting image"
            case "verifying": return "Verifying output"
            case "committing": return isVideo ? "Saving video" : "Saving image"
            default: return isVideo ? "Encoding video" : "Processing image"
            }
        }
        switch status {
        case "cancelled": return "Cancelled"
        case "skipped": return "Skipped · No space saved"
        case "published":
            guard resultPath != nil else { return "Failed · Missing output path" }
            guard let inputBytes, let outputBytes else { return "Ready" }
            if inputBytes == outputBytes { return "Ready · Same size" }
            if inputBytes > outputBytes {
                return "Ready · \((inputBytes - outputBytes).formatted()) B saved"
            }
            return "Ready · \((outputBytes - inputBytes).formatted()) B larger"
        default: return "Failed · \(Self.reason(for: error, isVideo: isVideo))"
        }
    }

    var sizes: String? {
        guard let inputBytes else { return nil }
        guard resultPath != nil, let outputBytes else { return "\(inputBytes.formatted()) B" }
        return "\(inputBytes.formatted()) B → \(outputBytes.formatted()) B"
    }

    var change: String? {
        guard resultPath != nil, let inputBytes, let outputBytes else { return nil }
        let sign = outputBytes == inputBytes ? "" : (outputBytes > inputBytes ? "+" : "−")
        let delta = max(inputBytes, outputBytes) - min(inputBytes, outputBytes)
        let bytes = "\(sign)\(delta.formatted()) B"
        guard inputBytes > 0 else { return bytes }
        let percent = Double(delta) / Double(inputBytes) * 100
        let value = percent.formatted(.number.precision(.fractionLength(0...1)))
        return "\(bytes) (\(sign)\(value)%)"
    }

    var dimensions: String? {
        func describe(_ format: Format?, _ width: UInt32?, _ height: UInt32?) -> String? {
            guard let format, let width, let height else { return nil }
            let label = format == .webp ? "WebP" : String(describing: format).uppercased()
            return "\(label) \(width)×\(height)"
        }
        let before = describe(inputFormat, inputWidth, inputHeight)
        guard resultPath != nil, let after = describe(outputFormat, outputWidth, outputHeight) else {
            return before
        }
        return before.map { "\($0) → \(after)" } ?? after
    }

    static func reason(for error: String?, isVideo: Bool = false) -> String {
        switch error {
        case "invalid_input": return "Choose a local file"
        case "target_unreachable": return "Try a higher size limit"
        case "invalid_crop": return "Crop exceeds the original dimensions"
        case "invalid_template": return "Check the filename template"
        case "read_failed": return "Can’t read this file"
        case "unsupported_media": return isVideo ? "Unsupported video" : "Unsupported image format"
        case "background_required": return "Choose a background"
        case "unsupported_color": return "Unsupported color or depth"
        case "corrupt_media": return isVideo ? "Damaged video data" : "Damaged image data"
        case "input_limit": return "File is too large"
        case "pixel_limit": return "Too many pixels"
        case "memory_limit": return "Image exceeds memory limit"
        case "timeout": return "Conversion timed out"
        case "encode_failed": return "Encoding failed"
        case "video_unavailable": return "Video helper is missing"
        case "video_limit": return "Video exceeds supported limits"
        case "invalid_video_options": return "Check video settings"
        case "unsupported_streams": return "Unsupported tracks or rotation"
        case "hdr_unsupported": return "HDR conversion is unavailable"
        case "incompatible_audio": return "Choose AAC conversion or remove audio"
        case "hardware_unavailable": return "Hardware unavailable. Try Auto."
        case "software_unavailable": return "Software unavailable. Try Auto."
        case "encoder_unavailable": return "No compatible video encoder"
        case "invalid_destination", "write_failed": return "Can’t write to this folder"
        case "storage_full": return "Free up space or choose another folder"
        case "temporary_limit": return "Temporary file is too large"
        case "verification_failed": return "Output could not be verified"
        case "output_conflict": return "No available filename"
        default: return "Couldn’t convert this image"
        }
    }
}

// Decode one thumbnail at a time away from the main actor. Only a published
// file can reach ImageIO, never an untrusted source rejected by the engine.
actor CardThumbnailLoader {
    static let shared = CardThumbnailLoader()

    private var readingPoster = false

    func load(_ item: CardItem) async -> CGImage? {
        if item.video != nil { return await poster(item) }
        return image(item)
    }

    private func poster(_ item: CardItem) async -> CGImage? {
        guard let path = item.resultPath, let bytes = item.outputBytes, bytes > 0 else { return nil }
        // Actor isolation alone would allow an unbounded number of requests
        // during image(at:). Serialize visible posters and cancel obsolete work.
        while readingPoster {
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return nil }
        }
        guard !Task.isCancelled else { return nil }
        readingPoster = true
        defer { readingPoster = false }
        let url = URL(fileURLWithPath: path)
        guard let props = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              props.isRegularFile == true, props.isSymbolicLink == false, props.fileSize == Int(exactly: bytes)
        else { return nil }
        let movie = AVURLAsset(url: url, options: [
            AVURLAssetOverrideMIMETypeKey: item.outputFormat == .mov ? "video/quicktime" : "video/mp4",
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false
        ])
        let generator = AVAssetImageGenerator(asset: movie)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 100, height: 100)
        return try? await generator.image(at: .zero).image
    }

    private func image(_ item: CardItem) -> CGImage? {
        guard let path = item.resultPath, let bytes = item.outputBytes else { return nil }
        return Self.still(path, bytes: bytes, limit: 96)
    }
}

struct ResultCard: View {
    let item: CardItem
    let selected: Bool
    let compact: Bool
    let buttons: Set<ResultButton>
    let codecs: [DesktopCodec]
    let select: () -> Void
    let perform: (ResultAction) -> Void
    let convert: (DesktopCodec) -> Void
    let dragChanged: (URL, Bool, Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    private typealias ViewState<Value> = SwiftUI.State<Value>
    @ViewState private var thumbnail: CGImage?
    @ViewState private var hovered: ResultAction?
    @ViewState private var hovering = false

    private var accent: Color {
        scheme == .dark ? .mint : Color(red: 0.02, green: 0.45, blue: 0.43)
    }

    private var quickActions: [ResultAction] {
        let options: [(ResultButton, ResultAction)] = [
            (.quickLook, .quickLook), (.reveal, .reveal), (.copy, .copy), (.saveAs, .saveAs), (.share, .share),
        ]
        return options.compactMap { buttons.contains($0.0) ? $0.1 : nil }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 9 : 12, style: .continuous)
        VStack(spacing: 6) {
            HStack(spacing: 9) {
                preview
                details.frame(maxWidth: .infinity, alignment: .leading)
                if item.pending {
                    Button("Cancel job") { perform(.cancel) }
                        .controlSize(.small)
                        .help(ResultAction.cancel.help)
                } else {
                    HStack(spacing: 1) {
                        if compact && item.resultPath != nil && buttons.contains(.copy) { button(.copy) }
                        menu
                        button(.dismiss)
                    }
                }
            }
            if !compact { toolbar }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, compact ? 7 : 10)
        .frame(height: compact ? 56 : 104)
        .background(.background.opacity(0.65), in: shape)
        .background(selected ? accent.opacity(0.25) : .clear, in: shape)
        .overlay {
            shape.strokeBorder(selected ? accent.opacity(0.9) : .primary.opacity(hovering ? 0.2 : 0.08),
                               lineWidth: selected ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 3) {
            HStack(spacing: 4) {
                if item.resultPath != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(accent).accessibilityLabel("Ready")
                }
                Text(verbatim: item.resultPath.map { ($0 as NSString).lastPathComponent } ?? item.name)
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .truncationMode(.middle)
                    .help(item.resultPath.map { "\(item.name)\n\($0)" } ?? item.source)
            }
            if let dimensions = item.dimensions {
                Text(verbatim: dimensions)
                    .foregroundStyle(.secondary)
                    .minimumScaleFactor(0.8)
                    .help(item.video?.details ?? item.compressionReason ?? dimensions)
            }
            if item.resultPath != nil {
                if let sizes = item.sizes {
                    HStack(spacing: 6) {
                        Text(verbatim: sizes).foregroundStyle(.secondary)
                        if let change = item.change {
                            let larger = (item.outputBytes ?? 0) > (item.inputBytes ?? 0)
                            Text(verbatim: change).foregroundStyle(larger ? .primary : accent)
                        }
                    }
                    .monospacedDigit()
                    .minimumScaleFactor(0.76)
                    .help("\(sizes) · \(item.detail)")
                    .accessibilityElement(children: .combine)
                }
            } else {
                HStack(spacing: 4) {
                    if item.pending {
                        Image(systemName: "clock").foregroundStyle(accent)
                    } else if item.status == "failed" {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Text(verbatim: item.detail).help(item.detail)
                    if let progress = item.fraction {
                        ProgressView(value: progress).frame(maxWidth: 75)
                    }
                }
            }
        }
    }

    private var preview: some View {
        let edge: CGFloat = compact ? 38 : 50
        return ZStack {
            Color.primary.opacity(0.055)
            if let thumbnail {
                Image(decorative: thumbnail, scale: 2)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: item.isVideo ? "film" : "photo")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: edge, height: edge)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay {
            if let path = item.resultPath {
                ResultDragSource(url: URL(fileURLWithPath: path), thumbnail: thumbnail,
                                 select: select, preview: { perform(.quickLook) }, changed: dragChanged)
                    .help("Drag this file or double-click to preview\n\(path)")
            }
        }
        .accessibilityHidden(true)
        .task(id: item.resultPath) {
            thumbnail = nil
            guard item.resultPath != nil else { return }
            let image = await CardThumbnailLoader.shared.load(item)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }

    private var toolbar: some View {
        HStack(spacing: 3) {
            if item.resultPath != nil || item.status == "skipped" {
                if let video = item.video {
                    Text(video.encoder ?? "Video").foregroundStyle(.secondary).font(.caption)
                }
                ForEach(codecs.filter { !item.isVideo && $0.write }, id: \.format) { codec in
                    let current = codec.format == item.outputFormat
                    Button { convert(codec) } label: {
                        Text(codec.name)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .foregroundStyle(current ? accent : .secondary)
                            .background(current ? accent.opacity(0.13) : .primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(current)
                    .help(current ? item.resultPath ?? codec.name : "Export the original as \(codec.name)")
                }
                Spacer(minLength: 0)
                if item.resultPath != nil {
                    button(.compare)
                    ForEach(quickActions, id: \.self) { button($0) }
                } else {
                    if let sizes = item.sizes { Text(verbatim: sizes).foregroundStyle(.secondary) }
                    button(.retry)
                }
                button(.edit)
            } else {
                if let sizes = item.sizes { Text(verbatim: sizes).foregroundStyle(.secondary) }
                Spacer()
                if !item.pending {
                    Button("Edit…") { perform(.edit) }.help(ResultAction.edit.help)
                    Button("Retry") { perform(.retry) }.help(ResultAction.retry.help)
                }
            }
        }
        .frame(height: 24)
        .controlSize(.small)
    }

    private var menu: some View {
        Menu {
            menuItems
        } label: {
            Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More actions for \(item.name)")
    }

    @ViewBuilder private var menuItems: some View {
        if item.pending {
            menuButton(.cancel)
        } else {
            if let reason = item.compressionReason { Text(verbatim: reason) }
            if let quality = item.imageQuality { Text("Final quality · \(quality)") }
            if let path = item.resultPath {
                Text(verbatim: path)
                menuButton(.compare)
                if let details = item.video?.details { Text(verbatim: details) }
                menuButton(.quickLook)
                if item.video != nil { menuButton(.previewOriginal) }
                menuButton(.copy)
                menuButton(.reveal)
                menuButton(.saveAs)
                menuButton(.rename)
                menuButton(.share)
                Divider()
            }
            if !item.isVideo && item.inputFormat != nil {
                Menu("Convert Original") {
                    ForEach(codecs.filter { $0.write && $0.format != item.outputFormat }, id: \.format) { codec in
                        Button(codec.name) { convert(codec) }
                    }
                }
            }
            menuButton(.fit)
            menuButton(.edit)
            menuButton(.retry)
            menuButton(.reset)
            Divider()
            menuButton(.dismiss)
        }
    }

    private func menuButton(_ action: ResultAction) -> some View {
        Button { perform(action) } label: {
            Label(action.rawValue, systemImage: action.symbol)
        }
    }

    private func button(_ action: ResultAction) -> some View {
        Button { perform(action) } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(.primary.opacity(hovered == action ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = action } else if hovered == action { hovered = nil }
        }
        .help(action.help)
        .accessibilityLabel("\(action.rawValue) · \(item.name)")
    }
}
