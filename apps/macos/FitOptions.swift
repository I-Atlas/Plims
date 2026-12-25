import SwiftUI

enum FileSizeUnit: String, CaseIterable, Codable {
    case kb = "KB", mb = "MB", kib = "KiB", mib = "MiB"

    var multiplier: UInt64 {
        switch self {
        case .kb: 1_000
        case .mb: 1_000_000
        case .kib: 1_024
        case .mib: 1_048_576
        }
    }
}

enum FitPreset: String, CaseIterable, Codable {
    case kb200 = "200 KB", kb500 = "500 KB", mb1 = "1 MB", mb5 = "5 MB"
    case mb10 = "10 MB", mb25 = "25 MB", mb50 = "50 MB", custom = "Custom"

    var bytes: UInt64? {
        switch self {
        case .kb200: 200_000
        case .kb500: 500_000
        case .mb1: 1_000_000
        case .mb5: 5_000_000
        case .mb10: 10_000_000
        case .mb25: 25_000_000
        case .mb50: 50_000_000
        case .custom: nil
        }
    }
}

struct FitOptions: Equatable, Codable, Sendable {
    var preset: FitPreset = .kb200
    var amount = "200"
    var unit: FileSizeUnit = .kb
    var allowResize = false

    var label: String { preset == .custom ? "\(amount) \(unit.rawValue)" : preset.rawValue }

    // Decimal arithmetic, rounded down to whole bytes. Accept either decimal
    // separator without treating grouping characters or exponents as input.
    var bytes: UInt64? {
        if let bytes = preset.bytes { return bytes }
        let parts = amount.replacingOccurrences(of: ",", with: ".").split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let whole = UInt64(parts[0]) else { return nil }
        let (base, overflow) = whole.multipliedReportingOverflow(by: unit.multiplier)
        guard !overflow else { return nil }
        var fraction: UInt64 = 0
        if parts.count == 2 {
            guard parts[1].count <= 6, let value = UInt64(parts[1]) else { return nil }
            let scale = parts[1].reduce(UInt64(1)) { total, _ in total * 10 }
            fraction = value * unit.multiplier / scale
        }
        let (bytes, tooLarge) = base.addingReportingOverflow(fraction)
        return tooLarge || bytes == 0 ? nil : bytes
    }

    // Keep an invalid active constraint distinct from Off at the engine boundary.
    var request: SizeLimit { SizeLimit(bytes: bytes ?? 0, allowResize: allowResize) }
    var validation: String? { bytes == nil ? "Enter a positive size with up to 6 decimals." : nil }
}

struct FitControls: View {
    @Binding var fit: FitOptions?
    var initial = FitPreset.kb200

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("Fit to Size", selection: Binding(
                    get: { fit?.preset },
                    set: { choice in
                        guard let choice else { fit = nil; return }
                        var next = fit ?? FitOptions(preset: initial)
                        if choice == .custom, let bytes = next.preset.bytes {
                            next.unit = bytes >= 1_000_000 ? .mb : .kb
                            next.amount = String(bytes / next.unit.multiplier)
                        }
                        next.preset = choice
                        fit = next
                    }
                )) {
                    Text("Off").tag(FitPreset?.none)
                    Divider()
                    ForEach(FitPreset.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                .frame(width: 177)
                .help("Limit the final file, including audio and metadata.")
                Spacer(minLength: 0)
                if let bytes = fit?.bytes {
                    Text(bytes == 1 ? "1 byte" : "\(bytes.formatted()) bytes").monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }.frame(height: 24)
            if let active = Binding($fit) {
                if active.wrappedValue.preset == .custom {
                    HStack {
                        TextField("Size", text: active.amount).accessibilityLabel("Custom size")
                            .textFieldStyle(.roundedBorder)
                        Picker("Unit", selection: active.unit) {
                            ForEach(FileSizeUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 194)
                    }.frame(height: 24)
                }
                Toggle("Allow smaller dimensions if needed", isOn: active.allowResize)
                    .frame(height: 24)
            }
        }
        .font(.system(size: 12))
    }
}

extension ImageOptions {
    /// Expand the fixed preset only for the new, editable request.
    private var editable: Self {
        guard action == .webReady, video == nil else { return self }
        var copy = self
        copy.action = .resize
        copy.resize = .fit
        copy.pixels = "1920"
        copy.height = "1920"
        copy.format = .webp
        copy.compression = .lossless
        copy.fit = nil
        return copy
    }

    func fittingOptions() -> Self {
        if var video {
            video.fit = video.fit ?? FitOptions(preset: .mb10)
            return forVideo(video)
        }
        var copy = editable
        copy.fit = copy.fit ?? FitOptions()
        return copy
    }

    func comparisonOptions(for item: CardItem) -> Self {
        guard video == nil, let format = item.outputFormat else { return self }
        var copy = editable
        if copy.action == .optimize { copy.action = .convert }
        copy.format = format
        copy.strongOptimize = false
        copy.compression = item.imageQuality == nil ? .lossless : .custom
        if let quality = item.imageQuality { copy.customQuality = Double(quality) }
        return copy
    }
}
