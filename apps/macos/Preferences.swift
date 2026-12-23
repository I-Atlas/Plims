import AppKit
import Combine

enum RevealMode: String, CaseIterable {
    case automatic = "Automatically", optionOnly = "With modifier", manual = "Manually"
}

enum DropModifier: String, CaseIterable {
    case command = "⌘ Command", option = "⌥ Option", shift = "⇧ Shift", control = "⌃ Control", off = "Off"

    var flags: NSEvent.ModifierFlags {
        switch self {
        case .command: .command
        case .option: .option
        case .shift: .shift
        case .control: .control
        case .off: []
        }
    }
}

enum OutputPolicy: String, CaseIterable {
    case sibling = "Beside originals", folder = "Selected folder", temporary = "Temporary folder"
}

enum ResultPresentation: String, CaseIterable {
    case automatic = "Automatic", full = "Full", compact = "Compact", silent = "Silent"
}

enum ResultPlacement: String, CaseIterable {
    case pointer = "Near pointer", topLeft = "Top left", topRight = "Top right"
    case bottomLeft = "Bottom left", bottomRight = "Bottom right"
}

enum ResultButton: String, CaseIterable {
    case copy = "Copy", reveal = "Reveal", quickLook = "Quick Look", share = "Share", saveAs = "Save As"

    var symbol: String {
        switch self {
        case .copy: "doc.on.doc"
        case .reveal: "folder"
        case .quickLook: "eye"
        case .share: "square.and.arrow.up"
        case .saveAs: "square.and.arrow.down"
        }
    }
}

enum AppAppearance: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"

    @MainActor var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Persist only user choices. Codec capabilities are reloaded from the linked
/// engine, and a one-off panel edit never leaks into the next launch.
@MainActor
final class Preferences: ObservableObject {
    private static let key = "Plims.preferences.v1"
    private let defaults: UserDefaults
    private var restoring = false

    @Published var appearance = AppAppearance.system { didSet { save() } }
    @Published var showOnLaunch = false { didSet { save() } }
    @Published var revealMode = RevealMode.automatic { didSet { save() } }
    @Published var pinned = false { didSet { save() } }
    @Published var excludedBundleIDs: Set<String> = [] { didSet { save() } }
    @Published var strongModifier = DropModifier.command { didSet { save() } }
    @Published var revealModifier = DropModifier.option { didSet { save() } }
    @Published var autoCopy = false { didSet { save() } }
    @Published var outputPolicy = OutputPolicy.sibling { didSet { save() } }
    @Published var folder: URL? { didSet { save() } }
    @Published var nameTemplate = "" { didSet { save() } }
    @Published var imageOptions = ImageOptions() { didSet { save() } }
    @Published var presentation = ResultPresentation.automatic { didSet { save() } }
    @Published var compactThreshold = 6 { didSet { save() } }
    @Published var placement = ResultPlacement.pointer { didSet { save() } }
    @Published var followCursor = true { didSet { save() } }
    @Published var fileHideSeconds = 0 { didSet { save() } }
    @Published var clipboardHideSeconds = 0 { didSet { save() } }
    @Published var buttons: Set<ResultButton> = [.copy, .reveal] { didSet { save() } }
    @Published var dismissAfterDrag = false { didSet { save() } }
    @Published var workers = 2 { didSet { save() } }
    @Published var memoryMB = 256 { didSet { save() } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore(defaults.dictionary(forKey: Self.key) ?? [:])
    }

    func reset() {
        restore([:])
        defaults.removeObject(forKey: Self.key)
    }

    private func save() {
        guard !restoring else { return }
        var values: [String: Any] = [
            "appearance": appearance.rawValue, "showOnLaunch": showOnLaunch,
            "revealMode": revealMode.rawValue, "pinned": pinned,
            "excludedBundleIDs": excludedBundleIDs.sorted(),
            "strongModifier": strongModifier.rawValue, "revealModifier": revealModifier.rawValue,
            "autoCopy": autoCopy, "outputPolicy": outputPolicy.rawValue,
            "nameTemplate": nameTemplate, "images": imageOptions.storedChoices,
            "presentation": presentation.rawValue, "compactThreshold": compactThreshold,
            "placement": placement.rawValue, "followCursor": followCursor,
            "fileHideSeconds": fileHideSeconds, "clipboardHideSeconds": clipboardHideSeconds,
            "buttons": buttons.map(\.rawValue).sorted(), "dismissAfterDrag": dismissAfterDrag,
            "workers": workers, "memoryMB": memoryMB,
        ]
        if let folder, folder.isFileURL { values["folder"] = folder.path }
        defaults.set(values, forKey: Self.key)
    }

    private func restore(_ values: [String: Any]) {
        restoring = true
        defer { restoring = false }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = values[key] as? String else { return fallback }
            return T(rawValue: raw) ?? fallback
        }
        func number(_ key: String, _ range: ClosedRange<Int>, _ fallback: Int) -> Int {
            guard let value = values[key] as? Int, range.contains(value) else { return fallback }
            return value
        }

        appearance = choice("appearance", .system)
        showOnLaunch = values["showOnLaunch"] as? Bool ?? false
        revealMode = choice("revealMode", .automatic)
        pinned = values["pinned"] as? Bool ?? false
        excludedBundleIDs = Set(values["excludedBundleIDs"] as? [String] ?? [])
        revealModifier = choice("revealModifier", .option)
        if revealModifier == .off { revealModifier = .option }
        strongModifier = choice("strongModifier", .command)
        if strongModifier == revealModifier { strongModifier = .off }
        autoCopy = values["autoCopy"] as? Bool ?? false
        outputPolicy = choice("outputPolicy", .sibling)
        folder = (values["folder"] as? String).flatMap { path in
            path.hasPrefix("/") && !path.contains("\0") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        }
        nameTemplate = values["nameTemplate"] as? String ?? ""
        imageOptions = ImageOptions(storedChoices: values["images"] as? [String: Any] ?? [:])
        presentation = choice("presentation", .automatic)
        compactThreshold = number("compactThreshold", 2...30, 6)
        placement = choice("placement", .pointer)
        followCursor = values["followCursor"] as? Bool ?? true
        fileHideSeconds = number("fileHideSeconds", 0...3600, 0)
        clipboardHideSeconds = number("clipboardHideSeconds", 0...3600, 0)
        buttons = (values["buttons"] as? [String]).map {
            Set($0.compactMap(ResultButton.init(rawValue:)))
        } ?? [.copy, .reveal]
        dismissAfterDrag = values["dismissAfterDrag"] as? Bool ?? false
        workers = number("workers", 1...4, 2)
        memoryMB = number("memoryMB", 64...512, 256)
    }
}

private extension ImageOptions {
    var storedChoices: [String: Any] {
        var choices: [String: Any] = [
            "action": action.rawValue, "compression": compression.rawValue, "quality": customQuality,
            "resize": resize.rawValue, "pixels": pixels, "height": height, "percent": percent,
        ]
        if let target { choices["format"] = target.mediaType }
        if let background { choices["background"] = background == .white ? "white" : "black" }
        return choices
    }

    init(storedChoices choices: [String: Any]) {
        self.init()
        action = (choices["action"] as? String).flatMap(PanelAction.init(rawValue:)) ?? .optimize
        if let requested = choices["format"] as? String,
           let codec = codecs.first(where: { $0.write && $0.mediaType == requested }) {
            format = codec.format
        }
        compression = (choices["compression"] as? String).flatMap(CompressionChoice.init(rawValue:)) ?? .balanced
        if let quality = choices["quality"] as? Double, (1...100).contains(quality) {
            customQuality = quality.rounded()
        }
        switch choices["background"] as? String {
        case "white": background = .white
        case "black": background = .black
        default: background = nil
        }
        resize = (choices["resize"] as? String).flatMap(ResizeChoice.init(rawValue:)) ?? .longEdge
        pixels = choices["pixels"] as? String ?? pixels
        height = choices["height"] as? String ?? height
        percent = choices["percent"] as? String ?? percent
    }
}
