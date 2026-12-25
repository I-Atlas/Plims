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

struct ClipboardOptions: Equatable {
    static let limitRange = 1...8
    static let sizes: [ResizeChoice] = [.width, .height, .longEdge]
    var automatic = false
    var allowPhotos = false
    var limit = 1
    var excludedBundleIDs: Set<String> = []
    var image: ImageOptions = {
        var image = ImageOptions()
        image.action = .convert
        return image
    }()

    fileprivate var storedChoices: [String: Any] {
        ["automatic": automatic, "allowPhotos": allowPhotos, "limit": limit,
         "excludedBundleIDs": excludedBundleIDs.sorted(), "image": image.storedChoices]
    }

    fileprivate init?(storedChoices: [String: Any]) {
        guard let automatic = storedChoices["automatic"] as? Bool,
              let photos = storedChoices["allowPhotos"] as? Bool,
              let limit = storedChoices["limit"] as? Int, Self.limitRange.contains(limit),
              let exclusions = storedChoices["excludedBundleIDs"] as? [String],
              let choices = storedChoices["image"] as? [String: Any] else { return nil }
        let image = ImageOptions(storedChoices: choices)
        guard image.hasTarget, image.target?.mediaType == choices["format"] as? String,
              Self.sizes.contains(image.resize), image.fit == nil else { return nil }
        self.automatic = automatic
        allowPhotos = photos
        self.limit = limit
        excludedBundleIDs = Set(exclusions)
        self.image = image
    }

    init() {}
}

extension WatchOptions {
    /// Validate stored references without probing volumes on the main actor.
    /// FolderWatcher checks availability, links and volume type before scanning.
    mutating func addFolders(_ urls: [URL]) {
        var paths = Set(folders.map(\.path))
        for url in urls {
            guard folders.count < Self.folderLimit else { break }
            guard url.isFileURL, ["", "localhost"].contains(url.host ?? ""), url.path.hasPrefix("/"),
                  url.path != "/", !url.path.contains("\0"), !url.pathComponents.contains(".."),
                  paths.insert(url.path).inserted else { continue }
            folders.append(url)
        }
    }

    fileprivate init?(storedChoices data: Data) {
        guard let value = try? PropertyListDecoder().decode(Self.self, from: data),
              [value.images, value.videos].allSatisfy({
                  WatchFilter.limitRange.contains($0.limit) &&
                      min($0.minBytes, $0.maxBytes, $0.minLongEdge, $0.maxLongEdge) >= 0
              }) else { return nil }
        self = value
        folders = []
        addFolders(value.folders)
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
    @Published var watchOptions = WatchOptions() { didSet { save() } }
    @Published var clipboardOptions = ClipboardOptions() { didSet { save() } }
    @Published var outputPolicy = OutputPolicy.sibling { didSet { save() } }
    @Published var folder: URL? { didSet { save() } }
    @Published var nameTemplate = "" { didSet { save() } }
    @Published var videoOptions = VideoOptions() { didSet { save() } }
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
    // Keep selections below the threshold within the direct queue's 64 slots.
    static let batchThresholdRange = 2...65
    static let batchLimitRange = 1...16
    @Published var batchThreshold = 31 { didSet { save() } }
    @Published var batchLimit = 8 { didSet { save() } }
    @Published var preserveFolders = false { didSet { save() } }
    @Published var batchPresets: [BatchPreset] = [] { didSet { save() } }
    @Published var recentBatch: BatchConfiguration? { didSet { save() } }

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
            "clipboard": clipboardOptions.storedChoices,
            "nameTemplate": nameTemplate, "images": imageOptions.storedChoices,
            "presentation": presentation.rawValue, "compactThreshold": compactThreshold,
            "placement": placement.rawValue, "followCursor": followCursor,
            "fileHideSeconds": fileHideSeconds, "clipboardHideSeconds": clipboardHideSeconds,
            "buttons": buttons.map(\.rawValue).sorted(), "dismissAfterDrag": dismissAfterDrag,
            "workers": workers, "memoryMB": memoryMB,
            "batchThreshold": batchThreshold, "batchLimit": batchLimit,
            "preserveFolders": preserveFolders, "batchPresets": batchPresets.map(\.storedChoices),
        ]
        values["video"] = videoOptions.storedChoices
        values["watches"] = try? PropertyListEncoder().encode(watchOptions)
        values["recentBatch"] = recentBatch?.storedChoices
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
        let watches = (values["watches"] as? Data).flatMap(WatchOptions.init(storedChoices:))
        watchOptions = watches ?? WatchOptions()
        // The global pause flag lives with watches. If it is unreadable, keep monitoring off.
        var clipboard = (values["clipboard"] as? [String: Any]).flatMap(ClipboardOptions.init(storedChoices:))
            ?? ClipboardOptions()
        if watches == nil { clipboard.automatic = false }
        clipboardOptions = clipboard
        outputPolicy = choice("outputPolicy", .sibling)
        folder = (values["folder"] as? String).flatMap { path in
            path.hasPrefix("/") && !path.contains("\0") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        }
        nameTemplate = values["nameTemplate"] as? String ?? ""
        videoOptions = (values["video"] as? Data).flatMap(VideoOptions.init(storedChoices:)) ?? VideoOptions()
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
        batchThreshold = number("batchThreshold", Self.batchThresholdRange, 31)
        batchLimit = number("batchLimit", Self.batchLimitRange, 8)
        preserveFolders = values["preserveFolders"] as? Bool ?? false
        let presets = values["batchPresets"] as? [[String: Any]] ?? []
        var ids = Set<UUID>()
        batchPresets = presets.compactMap(BatchPreset.init(storedChoices:)).filter { ids.insert($0.id).inserted }
        recentBatch = (values["recentBatch"] as? [String: Any]).flatMap(BatchConfiguration.init(storedChoices:))
    }
}

private extension ImageOptions {
    // Batch presets include the destination policy, but never source paths,
    // resolved cache directories, or item-specific relative directories.
    var batchChoices: [String: Any] {
        var values = storedChoices
        values["temporary"] = temporary
        values["template"] = nameTemplate
        if !temporary, let directory, directory.isFileURL { values["directory"] = directory.path }
        return values
    }

    init?(batchChoices values: [String: Any]) {
        self.init(storedChoices: values)
        guard values["action"] as? String == action.rawValue,
              values["format"] as? String == target?.mediaType else { return nil }
        temporary = values["temporary"] as? Bool ?? false
        nameTemplate = values["template"] as? String ?? ""
        if let value = values["directory"] {
            guard !temporary, let path = value as? String, path.hasPrefix("/"), !path.contains("\0") else { return nil }
            directory = URL(fileURLWithPath: path, isDirectory: true)
        }
        if validation != nil { return nil }
    }

    var storedChoices: [String: Any] {
        var choices: [String: Any] = [
            "action": action.rawValue, "compression": compression.rawValue, "quality": customQuality,
            "resize": resize.rawValue, "pixels": pixels, "height": height, "percent": percent,
        ]
        if let fit { choices["fit"] = try? PropertyListEncoder().encode(fit) }
        choices["strong"] = strongOptimize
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
        strongOptimize = choices["strong"] as? Bool ?? false
        if let data = choices["fit"] as? Data {
            fit = try? PropertyListDecoder().decode(FitOptions.self, from: data)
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

private extension BatchConfiguration {
    var storedChoices: [String: Any] {
        var values: [String: Any] = ["defaults": defaults.batchChoices, "preserveFolders": preserveFolders]
        values["images"] = images?.batchChoices
        values["videoDefaults"] = videoDefaults.storedChoices
        values["videos"] = videos?.storedChoices
        return values
    }

    init?(storedChoices values: [String: Any]) {
        guard let choices = values["defaults"] as? [String: Any],
              let defaults = ImageOptions(batchChoices: choices) else { return nil }
        self.init(defaults: defaults, preserveFolders: values["preserveFolders"] as? Bool ?? false)
        if let value = values["images"] {
            guard let choices = value as? [String: Any], let options = ImageOptions(batchChoices: choices) else { return nil }
            images = options
        }
        // Existing image-only presets predate these two keys.
        if let value = values["videoDefaults"] {
            guard let data = value as? Data, let options = VideoOptions(storedChoices: data) else { return nil }
            videoDefaults = options
        }
        if let value = values["videos"] {
            guard let data = value as? Data, let options = VideoOptions(storedChoices: data) else { return nil }
            videos = options
        }
    }
}

private extension BatchPreset {
    var storedChoices: [String: Any] {
        ["id": id.uuidString, "name": name, "scope": scope.rawValue, "configuration": configuration.storedChoices]
    }

    init?(storedChoices values: [String: Any]) {
        guard let raw = values["id"] as? String, let id = UUID(uuidString: raw),
              let name = values["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let choices = values["configuration"] as? [String: Any],
              let configuration = BatchConfiguration(storedChoices: choices) else { return nil }
        let scope: Scope
        if let raw = values["scope"] {
            guard let raw = raw as? String, let chosen = Scope(rawValue: raw) else { return nil }
            scope = chosen
        } else if let imagesOnly = values["imagesOnly"] as? Bool {
            scope = imagesOnly ? .images : .batch
        } else {
            return nil
        }
        self.init(id: id, name: name, configuration: configuration, scope: scope)
    }
}
