import AppKit
import Carbon.HIToolbox

@main
struct ShortcutTests {
    @MainActor
    private final class Registrations {
        var unavailable = true
        var callbacks: [@MainActor () -> Void] = []
        var keys: [UInt32] = []
        var masks: [UInt32] = []
        var releases = 0

        func register(
            key: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void
        ) -> (@MainActor () -> Void)? {
            keys.append(key)
            masks.append(modifiers)
            callbacks.append(action)
            guard !unavailable else { return nil }
            return { self.releases += 1 }
        }
    }

    @MainActor
    static func main() {
        _ = NSApplication.shared
        let suite = "org.plims.tests.shortcuts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let registrations = Registrations()
        var reveals = 0
        var changes = 0
        let controller = ShortcutController(preferences: defaults, register: registrations.register) {
            reveals += 1
        }
        func choose(_ title: String) {
            let index = controller.menu.indexOfItem(withTitle: title)
            precondition(index >= 0)
            controller.menu.performActionForItem(at: index)
        }
        controller.onChange = { changes += 1 }
        controller.start()
        controller.start()
        precondition(changes == 1 && controller.conflict)
        precondition(registrations.keys == [UInt32(kVK_ANSI_W)])
        precondition(registrations.masks == [UInt32(controlKey | optionKey)])
        precondition(controller.menu.item(withTitle: "Shortcut unavailable")?.isEnabled == false)
        precondition(controller.menu.item(withTitle: "⌃⌥W")?.state == .on)
        registrations.callbacks[0]()
        precondition(reveals == 0)
        registrations.unavailable = false
        choose("Retry Shortcut")
        precondition(!controller.conflict && changes == 2)
        precondition(controller.menu.item(withTitle: "Retry Shortcut") == nil)
        registrations.callbacks[1]()
        precondition(reveals == 1)
        choose("⌃⌥P")
        precondition(changes == 3 && controller.displayName == "⌃⌥P")
        precondition(registrations.keys.last == UInt32(kVK_ANSI_P) && registrations.releases == 1)
        registrations.callbacks[1]()
        registrations.callbacks[2]()
        precondition(reveals == 2)
        controller.stop()
        controller.stop()
        registrations.callbacks[2]()
        precondition(reveals == 2 && registrations.releases == 2)
        precondition(changes == 4 && !controller.conflict)

        var next: ShortcutController? = ShortcutController(
            preferences: defaults, register: registrations.register, onReveal: { reveals += 1 }
        )
        precondition(next?.displayName == "⌃⌥P")
        next?.start()
        precondition(registrations.keys.last == UInt32(kVK_ANSI_P))
        next = nil
        registrations.callbacks[3]()
        precondition(reveals == 2 && registrations.releases == 3)

        controller.start()
        registrations.unavailable = true
        choose("⌥⇧⌘W")
        precondition(controller.conflict && registrations.releases == 4)
        precondition(registrations.masks.last == UInt32(cmdKey | optionKey | shiftKey))
        choose("Off")
        precondition(controller.displayName == "Off" && !controller.conflict)
        controller.stop()
        for callback in registrations.callbacks { callback() }
        precondition(reveals == 2 && registrations.keys.count == 6)
        let disabled = ShortcutController(preferences: defaults, register: registrations.register) {}
        disabled.start()
        precondition(disabled.displayName == "Off" && !disabled.conflict && registrations.keys.count == 6)
        disabled.stop()
        print("PASS shortcut conflict, retry, remap, persistence, off and stale event teardown")
    }
}
