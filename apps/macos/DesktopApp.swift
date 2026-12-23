import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class PlimsMenu: NSObject {
    let menu = NSMenu(title: "Plims")
    private let shortcut: ShortcutController
    private let shortcutItem = NSMenuItem(title: "Shortcut", action: nil, keyEquivalent: "")
    private let show: () -> Void
    private let choose: () -> Void
    var openSettings: () -> Void = {}
    var restore: () -> Void = {}
    private let restoreItem = NSMenuItem(title: "Restore Last Result", action: #selector(restoreLast),
                                         keyEquivalent: "z")

    init(shortcut: ShortcutController, show: @escaping () -> Void, choose: @escaping () -> Void) {
        self.shortcut = shortcut
        self.show = show
        self.choose = choose
        super.init()
        menu.autoenablesItems = false
        menu.addItem(withTitle: "Show Plims", action: #selector(openPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Choose Images…", action: #selector(chooseImages), keyEquivalent: "o").target = self
        restoreItem.target = self
        restoreItem.isEnabled = false
        menu.addItem(restoreItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target = self
        shortcutItem.submenu = shortcut.menu
        menu.addItem(shortcutItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Plims", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        updateShortcut()
    }

    func updateShortcut() {
        let suffix = shortcut.conflict ? " unavailable" : ""
        shortcutItem.title = "Shortcut    \(shortcut.displayName)\(suffix)"
    }

    func updateResults(count: Int, canRestore: Bool) {
        menu.items.first?.title = count == 0 ? "Show Plims" : "Show Results (\(count))"
        restoreItem.isEnabled = canRestore
    }

    @objc private func settings() { openSettings() }
    @objc private func restoreLast() { restore() }
    @objc private func openPanel() { show() }
    @objc private func chooseImages() { choose() }
}

@MainActor
final class DesktopApp: NSObject, NSApplicationDelegate {
    private let model = DesktopModel()
    private lazy var settings = SettingsController(preferences: model.preferences, shortcut: shortcut)
    private lazy var dragMonitor = DragMonitor(panel: panel, preferences: model.preferences)
    private var subscriptions: Set<AnyCancellable> = []
    private var outsideClick: Any?
    private lazy var panel = DropPanel(model: model) { [weak self] in self?.choose() }
    private lazy var shortcut = ShortcutController { [weak self] in self?.panel.reveal() }
    private lazy var commands = PlimsMenu(
        shortcut: shortcut,
        show: { [weak self] in self?.panel.reveal(keyboard: true) },
        choose: { [weak self] in self?.choose() }
    )
    private var statusItem: NSStatusItem?
    private var chooser: NSOpenPanel?
    private var stopping = false

    static func run() {
        let app = NSApplication.shared
        let delegate = DesktopApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private func showSettings() {
        guard !panel.busy else { return }
        if !model.preferences.pinned { panel.hidePanel() }
        settings.show()
    }

    // Accessory applications still need an Edit menu to route standard text
    // shortcuts to the field editor in Settings, sheets and the drop panel.
    private func installMenu() {
        let bar = NSMenu()
        let application = NSMenu()
        application.addItem(withTitle: "Settings…", action: #selector(openPreferences), keyEquivalent: ",").target = self
        application.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        application.addItem(withTitle: "Quit Plims", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "Plims", action: nil, keyEquivalent: "").submenu = application
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [
            ("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"),
            ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a"),
        ] { edit.addItem(withTitle: title, action: action, keyEquivalent: key) }
        bar.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar
    }

    @objc private func openPreferences() { showSettings() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: "Plims")
        item.button?.toolTip = "Plims"
        item.menu = commands.menu
        statusItem = item
        shortcut.onChange = { [weak self] in
            guard let self else { return }
            commands.updateShortcut()
            settings.shortcutDidChange()
            model.shortcut = shortcut.conflict ? "Shortcut unavailable" : (shortcut.displayName == "Off" ? "" : shortcut.displayName)
        }
        panel.chooseFolder = { [weak self] in self?.choose(folder: true) }
        panel.showMenu = { [weak self] in
            self?.commands.menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        panel.showSettings = { [weak self] in self?.showSettings() }
        commands.openSettings = panel.showSettings
        commands.restore = { [weak self] in
            self?.model.restoreLast()
            self?.panel.reveal(keyboard: true)
        }
        settings.cleanCache = { [weak self] in await self?.model.cleanCache() ?? "" }
        model.$items.map(\.count).removeDuplicates()
            .combineLatest(model.$lastDismissed.map { $0 != nil }.removeDuplicates())
            .sink { [weak self] count, restore in
                self?.commands.updateResults(count: count, canRestore: restore)
            }.store(in: &subscriptions)
        let prefs = model.preferences
        prefs.$appearance.sink { NSApp.appearance = $0.nsAppearance }.store(in: &subscriptions)
        prefs.$pinned.dropFirst().sink { [weak self] pinned in
            guard let self, pinned, !panel.isVisible, !panel.busy else { return }
            panel.reveal()
        }.store(in: &subscriptions)
        Publishers.CombineLatest4(prefs.$presentation, prefs.$compactThreshold, prefs.$placement, prefs.$followCursor)
            .dropFirst().sink { [weak self] _ in
                Task { @MainActor in self?.panel.resizeForResults() }
            }.store(in: &subscriptions)
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            guard let self, panel.isVisible, !model.preferences.pinned, !panel.busy,
                  !panel.frame.contains(NSEvent.mouseLocation), !model.items.contains(where: \.pending) else { return }
            panel.hidePanel()
        }
        shortcut.start()
        dragMonitor.start()
        if prefs.showOnLaunch || prefs.pinned { panel.reveal() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if chooser == nil && !stopping { panel.reveal(keyboard: true) }
        return true
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if panel.isVisible { panel.reveal() }
    }

    private func choose(folder: Bool = false) {
        guard !stopping else { return }
        if let chooser {
            chooser.makeKeyAndOrderFront(nil)
            return
        }
        let selection = model.settings
        if !folder, let issue = selection.validation {
            model.notice = issue
            panel.reveal(keyboard: true)
            return
        }
        let dialog = NSOpenPanel()
        chooser = dialog
        dialog.title = folder ? "Output folder" : selection.title
        dialog.prompt = folder ? "Select Folder" : (selection.action == .webReady ? "Convert to WebP" : selection.action.rawValue)
        let destination = selection.temporary ? "temporary storage" : selection.directory?.path ?? "the original folder"
        dialog.message = folder ? "Save separate copies in this folder."
            : "\(selection.inputs) · \(selection.summary)\nSave to \(destination)"
        // Validate content in the engine, even when a file has the wrong extension.
        if !folder { dialog.allowedContentTypes = [.data] }
        dialog.allowsMultipleSelection = !folder
        dialog.canChooseDirectories = folder
        dialog.canChooseFiles = !folder
        dialog.canCreateDirectories = folder
        dialog.resolvesAliases = false
        // Only a deliberate chooser request should activate the app.
        let wasVisible = panel.isVisible
        panel.presentingDialog = true
        panel.hidePanel()
        NSApp.activate()
        dialog.begin { [weak self] response in
            guard let self, !stopping else { return }
            chooser = nil
            panel.presentingDialog = false
            if response == .OK {
                let urls = dialog.urls
                if folder {
                    model.settings.temporary = false
                    model.settings.directory = urls.first
                    panel.reveal(keyboard: true)
                } else {
                    let silent = model.preferences.presentation == .silent
                    if !silent { panel.reveal(keyboard: true) }
                    Task {
                        await self.model.submit(urls, dropped: false, selection: selection)
                        if silent && self.model.notice != nil { self.panel.reveal(keyboard: true) }
                    }
                }
            } else if wasVisible {
                panel.reveal(keyboard: true)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !stopping else { return .terminateLater }
        stopping = true
        dragMonitor.stop()
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        shortcut.stop()
        chooser?.cancel(nil)
        chooser = nil
        panel.hidePanel()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        Task {
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
