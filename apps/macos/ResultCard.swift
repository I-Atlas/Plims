import AppKit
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
            case "inspecting": return "Inspecting image"
            case "verifying": return "Verifying output"
            case "committing": return "Saving image"
            default: return "Processing image"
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
        default: return "Failed · \(failureReason)"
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

    private var failureReason: String {
        switch error {
        case "invalid_input": return "Choose a local file"
        case "invalid_crop": return "Crop exceeds the original dimensions"
        case "invalid_template": return "Check the filename template"
        case "read_failed": return "Can’t read this file"
        case "unsupported_media": return "Unsupported image format"
        case "background_required": return "Choose a background"
        case "unsupported_color": return "Unsupported color or depth"
        case "corrupt_media": return "Damaged image data"
        case "input_limit": return "File is too large"
        case "pixel_limit": return "Too many pixels"
        case "memory_limit": return "Image exceeds memory limit"
        case "timeout": return "Conversion timed out"
        case "encode_failed": return "Can’t encode this image"
        case "invalid_destination", "write_failed": return "Can’t write to this folder"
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

    func load(_ item: CardItem) -> CGImage? {
        guard !Task.isCancelled, let path = item.resultPath,
              let bytes = item.outputBytes, bytes > 0, bytes <= 64 * 1024 * 1024 else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == Int64(bytes),
              let data = try? file.read(upToCount: Int(bytes) + 1), data.count == bytes,
              !Task.isCancelled,
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(image) as String?,
              [UTType.webP, .png, .jpeg].contains(where: { $0.identifier == type }),
              CGImageSourceGetCount(image) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 24_000_000 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
        ]
        return CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary)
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
                    .help(dimensions)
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
                Image(systemName: "photo")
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
                ForEach(codecs.filter(\.write), id: \.format) { codec in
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
            if let path = item.resultPath {
                Text(verbatim: path)
                menuButton(.quickLook)
                menuButton(.copy)
                menuButton(.reveal)
                menuButton(.saveAs)
                menuButton(.rename)
                menuButton(.share)
                Divider()
            }
            if item.inputFormat != nil {
                Menu("Convert Original") {
                    ForEach(codecs.filter { $0.write && $0.format != item.outputFormat }, id: \.format) { codec in
                        Button(codec.name) { convert(codec) }
                    }
                }
            }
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
