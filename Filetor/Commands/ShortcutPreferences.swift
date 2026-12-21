import AppKit
import Carbon
import SwiftUI

struct ShortcutAssignment: Codable, Equatable {
    let key: String
    let modifiers: Int
    let scope: CommandShortcut.Scope
    let showsInMenu: Bool

    init(_ shortcut: CommandShortcut) {
        key = shortcut.keyString.lowercased()
        modifiers = shortcut.modifiers.rawValue
        scope = shortcut.scope
        showsInMenu = shortcut.showsInMenu
    }

    var shortcut: CommandShortcut? {
        guard key.count == 1, let character = key.first else { return nil }
        let equivalent = KeyEquivalent(character)
        let keyCodes = CommandShortcut.specialKeys.first { $0.key.character == character }?.codes ?? []
        return CommandShortcut(equivalent, SwiftUI.EventModifiers(rawValue: modifiers),
                               scope: scope, keyCodes: keyCodes, showsInMenu: showsInMenu)
    }

    func hasSameKeys(as other: Self) -> Bool { key == other.key && modifiers == other.modifiers }
}

@Observable
final class ShortcutPreferences {
    static let shared = ShortcutPreferences(defaults: .standard)
    static let limit = 3

    private let defaults: UserDefaults
    private let storageKey = "commands.shortcuts.v1"
    private(set) var overrides: [String: [ShortcutAssignment]] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([String: [ShortcutAssignment]].self, from: data) {
            overrides = saved
        }
    }

    func assignments(for command: AppCommand) -> [ShortcutAssignment] {
        overrides[command.id] ?? command.shortcuts.map { ShortcutAssignment($0) }
    }

    func bindings(for command: AppCommand) -> [CommandShortcut] {
        guard let custom = overrides[command.id], command.canEditShortcuts else { return command.shortcuts }
        return custom.compactMap { assignment in
            command.shortcuts.first { ShortcutAssignment($0) == assignment } ?? assignment.shortcut
        }
    }

    func set(_ assignments: [ShortcutAssignment], for command: AppCommand) {
        guard command.canEditShortcuts, assignments.count <= Self.limit else { return }
        let original = command.shortcuts.map { ShortcutAssignment($0) }
        if assignments == original {
            overrides.removeValue(forKey: command.id)
        } else {
            overrides[command.id] = assignments
        }
        save()
    }

    func restoreAll() {
        overrides.removeAll()
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(overrides), forKey: storageKey)
    }

    /// Application shortcuts overlap all focused views. Pane navigation also applies in the Network table.
    func conflict(for candidate: ShortcutAssignment, event: NSEvent? = nil, among commands: [AppCommand],
                  excluding command: AppCommand, replacing index: Int?) -> AppCommand? {
        for other in commands {
            for (position, binding) in bindings(for: other).enumerated() {
                if other.id == command.id && position == index { continue }
                let assignment = ShortcutAssignment(binding)
                guard assignment.hasSameKeys(as: candidate) || event.map(binding.matches) == true else { continue }
                let a = candidate.scope
                let b = assignment.scope
                if other.id == command.id || a == b || [.menu, .window, .system].contains(a) || [.menu, .window, .system].contains(b) {
                    return other
                }
                if [.pane, .network].contains(a), [.pane, .network].contains(b),
                   (command.isPaneFocusCommand || other.isPaneFocusCommand) { return other }
            }
        }
        return nil
    }
}

extension CommandShortcut {
    fileprivate static let specialKeys: [(key: KeyEquivalent, codes: [UInt16])] = [
        (.return, [36, 76]), (.tab, [48]), (.delete, [51]), (.escape, [53]), (.deleteForward, [117]),
        (.leftArrow, [123]), (.rightArrow, [124]), (.downArrow, [125]), (.upArrow, [126])
    ]

    init?(recording event: NSEvent, scope: Scope, showsInMenu: Bool, allowsBareBackspaceInPane: Bool = false) {
        var modifiers: SwiftUI.EventModifiers = []
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }

        let key: KeyEquivalent
        let special = Self.specialKeys.first { $0.codes.contains(event.keyCode) }
        if let special {
            key = special.key
        } else {
            guard let character = ShortcutRecordingLayout.character(for: event) else { return nil }
            key = KeyEquivalent(character)
        }
        let isPaneBackspace = allowsBareBackspaceInPane && modifiers.isEmpty && key.character == KeyEquivalent.delete.character
        self.init(key, modifiers, scope: isPaneBackspace ? .pane : scope,
                  keyCodes: special?.codes ?? [], showsInMenu: showsInMenu && !isPaneBackspace)
    }

    var canRecord: Bool {
        let chord = ShortcutAssignment(self)
        let command = modifiers.contains(.command)
        let primary = command || modifiers.contains(.control)
        let value = chord.key.unicodeScalars.first?.value ?? 0
        if (0xF704...0xF726).contains(value) { return true }
        let hasFocusedScope = [Scope.pane, .dropStack, .network].contains(scope)
        if key.character == KeyEquivalent.escape.character { return false }
        if key.character == KeyEquivalent.tab.character {
            return hasFocusedScope && !command
        }
        if command && ["q", "h", "m", "n", "x", "c", "v", "a"].contains(chord.key),
           !modifiers.contains(.control), !modifiers.contains(.shift) { return false }
        if primary { return true }
        return hasFocusedScope && [KeyEquivalent.return, .delete, .deleteForward, .space].contains { $0.character == key.character }
    }
}

private enum ShortcutRecordingLayout {
    private static let englishLayout: Data? = {
        let query = [kTISPropertyInputSourceID as String: "com.apple.keylayout.US"]
        guard let sources = TISCreateInputSourceList(query as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource],
              let source = sources.first,
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
    }()

    static func character(for event: NSEvent) -> Character? {
        let original = event.charactersIgnoringModifiers ?? ""
        if original.count == 1, let scalar = original.unicodeScalars.first,
           (0xF700...0xF8FF).contains(scalar.value) { return original.first }

        let normalized = englishCharacter(keyCode: event.keyCode, shifted: event.modifierFlags.contains(.shift))
            ?? (original.unicodeScalars.allSatisfy(\.isASCII) ? original : "")
        let lowercase = normalized.lowercased()
        return lowercase.count == 1 ? lowercase.first : nil
    }

    private static func englishCharacter(keyCode: UInt16, shifted: Bool) -> String? {
        // Use the physical key and Shift. Option and the other modifiers are stored separately.
        englishLayout?.withUnsafeBytes { bytes -> String? in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            let modifiers = shifted ? UInt32(shiftKey) >> 8 : 0
            var deadKeyState: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                                        characters.count, &length, &characters)
            guard status == noErr, length == 1, (0x20...0x7E).contains(characters[0]) else { return nil }
            return String(decoding: characters.prefix(length), as: UTF16.self)
        }
    }
}
