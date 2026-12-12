import AppKit
import Carbon.HIToolbox

/// A recorded global keyboard shortcut.
struct Hotkey: Codable, Equatable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let display: String

    /// Builds a hotkey from a keyDown event, or nil if the combination is not
    /// suitable (a bare letter with no real modifier, for example).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isFunctionKey = Self.functionKeyNames[event.keyCode] != nil
        let hasRealModifier = !flags.intersection([.command, .option, .control]).isEmpty
        guard hasRealModifier || isFunctionKey else { return nil }

        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }

        keyCode = UInt32(event.keyCode)
        carbonModifiers = carbon

        var symbols = ""
        if flags.contains(.control) { symbols += "⌃" }
        if flags.contains(.option) { symbols += "⌥" }
        if flags.contains(.shift) { symbols += "⇧" }
        if flags.contains(.command) { symbols += "⌘" }
        display = symbols + Self.keyName(for: event)
    }

    private static func keyName(for event: NSEvent) -> String {
        if let special = specialKeyNames[event.keyCode] ?? functionKeyNames[event.keyCode] {
            return special
        }
        return event.charactersIgnoringModifiers?.uppercased() ?? "?"
    }

    private static let specialKeyNames: [UInt16: String] = [
        UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥", UInt16(kVK_Space): "Space",
        UInt16(kVK_ForwardDelete): "⌦", UInt16(kVK_LeftArrow): "←",
        UInt16(kVK_RightArrow): "→", UInt16(kVK_DownArrow): "↓", UInt16(kVK_UpArrow): "↑",
        UInt16(kVK_Home): "↖", UInt16(kVK_End): "↘", UInt16(kVK_PageUp): "⇞",
        UInt16(kVK_PageDown): "⇟"
    ]

    private static let functionKeyNames: [UInt16: String] = [
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3",
        UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6",
        UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9",
        UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12"
    ]
}

extension Hotkey {
    init(keyCode: UInt32, carbonModifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
    }

    /// ⌃⌘G — the sibling of Hoot's ⌃⌘H and Aux's ⌃⌘A.
    static let defaultSummon = Hotkey(keyCode: UInt32(kVK_ANSI_G),
                                      carbonModifiers: UInt32(cmdKey | controlKey),
                                      display: "⌃⌘G")
}

enum HotkeyID {
    static let summon: UInt32 = 1
}

/// Persists the summon shortcut and keeps its system registration in sync.
/// Unlike its siblings, Zing ships with a default already set: the app is
/// useless without one. Removing it in Settings is remembered.
final class HotkeyStore: ObservableObject {
    static let shared = HotkeyStore()

    private static let key = "summonShortcut"
    private static let clearedKey = "summonShortcutCleared"
    private let defaults = AppEnvironment.current.defaults

    @Published var summon: Hotkey? {
        didSet { persist() }
    }

    private init() {
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Hotkey.self, from: data) {
            summon = saved
        } else if defaults.bool(forKey: Self.clearedKey) {
            summon = nil
        } else {
            summon = .defaultSummon
        }
        HotkeyCenter.shared.register(summon, id: HotkeyID.summon)
    }

    private func persist() {
        if let summon, let data = try? JSONEncoder().encode(summon) {
            defaults.set(data, forKey: Self.key)
            defaults.removeObject(forKey: Self.clearedKey)
        } else {
            defaults.removeObject(forKey: Self.key)
            defaults.set(true, forKey: Self.clearedKey)
        }
        HotkeyCenter.shared.register(summon, id: HotkeyID.summon)
    }
}

/// Registers shortcuts system-wide via Carbon. RegisterEventHotKey needs no
/// accessibility permission and has been stable since time immemorial.
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    var handlers: [UInt32: () -> Void] = [:]

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var eventHandlerRef: EventHandlerRef?

    private init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return noErr }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            center.handlers[hotKeyID.id]?()
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandlerRef)
    }

    func register(_ hotkey: Hotkey?, id: UInt32) {
        if let ref = refs[id] {
            UnregisterEventHotKey(ref)
            refs[id] = nil
        }
        guard let hotkey else { return }
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x5A49_4E47), id: id) // 'ZING'
        RegisterEventHotKey(hotkey.keyCode, hotkey.carbonModifiers, hotKeyID,
                            GetApplicationEventTarget(), 0, &ref)
        refs[id] = ref
    }
}
