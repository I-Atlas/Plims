import AppKit
import Combine

/// Observe mouse gestures, never keystrokes or the general pasteboard. Poll
/// modifier state only during a held drag so stationary Option presses work.
@MainActor
final class DragMonitor {
    private let preferences: Preferences
    private weak var panel: DropPanel?
    private var monitor: Any?
    private var tracking: Task<Void, Never>?
    private var subscription: AnyCancellable?
    private let board = NSPasteboard(name: .drag)
    private var revision = 0
    private var source: String?
    private var supported = false
    private var targeted = false

    init(panel: DropPanel, preferences: Preferences) {
        self.panel = panel
        self.preferences = preferences
    }

    func start() {
        subscription = preferences.$revealMode.sink { [weak self] mode in
            self?.setEnabled(mode != .manual)
        }
    }

    func stop() {
        subscription = nil
        setEnabled(false)
    }

    private func setEnabled(_ enabled: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        end()
        guard enabled else { return }
        revision = board.changeCount
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            self?.observe(event.type)
        }
    }

    private func observe(_ event: NSEvent.EventType) {
        switch event {
        case .leftMouseDown:
            end()
            source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            // Finder can take over the mouse tracking loop as soon as its
            // drag session starts. Arm the check before that handoff.
            trackGesture()
        case .leftMouseDragged where tracking == nil:
            if source == nil { source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
            trackGesture()
        case .leftMouseUp where tracking == nil:
            end()
        default: break
        }
    }

    private func trackGesture() {
        tracking = Task { [weak self] in
            while !Task.isCancelled && NSEvent.pressedMouseButtons & 1 != 0 {
                self?.update()
                try? await Task.sleep(for: .milliseconds(50))
            }
            // Give performDragOperation the first chance to consume the drag.
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled { self?.end() }
        }
    }

    static func shouldReveal(mode: RevealMode, flags: NSEvent.ModifierFlags, modifier: DropModifier,
                             source: String?, exclusions: Set<String>, supported: Bool) -> Bool {
        guard supported, mode != .manual, source.map({ !exclusions.contains($0) }) ?? true else { return false }
        return mode == .automatic || (modifier != .off && flags.contains(modifier.flags))
    }

    static func supports(_ urls: [URL], codecs: [DesktopCodec]) -> Bool {
        var extensions = Set(codecs.filter(\.read).map(\.fileExtension))
        if extensions.contains("jpg") { extensions.insert("jpeg") }
        return urls.contains {
            $0.isFileURL && ["", "localhost"].contains($0.host ?? "") &&
            ($0.hasDirectoryPath || VideoOptions.matches($0.path) || extensions.contains($0.pathExtension.lowercased()))
        }
    }

    private func update() {
        guard let panel, !panel.busy else { return }
        if revision != board.changeCount {
            revision = board.changeCount
            let urls = DropReceiver.files(on: board)
            supported = Self.supports(urls, codecs: preferences.imageOptions.codecs)
        }
        let flags = NSEvent.modifierFlags
        let enabled = Self.shouldReveal(mode: preferences.revealMode, flags: flags,
                                        modifier: preferences.revealModifier, source: source,
                                        exclusions: preferences.excludedBundleIDs, supported: supported)
        guard enabled else {
            panel.endPassiveReveal()
            targeted = false
            return
        }
        let atPointer = flags.contains(preferences.revealModifier.flags)
        panel.revealForDrag(atPointer: atPointer, retarget: atPointer && !targeted)
        targeted = atPointer
    }

    private func end() {
        tracking?.cancel()
        tracking = nil
        panel?.endPassiveReveal()
        revision = board.changeCount
        source = nil
        supported = false
        targeted = false
    }
}
