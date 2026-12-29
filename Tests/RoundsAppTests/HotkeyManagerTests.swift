import Carbon
import Foundation
import Testing
@testable import Rounds

/// Keys that no app uses: a test registers them on this Mac for a moment.
private func shortcut(_ key: Int) -> Shortcut { Shortcut(keyCode: UInt32(key), modifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey), key: "F") }

@MainActor private func withHotkeys(_ body: (HotkeyManager, HotkeyManager, UserDefaults) throws -> Void) rethrows {
    let name = FileManager.default.temporaryDirectory.appending(path: "rounds-test-\(UUID())").path
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let first = HotkeyManager(id: 101, key: "first", standard: shortcut(kVK_F18), defaults: defaults)
    let second = HotkeyManager(id: 102, key: "second", standard: shortcut(kVK_F19), defaults: defaults)
    defer { (first.isOn, second.isOn) = (false, false) }
    try body(first, second, defaults)
}

@MainActor @Test func twoHotkeysDoNotTakeTheSameShortcut() {
    withHotkeys { first, second, _ in
        for on in [false, true] {
            (first.isOn, second.isOn) = (on, on)
            var same = shortcut(kVK_F18)
            same.key = "another display text"
            #expect(!second.register(same))
            #expect(second.current == shortcut(kVK_F19))
            #expect(first.register(shortcut(kVK_F18)))
        }
        #expect(second.register(shortcut(kVK_F17)))
        #expect(first.register(shortcut(kVK_F19)))
    }
}

@MainActor @Test func aHotkeyKeepsItsShortcutWhileItIsOffAndAfterARestart() {
    withHotkeys { first, _, defaults in
        first.isOn = true
        first.isOn = false
        #expect(first.current == shortcut(kVK_F18))
        #expect(first.register(shortcut(kVK_F16)))
        first.isOn = true
        #expect(first.current == shortcut(kVK_F16))
        first.isOn = false
        #expect(HotkeyManager(id: 101, key: "first", standard: shortcut(kVK_F18), defaults: defaults).current == shortcut(kVK_F16))
        first.register(nil)
        #expect(HotkeyManager(id: 101, key: "first", standard: shortcut(kVK_F18), defaults: defaults).current == nil)
    }
}

/// A press goes to the application's event target as Carbon sends it; no key is sent.
@MainActor @Test func aPressReachesOnlyItsOwnHotkey() {
    withHotkeys { first, second, _ in
        var pressed: [String] = []
        first.onPress = { pressed.append("first") }
        second.onPress = { pressed.append("second") }
        for id in [102, 101] as [UInt32] {
            var event: EventRef?
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, EventAttributes(kEventAttributeNone), &event)
            var hotkey = EventHotKeyID(signature: 0, id: id)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &hotkey)
            SendEventToEventTarget(event, GetApplicationEventTarget())
            ReleaseEvent(event)
        }
        #expect(pressed == ["second", "first"])
    }
}

/// macOS refuses the keys of a hotkey that this process already has.
@MainActor @Test func aHotkeyHasItsKeysOnlyWhileItIsOn() {
    func isFree(_ s: Shortcut) -> Bool {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(s.keyCode, s.modifiers, EventHotKeyID(signature: 0, id: 103), GetApplicationEventTarget(), 0, &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status == noErr
    }
    withHotkeys { first, _, _ in
        #expect(isFree(shortcut(kVK_F18)))
        first.isOn = true
        #expect(!isFree(shortcut(kVK_F18)))
        first.register(shortcut(kVK_F16))
        #expect(isFree(shortcut(kVK_F18)) && !isFree(shortcut(kVK_F16)))
        first.isOn = false
        #expect(isFree(shortcut(kVK_F16)))
    }
}
