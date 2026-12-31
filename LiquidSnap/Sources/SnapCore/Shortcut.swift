import Foundation

/// What opens things where the pointer is.
public enum Shortcut: Codable, Equatable, Hashable, Sendable {
    public enum Modifier: String, Codable, CaseIterable, Sendable { case option, control, command }
    case doubleTap(Modifier)
    /// A key with modifiers, in Carbon's numbers, and how to write it.
    case keys(code: UInt32, modifiers: UInt32, label: String)

    public static let command: UInt32 = 256, shift: UInt32 = 512, option: UInt32 = 2048, control: UInt32 = 4096

    /// Nil unless ⌘, ⌥ or ⌃ is held, so plain typing never triggers it.
    public static func recorded(code: UInt32, modifiers: UInt32, key: String) -> Shortcut? {
        guard modifiers & (command | option | control) != 0, !key.isEmpty else { return nil }
        let marks = [(control, "⌃"), (option, "⌥"), (shift, "⇧"), (command, "⌘")].filter { modifiers & $0.0 != 0 }.map(\.1).joined()
        return .keys(code: code, modifiers: modifiers, label: marks + key.uppercased())
    }
}
