import AppKit

@MainActor
enum PreferencesTests {
    static func run() {
        let suite = "org.plims.tests.preferences.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("keep", forKey: "unrelated")
        let prefs = Preferences(defaults: defaults)
        checkDefaults(prefs)

        prefs.appearance = .dark
        prefs.showOnLaunch = true
        prefs.pinned = true
        prefs.revealMode = .optionOnly
        prefs.revealModifier = .shift
        prefs.strongModifier = .control
        prefs.excludedBundleIDs = ["org.example.Test", "org.example.Second"]
        prefs.autoCopy = true
        prefs.clipboardOptions.automatic = true
        prefs.clipboardOptions.allowPhotos = true
        prefs.clipboardOptions.limit = 3
        prefs.clipboardOptions.excludedBundleIDs = ["org.example.Private"]
        prefs.clipboardOptions.image.action = .resize
        prefs.clipboardOptions.image.resize = .height
        prefs.clipboardOptions.image.pixels = "2048"
        prefs.clipboardOptions.image.format = .jpeg
        prefs.clipboardOptions.image.background = .black
        prefs.clipboardOptions.image.compression = .custom
        prefs.clipboardOptions.image.customQuality = 75
        let watched = URL(fileURLWithPath: "/tmp/Plims tests/Снимки", isDirectory: true)
        prefs.watchOptions.addFolders([watched, watched, URL(string: "https://example.org/")!,
                                       URL(string: "file://elsewhere/tmp/")!])
        precondition(prefs.watchOptions.folders == [watched])
        prefs.watchOptions.copyBack = true
        prefs.watchOptions.paused = true
        prefs.watchOptions.images.extensions = "jpg, png"
        prefs.watchOptions.images.nameContains = "Screenshot"
        prefs.watchOptions.images.maxLongEdge = 1920
        prefs.watchOptions.images.minBytes = 10
        prefs.watchOptions.images.excludedPaths = "drafts, Output"
        prefs.watchOptions.videos.limit = 3
        prefs.watchOptions.videos.enabled = false
        prefs.outputPolicy = .folder
        prefs.folder = URL(fileURLWithPath: "/tmp/Plims test", isDirectory: true)
        prefs.nameTemplate = "{name}-{width}x{height}.{ext}"
        prefs.imageOptions.action = .resize
        prefs.imageOptions.format = .jpeg
        prefs.imageOptions.background = .white
        prefs.imageOptions.compression = .custom
        prefs.imageOptions.customQuality = 72
        prefs.imageOptions.fit = FitOptions(preset: .custom, amount: "1.25", unit: .mib, allowResize: true)
        prefs.imageOptions.resize = .crop
        prefs.imageOptions.pixels = "800"
        prefs.imageOptions.height = "600"
        prefs.videoOptions.fit = FitOptions(preset: .mb10)
        prefs.videoOptions.container = .mov
        prefs.videoOptions.codec = .hevc
        prefs.videoOptions.longEdge = 1280
        prefs.videoOptions.fps = 30
        prefs.videoOptions.audio = .remove
        prefs.videoOptions.acceleration = .software
        prefs.videoOptions.quality = 85
        prefs.videoOptions.nameTemplate = "{name}-clip.{ext}"
        prefs.videoOptions.temporary = true
        precondition(prefs.videoOptions.forDrop(strong: true).quality == 55 && prefs.videoOptions.quality == 85)
        prefs.presentation = .compact
        prefs.compactThreshold = 10
        prefs.placement = .bottomRight
        prefs.followCursor = false
        prefs.fileHideSeconds = 15
        prefs.clipboardHideSeconds = 5
        prefs.dismissAfterDrag = true
        prefs.buttons = [.saveAs, .share, .quickLook]
        prefs.workers = 3
        prefs.memoryMB = 384
        prefs.batchThreshold = 20
        prefs.batchLimit = 12
        prefs.preserveFolders = true
        var image = prefs.imageOptions
        image.nameTemplate = prefs.nameTemplate
        image.directory = prefs.folder
        var original = ImageOptions()
        original.action = .optimize
        original.strongOptimize = true
        original.temporary = true
        var batch = BatchConfiguration(defaults: original, preserveFolders: true)
        precondition(batch.effective() == original)
        batch.images = image
        precondition(batch.effective() == image)
        precondition(batch.effective(for: prefs.imageOptions) == prefs.imageOptions)
        prefs.batchPresets = [
            BatchPreset(name: "Storefront", configuration: batch),
            BatchPreset(name: "Thumbnails", configuration: batch, imagesOnly: true),
        ]
        prefs.recentBatch = batch
        batch.images?.pixels = "300"
        precondition(prefs.recentBatch?.effective() == image)

        let next = Preferences(defaults: defaults)
        precondition(next.appearance == .dark && next.showOnLaunch && next.pinned)
        precondition(next.revealMode == .optionOnly && next.revealModifier.flags == .shift)
        precondition(next.strongModifier.flags == .control && next.excludedBundleIDs == prefs.excludedBundleIDs)
        precondition(next.autoCopy && next.outputPolicy == .folder && next.folder == prefs.folder)
        precondition(next.clipboardOptions == prefs.clipboardOptions)
        precondition(next.watchOptions == prefs.watchOptions)
        precondition(next.videoOptions == prefs.videoOptions)
        precondition(next.nameTemplate == prefs.nameTemplate && next.imageOptions == prefs.imageOptions)
        precondition(next.presentation == .compact && next.compactThreshold == 10)
        precondition(next.placement == .bottomRight && !next.followCursor && next.dismissAfterDrag)
        precondition(next.fileHideSeconds == 15 && next.clipboardHideSeconds == 5 && next.buttons == prefs.buttons)
        precondition(next.workers == 3 && next.memoryMB == 384)
        precondition(next.batchThreshold == 20 && next.batchLimit == 12 && next.preserveFolders)
        precondition(next.recentBatch == prefs.recentBatch && next.batchPresets == prefs.batchPresets)
        let fresh = BatchConfiguration(defaults: next.imageOptions)
        precondition(next.batchPresets[0].applying(to: fresh) == next.recentBatch)
        let onlyImages = next.batchPresets[1].applying(to: fresh)
        precondition(onlyImages.defaults == fresh.defaults && !onlyImages.preserveFolders && onlyImages.images == image)
        next.batchPresets.removeLast()
        next.recentBatch = nil
        let afterRemoval = Preferences(defaults: defaults)
        precondition(afterRemoval.batchPresets == next.batchPresets && afterRemoval.recentBatch == nil)
        var oneOff = next.imageOptions
        oneOff.action = .optimize
        oneOff.directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
        precondition(next.imageOptions.action == .resize && next.imageOptions.directory == nil)
        precondition(oneOff != next.imageOptions)

        var damaged = defaults.dictionary(forKey: "Plims.preferences.v1")!
        damaged["watches"] = Data([0])
        defaults.set(damaged, forKey: "Plims.preferences.v1")
        let interrupted = Preferences(defaults: defaults)
        precondition(interrupted.watchOptions == WatchOptions() && !interrupted.clipboardOptions.automatic)
        next.clipboardOptions.image.resize = .crop
        precondition(Preferences(defaults: defaults).clipboardOptions == ClipboardOptions())
        next.clipboardOptions.image.resize = .width
        next.clipboardOptions.limit = ClipboardOptions.limitRange.upperBound + 1
        precondition(Preferences(defaults: defaults).clipboardOptions == ClipboardOptions())
        next.watchOptions.images.limit = -1
        precondition(Preferences(defaults: defaults).watchOptions.folders.isEmpty)

        next.reset()
        checkDefaults(next)
        checkDefaults(Preferences(defaults: defaults))
        precondition(defaults.string(forKey: "unrelated") == "keep")
        defaults.set([
            "workers": 0, "memoryMB": Int.max, "compactThreshold": 1, "appearance": "unknown",
            "revealModifier": DropModifier.command.rawValue, "strongModifier": DropModifier.command.rawValue,
            "folder": "../outside", "images": ["quality": 220, "background": "invalid"],
            "batchThreshold": 66, "batchLimit": 0, "batchPresets": [["name": "Bad"]],
            "recentBatch": ["defaults": ["action": "Optimize", "format": "image/webp", "directory": "../outside"]],
        ] as [String: Any], forKey: "Plims.preferences.v1")
        let safe = Preferences(defaults: defaults)
        precondition(safe.workers == 2 && safe.memoryMB == 256 && safe.compactThreshold == 6)
        precondition(safe.appearance == .system && safe.strongModifier == .off)
        precondition(safe.folder == nil && safe.imageOptions.background == nil && safe.imageOptions.customQuality == 80)
        precondition(safe.batchThreshold == 31 && safe.batchLimit == 8)
        precondition(safe.batchPresets.isEmpty && safe.recentBatch == nil)
        precondition(safe.clipboardOptions == ClipboardOptions() && safe.watchOptions == WatchOptions())
        precondition(SettingsSection.clipboard.matches("Photos paste") && SettingsSection.automation.matches("Watch filters"))
        precondition(SettingsSection.batch.matches("queue presets"))
        precondition(SettingsSection.files.matches("  NAME  template ") && !SettingsSection.files.matches("memory"))
        precondition(SettingsSection.results.matches("hidE") && SettingsSection.images.matches("JPEG quality"))
        precondition(SettingsSection.allCases.allSatisfy { $0.matches("") })
        print("PASS preference defaults, round trip, reset, invalid values and settings search")
    }

    private static func checkDefaults(_ prefs: Preferences) {
        precondition(prefs.appearance == .system && !prefs.showOnLaunch && !prefs.pinned)
        precondition(prefs.revealMode == .automatic && prefs.revealModifier == .option)
        precondition(prefs.strongModifier == .command && prefs.excludedBundleIDs.isEmpty && !prefs.autoCopy)
        precondition(prefs.watchOptions == WatchOptions() && prefs.watchOptions.folders.isEmpty)
        precondition(!prefs.watchOptions.copyBack && !prefs.watchOptions.paused)
        precondition(prefs.clipboardOptions == ClipboardOptions() && !prefs.clipboardOptions.automatic)
        precondition(!prefs.clipboardOptions.allowPhotos && prefs.clipboardOptions.limit == 1)
        precondition(prefs.clipboardOptions.image.action == .convert && prefs.clipboardOptions.image.format == .webp)
        precondition(prefs.outputPolicy == .sibling && prefs.folder == nil && prefs.nameTemplate.isEmpty)
        precondition(prefs.videoOptions == VideoOptions())
        precondition(prefs.imageOptions.action == .optimize && prefs.imageOptions.background == nil)
        precondition(prefs.presentation == .automatic && prefs.compactThreshold == 6)
        precondition(prefs.placement == .pointer && prefs.followCursor && !prefs.dismissAfterDrag)
        precondition(prefs.fileHideSeconds == 0 && prefs.clipboardHideSeconds == 0)
        precondition(prefs.buttons == [.copy, .reveal] && prefs.workers == 2 && prefs.memoryMB == 256)
        precondition(prefs.batchThreshold == 31 && prefs.batchLimit == 8 && !prefs.preserveFolders)
        precondition(prefs.batchPresets.isEmpty && prefs.recentBatch == nil)
    }
}
