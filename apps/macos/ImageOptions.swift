import SwiftUI

enum PanelAction: String, CaseIterable {
    case webReady = "Web ready", optimize = "Optimize", convert = "Convert", resize = "Resize"
}

enum CompressionChoice: String, CaseIterable {
    case lossless = "Lossless", balanced = "Balanced", strong = "Strong", custom = "Custom"
}

enum ResizeChoice: String, CaseIterable {
    case longEdge = "Long edge", width = "Width", height = "Height", fit = "Fit inside", percent = "Percent"
    case crop = "Center crop"
}

extension DesktopCodec {
    var name: String { format == .webp ? "WebP" : String(mediaType.dropFirst(6)).uppercased() }
    var choices: [CompressionChoice] {
        (lossless ? [.lossless] : []) + (quality ? [.balanced, .strong, .custom] : [])
    }
}

/// A value snapshot is captured before a chooser opens or a drop returns to Finder.
/// Editing the panel cannot change an accepted submission.
struct ImageOptions: Equatable {
    let codecs: [DesktopCodec]
    var action = PanelAction.webReady
    var format: Format
    var compression = CompressionChoice.balanced
    var customQuality = 80.0
    var background: Background?
    var resize = ResizeChoice.longEdge
    var pixels = "1200"
    var height = "800"
    var percent = "50"
    var directory: URL?
    var temporary = false
    var nameTemplate = ""
    var strongOptimize = false

    var destinationLabel: String {
        temporary ? "Temporary exports" : directory?.lastPathComponent ?? "Beside originals"
    }

    func forDrop(strong: Bool) -> Self {
        guard strong else { return self }
        var copy = self
        if action == .optimize {
            copy.strongOptimize = true
        } else if hasTarget && target?.quality == true {
            copy.compression = .strong
        }
        return copy
    }

    init(codecs: [DesktopCodec] = imageCapabilities()) {
        self.codecs = codecs
        format = codecs.first { $0.write && $0.format == .webp }?.format
            ?? codecs.first(where: \.write)?.format ?? .webp
    }

    var hasTarget: Bool { action == .convert || action == .resize }
    var target: DesktopCodec? { codecs.first { $0.write && $0.format == format } }
    var compressionChoice: CompressionChoice {
        guard let target, !target.choices.contains(compression) else { return compression }
        return target.choices.first ?? .lossless
    }
    var quality: UInt8? {
        switch compressionChoice {
        case .lossless: nil
        case .balanced: 82
        case .strong: 60
        case .custom: UInt8(min(100, max(1, customQuality.rounded())))
        }
    }

    var geometry: Geometry? {
        guard action == .resize else { return .original }
        if resize == .percent {
            guard let value = UInt8(percent), (1...100).contains(value) else { return nil }
            return .percent(percent: value)
        }
        guard let value = UInt32(pixels), value > 0 else { return nil }
        switch resize {
        case .width: return .width(pixels: value)
        case .height: return .height(pixels: value)
        case .longEdge: return .longEdge(pixels: value)
        case .fit, .crop:
            guard let h = UInt32(height), h > 0 else { return nil }
            if resize == .crop { return .crop(width: value, height: h) }
            return .fit(width: value, height: h)
        case .percent: return nil
        }
    }

    var validation: String? {
        if !nameTemplate.isEmpty && outputNamePreview(source: "photo.png", outputDirectory: nil,
            nameTemplate: nameTemplate, format: .png, width: 800, height: 600) == nil {
            return "Check the filename template in Settings."
        }
        if action == .webReady && !codecs.contains(where: { $0.format == .webp && $0.write && $0.lossless }) {
            return "Lossless WebP is unavailable."
        }
        if inputs.isEmpty { return "No image decoder available." }
        if hasTarget && target == nil { return "Choose an available encoder." }
        if geometry == nil {
            return resize == .percent ? "Enter a percentage from 1 to 100." : "Use positive whole pixels."
        }
        return nil
    }

    var request: DesktopExport? {
        guard action != .webReady, let geometry else { return nil }
        let options = ImageExport(
            operation: action == .optimize ? .optimize : (action == .resize ? .resize : .convert),
            target: hasTarget ? format : nil, geometry: geometry, quality: hasTarget ? quality : nil,
            background: hasTarget && target?.alpha == false ? background : nil, metadata: .stripExif
        )
        return DesktopExport(options: options, outputDirectory: directory?.path)
    }

    var title: String {
        switch action {
        case .webReady: "Web ready"
        case .optimize: "Optimize in original format"
        case .convert: "Convert to \(target?.name ?? "image")"
        case .resize: "Resize to \(target?.name ?? "image")"
        }
    }

    var inputs: String {
        codecs.filter { $0.read && (action != .webReady || $0.webReadyInput) }
            .map(\.name).formatted(.list(type: .or, width: .standard).locale(Locale(identifier: "en_US")))
    }

    var summary: String {
        switch action {
        case .webReady: "WebP · Up to 1920 × 1920"
        case .optimize: strongOptimize ? "Strong · Skip larger files" : "Skip larger files · Strip EXIF"
        case .convert: "Original size · Strip EXIF"
        case .resize: resize == .crop ? "Center crop · Strip EXIF" : "No upscaling · Strip EXIF"
        }
    }

    var rows: Int {
        guard action != .webReady else { return 1 }
        var count = 2 // Destination and format or optimization policy
        if hasTarget && target?.alpha == false { count += 1 }
        if hasTarget && compressionChoice == .custom { count += 1 }
        if action == .resize { count += 1 }
        return count
    }
}

struct ExportControls: View {
    @Binding var settings: ImageOptions
    let chooseFolder: () -> Void
    var showDestination = true

    var body: some View {
        VStack(spacing: 8) {
            Picker("Action", selection: $settings.action) {
                ForEach(PanelAction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(height: 24)

            if settings.hasTarget {
                formatRow
                if settings.compressionChoice == .custom {
                    HStack {
                        Text("Quality")
                        Slider(value: $settings.customQuality, in: 1...100, step: 1)
                            .accessibilityLabel("Quality")
                        Text("\(Int(settings.customQuality))").monospacedDigit().frame(width: 28)
                    }.frame(height: 24)
                }
                if settings.target?.alpha == false {
                    Picker("Transparency", selection: $settings.background) {
                        Text("Reject transparent images").tag(Background?.none)
                        Text("White background").tag(Background?.some(.white))
                        Text("Black background").tag(Background?.some(.black))
                    }.frame(height: 24)
                }
                if settings.action == .resize { sizeRow }
            } else if settings.action == .optimize {
                Text(settings.strongOptimize ? "PNG lossless · JPEG and WebP quality 60" : "PNG and WebP lossless · JPEG quality 82")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            }
            if showDestination {
                HStack {
                    Label("Save to", systemImage: "folder").foregroundStyle(.secondary)
                    Spacer()
                    Button(settings.destinationLabel, action: chooseFolder)
                        .buttonStyle(.link)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(settings.directory?.path ?? "Choose a folder for exports")
                    if settings.directory != nil || settings.temporary {
                        Button {
                            settings.directory = nil
                            settings.temporary = false
                        } label: { Image(systemName: "arrow.uturn.backward") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Save beside originals")
                    }
                }.frame(height: 24)
            }
        }
        .font(.system(size: 12))
    }

    private var formatRow: some View {
        HStack(spacing: 10) {
            Picker("Format", selection: $settings.format) {
                ForEach(settings.codecs.filter(\.write), id: \.format) { codec in
                    Text(codec.name).tag(codec.format)
                }
            }.frame(width: 149)
            if let target = settings.target {
                if target.choices.count == 1 {
                    Spacer()
                    Text("Lossless only").foregroundStyle(.secondary)
                } else {
                    Picker("Quality", selection: Binding(
                        get: { settings.compressionChoice }, set: { settings.compression = $0 }
                    )) {
                        ForEach(target.choices, id: \.self) { choice in
                            let suffix = choice == .balanced ? " · 82" : (choice == .strong ? " · 60" : "")
                            Text(choice.rawValue + suffix).tag(choice)
                        }
                    }
                    .help(target.lossless ? "Lossless or adjustable quality" : "JPEG requires lossy compression")
                }
            }
        }.frame(height: 24)
    }

    private var sizeRow: some View {
        HStack {
            Picker("Size", selection: $settings.resize) {
                ForEach(ResizeChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.frame(width: 149)
            if settings.resize == .percent {
                TextField("50", text: $settings.percent).accessibilityLabel("Percent")
                Text("%")
            } else {
                TextField("1200", text: $settings.pixels).accessibilityLabel("Pixel limit")
                if settings.resize == .fit || settings.resize == .crop {
                    Text("×")
                    TextField("800", text: $settings.height).accessibilityLabel("Height limit")
                }
                Text("px")
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .frame(height: 24)
    }
}
