import Carbon.HIToolbox
import Foundation

/// macOS's own keyboard shortcuts (System Settings > Keyboard > Shortcuts),
/// read from com.apple.symbolichotkeys. Read only: Multitool never writes there.
/// `RegisterEventHotKey` succeeds even when macOS keeps the combination, so this
/// is the only way to warn that a screenshot shortcut won't reach Multitool.
enum SystemShortcuts {
    /// True when macOS still owns this combination (com.apple.symbolichotkeys).
    static func isHeldByMacOS(_ combo: KeyCombo) -> Bool {
        let wanted = cocoaModifiers(combo.modifiers)
        return entries().contains { $0.enabled && $0.keyCode == Int(combo.keyCode) && $0.modifiers & modifierMask == wanted }
    }

    private struct Entry {
        var enabled: Bool
        var keyCode: Int
        var modifiers: Int
    }

    /// The screenshot shortcuts as macOS ships them, for entries missing from the
    /// file (never changed by the user): 28 ⇧⌘3, 30 ⇧⌘4, 184 ⇧⌘5.
    private static let factoryDefaults: [String: Entry] = [
        "28": Entry(enabled: true, keyCode: 20, modifiers: 0x120000),
        "30": Entry(enabled: true, keyCode: 21, modifiers: 0x120000),
        "184": Entry(enabled: true, keyCode: 23, modifiers: 0x120000),
    ]

    /// ⌘ ⇧ ⌥ ⌃ in the file's `NSEvent` encoding.
    private static let modifierMask = 0x100000 | 0x20000 | 0x80000 | 0x40000

    private static func entries() -> [Entry] {
        var result = factoryDefaults
        let stored = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
                                               "com.apple.symbolichotkeys" as CFString) as? [String: Any] ?? [:]
        for (id, raw) in stored {
            guard let entry = raw as? [String: Any] else { continue }
            let enabled = (entry["enabled"] as? NSNumber)?.boolValue ?? false
            let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [NSNumber] ?? []
            guard parameters.count >= 3 else {
                // Only the switch is stored: the combination is still the default one.
                result[id]?.enabled = enabled
                continue
            }
            result[id] = Entry(enabled: enabled, keyCode: parameters[1].intValue, modifiers: parameters[2].intValue)
        }
        return Array(result.values)
    }

    /// `KeyCombo` stores Carbon flags, the file `NSEvent` ones.
    private static func cocoaModifiers(_ carbon: UInt32) -> Int {
        var flags = 0
        if carbon & UInt32(cmdKey) != 0 { flags |= 0x100000 }
        if carbon & UInt32(shiftKey) != 0 { flags |= 0x20000 }
        if carbon & UInt32(optionKey) != 0 { flags |= 0x80000 }
        if carbon & UInt32(controlKey) != 0 { flags |= 0x40000 }
        return flags
    }
}
