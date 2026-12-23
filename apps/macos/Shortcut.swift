import AppKit
import Carbon.HIToolbox

/// Accessed on the application event target, including registration and teardown.
@MainActor
private enum CarbonHotKey {
    private static let signature: OSType = 0x504C494D // PLIM
    private static var nextID: UInt32 = 0
    private static var handler: EventHandlerRef?
    private static var actions: [UInt32: @MainActor () -> Void] = [:]

    static func register(
        key: UInt32,
        modifiers: UInt32,
        action: @escaping @MainActor () -> Void
    ) -> (@MainActor () -> Void)? {
        nextID &+= 1
        let id = nextID
        let identifier = EventHotKeyID(signature: signature, id: id)
        var ref: EventHotKeyRef?
        // The default nonexclusive mode can succeed for an unavailable shortcut.
        guard RegisterEventHotKey(
            key, modifiers, identifier, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref
        ) == noErr, let ref else { return nil }

        if handler == nil {
            var type = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
            )
            let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                let result = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key
                )
                guard result == noErr else { return OSStatus(eventNotHandledErr) }
                let signature = key.signature
                let id = key.id
                return MainActor.assumeIsolated {
                    guard signature == CarbonHotKey.signature, let action = CarbonHotKey.actions[id] else {
                        return OSStatus(eventNotHandledErr)
                    }
                    action()
                    return noErr
                }
            }, 1, &type, nil, &handler)
            guard result == noErr else {
                UnregisterEventHotKey(ref)
                return nil
            }
        }

        // Dispatch by ID so an event queued before a remap cannot reveal a new panel.
        actions[id] = action
        return {
            guard actions.removeValue(forKey: id) != nil else { return }
            UnregisterEventHotKey(ref)
            if actions.isEmpty, let installed = handler {
                RemoveEventHandler(installed)
                handler = nil
            }
        }
    }
}

@MainActor
final class ShortcutController: NSObject {
    typealias Register = @MainActor (
        UInt32, UInt32, @escaping @MainActor () -> Void
    ) -> (@MainActor () -> Void)?

    private enum Choice: String, CaseIterable {
        case controlOptionW, controlOptionP, controlOptionD, commandOptionShiftW, off

        var name: String {
            switch self {
            case .controlOptionW: "⌃⌥W"
            case .controlOptionP: "⌃⌥P"
            case .controlOptionD: "⌃⌥D"
            case .commandOptionShiftW: "⌥⇧⌘W"
            case .off: "Off"
            }
        }

        var key: Int? {
            switch self {
            case .controlOptionW, .commandOptionShiftW: kVK_ANSI_W
            case .controlOptionP: kVK_ANSI_P
            case .controlOptionD: kVK_ANSI_D
            case .off: nil
            }
        }

        var modifiers: UInt32 {
            self == .commandOptionShiftW
                ? UInt32(cmdKey | optionKey | shiftKey)
                : UInt32(controlKey | optionKey)
        }
    }

    private static let preferenceKey = "dropzoneShortcut"
    private let preferences: UserDefaults
    private let register: Register
    private let onReveal: @MainActor () -> Void
    private var unregister: (@MainActor () -> Void)?
    private var choice: Choice
    private var running = false
    private var generation: UInt64 = 0
    let menu = NSMenu(title: "Shortcut")
    private(set) var conflict = false
    var displayName: String { choice.name }
    var shortcutNames: [String] { Choice.allCases.map(\.name) }
    var onChange: (@MainActor () -> Void)?

    convenience init(onReveal: @escaping @MainActor () -> Void) {
        self.init(preferences: .standard, register: CarbonHotKey.register, onReveal: onReveal)
    }

    init(preferences: UserDefaults, register: @escaping Register, onReveal: @escaping @MainActor () -> Void) {
        self.preferences = preferences
        self.register = register
        self.onReveal = onReveal
        choice = preferences.string(forKey: Self.preferenceKey).flatMap(Choice.init(rawValue:)) ?? .controlOptionW
        super.init()
        menu.autoenablesItems = false
        updateMenu()
    }

    func start() {
        guard !running else { return }
        running = true
        apply()
    }

    func stop() {
        guard running else { return }
        running = false
        apply()
    }

    isolated deinit { unregister?() }

    private func apply() {
        generation &+= 1
        unregister?()
        unregister = nil
        conflict = false
        if running, let key = choice.key {
            let version = generation
            unregister = register(UInt32(key), choice.modifiers) { [weak self] in
                guard let self, self.running, self.generation == version, self.unregister != nil else { return }
                self.onReveal()
            }
            conflict = unregister == nil
        }
        updateMenu()
        onChange?()
    }

    private func updateMenu() {
        menu.removeAllItems()
        if conflict {
            menu.addItem(withTitle: "Shortcut unavailable", action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(withTitle: "Retry Shortcut", action: #selector(retry), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        for option in Choice.allCases {
            if option == .off { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: option.name, action: #selector(select(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = choice == option ? .on : .off
        }
    }

    @objc private func select(_ sender: NSMenuItem) {
        selectShortcut(sender.title)
    }

    func selectShortcut(_ name: String) {
        guard running, let option = Choice.allCases.first(where: { $0.name == name }) else { return }
        choice = option
        preferences.set(option.rawValue, forKey: Self.preferenceKey)
        apply()
    }

    @objc private func retry() { retryShortcut() }

    func retryShortcut() {
        guard running, conflict else { return }
        apply()
    }
}
