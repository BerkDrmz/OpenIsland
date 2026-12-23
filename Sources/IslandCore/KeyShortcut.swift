import Foundation

/// Kaydedilebilir klavye kısayolu. `keyCode` fiziksel tuştur; değiştirici bitleri Carbon'un `RegisterEventHotKey`
/// bitleriyle aynıdır, böylece dönüştürme gerekmez.
public struct KeyShortcut: Codable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 0x0100)
        public static let shift = Modifiers(rawValue: 0x0200)
        public static let option = Modifiers(rawValue: 0x0800)
        public static let control = Modifiers(rawValue: 0x1000)
        public static let all: Modifiers = [.command, .shift, .option, .control]

        /// Apple'ın menülerdeki sırası: ⌃⌥⇧⌘.
        public var symbols: String {
            (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
        }
    }

    public var keyCode: UInt32
    public var modifiers: Modifiers

    public init(keyCode: UInt32, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(.all)
    }

    /// ⌃⌥⌘I
    public static let defaultToggle = KeyShortcut(keyCode: 34, modifiers: [.command, .option, .control])

    /// F1–F20: tek başına da kısayol olabilir.
    private static let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]

    /// Yazı yazmayı bozmayan bileşim: ⌘, ⌥ ya da ⌃ içerir; yalnız ⇧ yetmez.
    public var isAllowed: Bool {
        Self.functionKeys.contains(keyCode) || !modifiers.isDisjoint(with: [.command, .option, .control])
    }

    /// Yazdırılamayan tuşların adları; harf ve rakamlar klavye düzeninden okunur.
    public static func specialKeyName(_ keyCode: UInt32) -> String? {
        switch keyCode {
        case 36: "↩"
        case 48: "⇥"
        case 49: "Boşluk"
        case 51: "⌫"
        case 53: "⎋"
        case 76: "⌅"
        case 117: "⌦"
        case 115: "↖"
        case 119: "↘"
        case 116: "⇞"
        case 121: "⇟"
        case 123: "←"
        case 124: "→"
        case 125: "↓"
        case 126: "↑"
        case 122: "F1"
        case 120: "F2"
        case 99: "F3"
        case 118: "F4"
        case 96: "F5"
        case 97: "F6"
        case 98: "F7"
        case 100: "F8"
        case 101: "F9"
        case 109: "F10"
        case 103: "F11"
        case 111: "F12"
        case 105: "F13"
        case 107: "F14"
        case 113: "F15"
        case 106: "F16"
        case 64: "F17"
        case 79: "F18"
        case 80: "F19"
        case 90: "F20"
        default: nil
        }
    }
}

/// Kısayolun yaptığı iş: adayı aç/kapat ya da doğrudan bir sekmeyi aç.
public enum ShortcutAction: Hashable, Sendable {
    case toggle
    case tab(ExpandedTab)

    public var key: String {
        switch self {
        case .toggle: "toggle"
        case .tab(let tab): "tab.\(tab.rawValue)"
        }
    }

    public static let all: [ShortcutAction] = [.toggle] + IslandLayoutEngine.TabStrip.order.map(ShortcutAction.tab)

    public init?(key: String) {
        guard let action = Self.all.first(where: { $0.key == key }) else { return nil }
        self = action
    }
}
