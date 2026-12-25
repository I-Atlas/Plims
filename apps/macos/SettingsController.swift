import AppKit
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SettingsController: NSObject, NSWindowDelegate, ObservableObject {
    let preferences: Preferences
    let shortcut: ShortcutController
    var cleanCache: (@MainActor () async -> String)?
    var paste: () -> Void = {}
    var optimizeOnce: () -> Void = {}
    @Published var pendingFiles: [URL] = []
    @Published var unavailableFolders: [URL] = []
    @Published var clipboardNotice: String?
    @Published var automationNotice: String?
    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible == true }
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginError: String?
    @Published private(set) var exclusionError: String?
    @Published private(set) var clipboardExclusionError: String?

    init(preferences: Preferences, shortcut: ShortcutController) {
        self.preferences = preferences
        self.shortcut = shortcut
    }

    func show() {
        if window == nil {
            let frame = NSRect(x: 0, y: 0, width: 780, height: 565)
            let panel = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
            panel.title = "Plims Settings"
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: SettingsView(preferences: preferences, controller: self))
            panel.setContentSize(frame.size)
            panel.center()
            panel.setFrameAutosaveName("PlimsSettings")
            window = panel
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        loginStatus = SMAppService.mainApp.status
        if loginStatus == .enabled { loginError = nil }
    }

    func shortcutDidChange() {
        objectWillChange.send()
    }

    func reset() {
        preferences.reset()
        if let name = shortcut.shortcutNames.first { shortcut.selectShortcut(name) }
        exclusionError = nil
        clipboardExclusionError = nil
        clipboardNotice = nil
        automationNotice = nil
        pendingFiles = []
        unavailableFolders = []
        if loginRequested { setLogin(false) }
    }

    var loginRequested: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    func setLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            loginError = "macOS couldn’t change this login item. Check Login Items or start Plims manually."
        }
        loginStatus = SMAppService.mainApp.status
    }

    func chooseFolder() {
        guard let window else { return }
        let dialog = NSOpenPanel()
        dialog.title = "Default export folder"
        dialog.prompt = "Choose Folder"
        dialog.directoryURL = preferences.folder
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.canCreateDirectories = true
        dialog.resolvesAliases = false
        dialog.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = dialog.url, url.isFileURL else { return }
            preferences.folder = url
            preferences.outputPolicy = .folder
        }
    }

    func chooseWatchedFolders() {
        guard let window else { return }
        let dialog = NSOpenPanel()
        dialog.title = "Watch local folders"
        dialog.prompt = "Watch"
        dialog.message = "Process new and changed files in these folders and their subfolders. Choose up to \(WatchOptions.folderLimit - preferences.watchOptions.folders.count) more."
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.canCreateDirectories = true
        dialog.allowsMultipleSelection = true
        dialog.resolvesAliases = false
        dialog.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            preferences.watchOptions.addFolders(dialog.urls)
        }
    }

    func chooseExcludedApps(forClipboard: Bool) {
        guard let window else { return }
        let dialog = NSOpenPanel()
        dialog.title = forClipboard ? "Exclude apps from clipboard processing" : "Exclude apps from automatic reveal"
        dialog.prompt = "Exclude"
        dialog.allowedContentTypes = [.applicationBundle]
        dialog.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        dialog.allowsMultipleSelection = true
        dialog.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            let ids = dialog.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
            let error = ids.count == dialog.urls.count ? nil : "Some apps have no readable bundle identifier."
            if forClipboard {
                preferences.clipboardOptions.excludedBundleIDs.formUnion(ids)
                clipboardExclusionError = error
            } else {
                preferences.excludedBundleIDs.formUnion(ids)
                exclusionError = error
            }
        }
    }
}
