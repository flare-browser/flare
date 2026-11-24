import Foundation

/// How long a Quick Window may sit unused before Flare closes it and keeps its page in the Archive.
enum QuickWindowArchiveInterval: String, Codable, CaseIterable, Equatable {
    case off, minutes30, hours1, hours12, hours24

    var seconds: TimeInterval? {
        switch self {
        case .off: return nil
        case .minutes30: return 30 * 60
        case .hours1: return 3600
        case .hours12: return 12 * 3600
        case .hours24: return 24 * 3600
        }
    }

    var displayName: String {
        switch self {
        case .off: return "Never"
        case .minutes30: return "After 30 minutes"
        case .hours1: return "After 1 hour"
        case .hours12: return "After 12 hours"
        case .hours24: return "After 24 hours"
        }
    }

    /// True when a window last used at `lastUsed` is due at `now`.
    func isDue(lastUsed: Date, now: Date) -> Bool {
        guard let seconds else { return false }
        return now.timeIntervalSince(lastUsed) >= seconds
    }
}

/// A system-wide shortcut that opens Quick Window from any app. Key codes and modifier masks are the Carbon hot-key
/// values (kVK_* and cmdKey/optionKey/controlKey/shiftKey), kept as numbers so this file needs no Carbon import.
enum QuickWindowHotKey: Codable, CaseIterable, Hashable {
    case off, optionCommandN, controlOptionSpace, optionSpace, shiftOptionCommandL
    case custom(RecordedHotKey)

    /// Presets stay readable as their original strings. Custom bindings store physical keys separately from labels.
    static let allCases: [Self] = [.off, .optionCommandN, .controlOptionSpace, .optionSpace, .shiftOptionCommandL]
    private static let names = ["off", "optionCommandN", "controlOptionSpace", "optionSpace", "shiftOptionCommandL"]
    private enum CodingKeys: String, CodingKey { case custom }

    init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self), let index = Self.names.firstIndex(of: name) {
            self = Self.allCases[index]; return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self = .custom(try c.decode(RecordedHotKey.self, forKey: .custom))
    }

    func encode(to encoder: Encoder) throws {
        if let index = Self.allCases.firstIndex(of: self) {
            var c = encoder.singleValueContainer(); try c.encode(Self.names[index])
        } else if case .custom(let key) = self {
            var c = encoder.container(keyedBy: CodingKeys.self); try c.encode(key, forKey: .custom)
        }
    }

    static func recorded(_ key: RecordedHotKey) -> Self {
        Self.allCases.first { $0.registration.map { $0.keyCode == key.keyCode && $0.modifiers == key.modifiers } == true } ?? .custom(key)
    }

    var title: String {
        switch self {
        case .off: return "Off"
        case .optionCommandN: return "⌥⌘N"
        case .controlOptionSpace: return "⌃⌥Space"
        case .optionSpace: return "⌥Space"
        case .shiftOptionCommandL: return "⇧⌥⌘L"
        case .custom(let key): return key.title
        }
    }

    static let commandMask: UInt32 = 1 << 8, shiftMask: UInt32 = 1 << 9, optionMask: UInt32 = 1 << 11, controlMask: UInt32 = 1 << 12

    /// (key code, modifiers) to register; nil when off.
    var registration: (keyCode: UInt32, modifiers: UInt32)? {
        switch self {
        case .off: return nil
        case .optionCommandN: return (45, Self.optionMask | Self.commandMask)
        case .controlOptionSpace: return (49, Self.controlMask | Self.optionMask)
        case .optionSpace: return (49, Self.optionMask)
        case .shiftOptionCommandL: return (37, Self.shiftMask | Self.optionMask | Self.commandMask)
        case .custom(let key): return (key.keyCode, key.modifiers)
        }
    }
}


/// A physical macOS keyboard key and Carbon modifier mask. The label is presentation only.
struct RecordedHotKey: Codable, Hashable {
    let keyCode: UInt32
    let modifiers: UInt32
    let label: String
    static let allowedModifiers = QuickWindowHotKey.commandMask | QuickWindowHotKey.optionMask | QuickWindowHotKey.controlMask | QuickWindowHotKey.shiftMask
    // Ordinary, keypad, navigation and F1–F20 keys from HIToolbox. Excludes modifiers, Escape and hardware controls.
    static let allowedKeys: Set<UInt32> = Set(0...50).union([51, 64, 65, 67, 69, 71, 75, 76, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87,
        88, 89, 90, 91, 92, 96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113, 114, 115, 116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126])

    init(keyCode: UInt32, modifiers: UInt32, label: String) throws {
        guard Self.allowedKeys.contains(keyCode) else { throw FailureReason("Choose a letter, number, function or navigation key.") }
        guard modifiers & ~Self.allowedModifiers == 0,
              modifiers & (QuickWindowHotKey.commandMask | QuickWindowHotKey.optionMask | QuickWindowHotKey.controlMask) != 0 else {
            throw FailureReason("Include ⌘, ⌃ or ⌥ so the shortcut does not replace typing.")
        }
        guard !label.isEmpty, label.count <= 24, !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw FailureReason("This key has no usable shortcut label.")
        }
        self.keyCode = keyCode; self.modifiers = modifiers; self.label = label
    }

    private enum CodingKeys: String, CodingKey { case keyCode, modifiers, label }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(keyCode: c.decode(UInt32.self, forKey: .keyCode), modifiers: c.decode(UInt32.self, forKey: .modifiers), label: c.decode(String.self, forKey: .label))
    }

    var title: String {
        (modifiers & QuickWindowHotKey.controlMask != 0 ? "⌃" : "") +
        (modifiers & QuickWindowHotKey.optionMask != 0 ? "⌥" : "") +
        (modifiers & QuickWindowHotKey.shiftMask != 0 ? "⇧" : "") +
        (modifiers & QuickWindowHotKey.commandMask != 0 ? "⌘" : "") + label
    }
}
