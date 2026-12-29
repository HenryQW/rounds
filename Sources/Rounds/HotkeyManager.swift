import AppKit
import Carbon
import Observation

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon mask: cmdKey, optionKey, controlKey, shiftKey
    var key: String         // display text of the key, captured when recorded

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + key
    }
}

/// One global hotkey through Carbon `RegisterEventHotKey` (needs no Accessibility permission).
@MainActor @Observable
final class HotkeyManager {
    static let shared = HotkeyManager(id: 1, key: "shortcut", standard: Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | cmdKey), key: "Space"))
    /// On only while Dark Screens needs it (`DarkScreens.tick`).
    static let darkScreens = HotkeyManager(id: 2, key: "darkScreensShortcut", standard: Shortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | optionKey | cmdKey), key: "D"))
    /// By hotkey id: a press has only the id.
    private static var managers: [UInt32: HotkeyManager] = [:]

    @ObservationIgnored var onPress: () -> Void = {}
    private var chosen: Shortcut?
    private var ref: EventHotKeyRef?
    @ObservationIgnored private let id: UInt32
    @ObservationIgnored private let key: String
    @ObservationIgnored private let defaults: UserDefaults

    /// Off, with the saved shortcut: no key means `standard`; a stored `null` means none.
    init(id: UInt32, key: String, standard: Shortcut, defaults: UserDefaults = appDefaults) {
        (self.id, self.key, self.defaults) = (id, key, defaults)
        if let data = defaults.data(forKey: key) {
            chosen = try? JSONDecoder().decode(Shortcut?.self, from: data)
        } else {
            chosen = standard
        }
        if Self.managers.isEmpty { Self.installHandler() }
        Self.managers[id] = self
    }

    /// The chosen shortcut; nil also while it is on and macOS refuses it.
    var current: Shortcut? { isOn && ref == nil ? nil : chosen }

    /// Off keeps the chosen shortcut, and other apps get its keys. Each set to on tries again when macOS refused it.
    var isOn = false {
        didSet {
            if !isOn { unregister() } else if ref == nil { registerCarbon() }
        }
    }

    /// Saves and uses `s` (nil clears). On failure keeps the old shortcut and returns false.
    @discardableResult
    func register(_ s: Shortcut?) -> Bool {
        // macOS refuses a shortcut twice only while both are on.
        if let s, Self.managers.values.contains(where: { $0 !== self && $0.chosen?.keyCode == s.keyCode && $0.chosen?.modifiers == s.modifiers }) { return false }
        let old = chosen
        unregister()
        chosen = s
        if isOn, s != nil, !registerCarbon() {
            chosen = old
            registerCarbon()
            return false
        }
        defaults.set(try? JSONEncoder().encode(s), forKey: key)
        return true
    }

    @discardableResult private func registerCarbon() -> Bool {
        guard let chosen else { return false }
        var newRef: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4145_4347), id: id)  // "AECG"
        guard RegisterEventHotKey(chosen.keyCode, chosen.modifiers, id, GetApplicationEventTarget(), 0, &newRef) == noErr else { return false }
        ref = newRef
        return true
    }

    private func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if ref != nil { ref = nil }
    }

    private static func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return status }
            MainActor.assumeIsolated { HotkeyManager.managers[id.id]?.onPress() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
