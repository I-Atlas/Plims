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
        prefs.outputPolicy = .folder
        prefs.folder = URL(fileURLWithPath: "/tmp/Plims test", isDirectory: true)
        prefs.nameTemplate = "{name}-{width}x{height}.{ext}"
        prefs.imageOptions.action = .resize
        prefs.imageOptions.format = .jpeg
        prefs.imageOptions.background = .white
        prefs.imageOptions.compression = .custom
        prefs.imageOptions.customQuality = 72
        prefs.imageOptions.resize = .crop
        prefs.imageOptions.pixels = "800"
        prefs.imageOptions.height = "600"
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

        let next = Preferences(defaults: defaults)
        precondition(next.appearance == .dark && next.showOnLaunch && next.pinned)
        precondition(next.revealMode == .optionOnly && next.revealModifier.flags == .shift)
        precondition(next.strongModifier.flags == .control && next.excludedBundleIDs == prefs.excludedBundleIDs)
        precondition(next.autoCopy && next.outputPolicy == .folder && next.folder == prefs.folder)
        precondition(next.nameTemplate == prefs.nameTemplate && next.imageOptions == prefs.imageOptions)
        precondition(next.presentation == .compact && next.compactThreshold == 10)
        precondition(next.placement == .bottomRight && !next.followCursor && next.dismissAfterDrag)
        precondition(next.fileHideSeconds == 15 && next.clipboardHideSeconds == 5 && next.buttons == prefs.buttons)
        precondition(next.workers == 3 && next.memoryMB == 384)
        var oneOff = next.imageOptions
        oneOff.action = .optimize
        oneOff.directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
        precondition(next.imageOptions.action == .resize && next.imageOptions.directory == nil)
        precondition(oneOff != next.imageOptions)

        next.reset()
        checkDefaults(next)
        checkDefaults(Preferences(defaults: defaults))
        precondition(defaults.string(forKey: "unrelated") == "keep")
        defaults.set([
            "workers": 0, "memoryMB": Int.max, "compactThreshold": 1, "appearance": "unknown",
            "revealModifier": DropModifier.command.rawValue, "strongModifier": DropModifier.command.rawValue,
            "folder": "../outside", "images": ["quality": 220, "background": "invalid"],
        ] as [String: Any], forKey: "Plims.preferences.v1")
        let safe = Preferences(defaults: defaults)
        precondition(safe.workers == 2 && safe.memoryMB == 256 && safe.compactThreshold == 6)
        precondition(safe.appearance == .system && safe.strongModifier == .off)
        precondition(safe.folder == nil && safe.imageOptions.background == nil && safe.imageOptions.customQuality == 80)
        precondition(SettingsSection.files.matches("  NAME  template ") && !SettingsSection.files.matches("memory"))
        precondition(SettingsSection.results.matches("hidE") && SettingsSection.images.matches("JPEG quality"))
        precondition(SettingsSection.allCases.allSatisfy { $0.matches("") })
        print("PASS preference defaults, round trip, reset, invalid values and settings search")
    }

    private static func checkDefaults(_ prefs: Preferences) {
        precondition(prefs.appearance == .system && !prefs.showOnLaunch && !prefs.pinned)
        precondition(prefs.revealMode == .automatic && prefs.revealModifier == .option)
        precondition(prefs.strongModifier == .command && prefs.excludedBundleIDs.isEmpty && !prefs.autoCopy)
        precondition(prefs.outputPolicy == .sibling && prefs.folder == nil && prefs.nameTemplate.isEmpty)
        precondition(prefs.imageOptions.action == .optimize && prefs.imageOptions.background == nil)
        precondition(prefs.presentation == .automatic && prefs.compactThreshold == 6)
        precondition(prefs.placement == .pointer && prefs.followCursor && !prefs.dismissAfterDrag)
        precondition(prefs.fileHideSeconds == 0 && prefs.clipboardHideSeconds == 0)
        precondition(prefs.buttons == [.copy, .reveal] && prefs.workers == 2 && prefs.memoryMB == 256)
    }
}
