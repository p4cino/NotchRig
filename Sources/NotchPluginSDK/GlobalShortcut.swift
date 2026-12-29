import Foundation

/// Pure-Swift macOS ANSI virtual key codes for global shortcuts, matching
/// `HIToolbox/Events.h`.
public enum GlobalShortcutKey {
  public static let a: UInt32 = 0
  public static let s: UInt32 = 1
  public static let d: UInt32 = 2
  public static let f: UInt32 = 3
  public static let h: UInt32 = 4
  public static let g: UInt32 = 5
  public static let z: UInt32 = 6
  public static let x: UInt32 = 7
  public static let c: UInt32 = 8
  public static let v: UInt32 = 9
  public static let b: UInt32 = 11
  public static let q: UInt32 = 12
  public static let w: UInt32 = 13
  public static let e: UInt32 = 14
  public static let r: UInt32 = 15
  public static let y: UInt32 = 16
  public static let t: UInt32 = 17
  public static let digit1: UInt32 = 18
  public static let digit2: UInt32 = 19
  public static let digit3: UInt32 = 20
  public static let digit4: UInt32 = 21
  public static let digit6: UInt32 = 22
  public static let digit5: UInt32 = 23
  public static let equal: UInt32 = 24
  public static let digit9: UInt32 = 25
  public static let digit7: UInt32 = 26
  public static let minus: UInt32 = 27
  public static let digit8: UInt32 = 28
  public static let digit0: UInt32 = 29
  public static let rightBracket: UInt32 = 30
  public static let o: UInt32 = 31
  public static let u: UInt32 = 32
  public static let leftBracket: UInt32 = 33
  public static let i: UInt32 = 34
  public static let p: UInt32 = 35
  public static let returnKey: UInt32 = 36
  public static let l: UInt32 = 37
  public static let j: UInt32 = 38
  public static let quote: UInt32 = 39
  public static let k: UInt32 = 40
  public static let semicolon: UInt32 = 41
  public static let backslash: UInt32 = 42
  public static let comma: UInt32 = 43
  public static let slash: UInt32 = 44
  public static let n: UInt32 = 45
  public static let m: UInt32 = 46
  public static let period: UInt32 = 47
  public static let tab: UInt32 = 48
  public static let space: UInt32 = 49
  public static let grave: UInt32 = 50
  public static let delete: UInt32 = 51
  public static let escape: UInt32 = 53
  public static let f17: UInt32 = 64
  public static let f18: UInt32 = 79
  public static let f19: UInt32 = 80
  public static let f20: UInt32 = 90
  public static let f5: UInt32 = 96
  public static let f6: UInt32 = 97
  public static let f7: UInt32 = 98
  public static let f3: UInt32 = 99
  public static let f8: UInt32 = 100
  public static let f9: UInt32 = 101
  public static let f11: UInt32 = 103
  public static let f13: UInt32 = 105
  public static let f16: UInt32 = 106
  public static let f14: UInt32 = 107
  public static let f10: UInt32 = 109
  public static let f12: UInt32 = 111
  public static let f15: UInt32 = 113
  public static let forwardDelete: UInt32 = 117
  public static let f4: UInt32 = 118
  public static let f2: UInt32 = 120
  public static let f1: UInt32 = 122
  public static let leftArrow: UInt32 = 123
  public static let rightArrow: UInt32 = 124
  public static let downArrow: UInt32 = 125
  public static let upArrow: UInt32 = 126

  /// Virtual key codes for standalone modifier keys (`RightCommand` through `Function`).
  public static let modifierKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

  /// Largest supported ANSI virtual key code (`kVK_UpArrow`).
  public static let maxValidKeyCode: UInt32 = 126

  /// Keys reserved by macOS when pressed with Command alone (Quit, Close Window, Hide, Minimize).
  static let reservedCommandKeys: Set<UInt32> = [q, w, h, m]

  struct Label: Sendable {
    let display: String
    let spoken: String
  }

  static let labels: [UInt32: Label] = [
    a: Label(display: "A", spoken: "A"),
    b: Label(display: "B", spoken: "B"),
    c: Label(display: "C", spoken: "C"),
    d: Label(display: "D", spoken: "D"),
    e: Label(display: "E", spoken: "E"),
    f: Label(display: "F", spoken: "F"),
    g: Label(display: "G", spoken: "G"),
    h: Label(display: "H", spoken: "H"),
    i: Label(display: "I", spoken: "I"),
    j: Label(display: "J", spoken: "J"),
    k: Label(display: "K", spoken: "K"),
    l: Label(display: "L", spoken: "L"),
    m: Label(display: "M", spoken: "M"),
    n: Label(display: "N", spoken: "N"),
    o: Label(display: "O", spoken: "O"),
    p: Label(display: "P", spoken: "P"),
    q: Label(display: "Q", spoken: "Q"),
    r: Label(display: "R", spoken: "R"),
    s: Label(display: "S", spoken: "S"),
    t: Label(display: "T", spoken: "T"),
    u: Label(display: "U", spoken: "U"),
    v: Label(display: "V", spoken: "V"),
    w: Label(display: "W", spoken: "W"),
    x: Label(display: "X", spoken: "X"),
    y: Label(display: "Y", spoken: "Y"),
    z: Label(display: "Z", spoken: "Z"),
    digit0: Label(display: "0", spoken: "0"),
    digit1: Label(display: "1", spoken: "1"),
    digit2: Label(display: "2", spoken: "2"),
    digit3: Label(display: "3", spoken: "3"),
    digit4: Label(display: "4", spoken: "4"),
    digit5: Label(display: "5", spoken: "5"),
    digit6: Label(display: "6", spoken: "6"),
    digit7: Label(display: "7", spoken: "7"),
    digit8: Label(display: "8", spoken: "8"),
    digit9: Label(display: "9", spoken: "9"),
    equal: Label(display: "=", spoken: "Equals"),
    minus: Label(display: "-", spoken: "Minus"),
    leftBracket: Label(display: "[", spoken: "Left Bracket"),
    rightBracket: Label(display: "]", spoken: "Right Bracket"),
    quote: Label(display: "'", spoken: "Quote"),
    semicolon: Label(display: ";", spoken: "Semicolon"),
    backslash: Label(display: "\\", spoken: "Backslash"),
    comma: Label(display: ",", spoken: "Comma"),
    slash: Label(display: "/", spoken: "Slash"),
    period: Label(display: ".", spoken: "Period"),
    grave: Label(display: "`", spoken: "Grave"),
    returnKey: Label(display: "↩", spoken: "Return"),
    tab: Label(display: "⇥", spoken: "Tab"),
    space: Label(display: "Space", spoken: "Space"),
    delete: Label(display: "⌫", spoken: "Delete"),
    escape: Label(display: "⎋", spoken: "Escape"),
    forwardDelete: Label(display: "⌦", spoken: "Forward Delete"),
    leftArrow: Label(display: "←", spoken: "Left Arrow"),
    rightArrow: Label(display: "→", spoken: "Right Arrow"),
    downArrow: Label(display: "↓", spoken: "Down Arrow"),
    upArrow: Label(display: "↑", spoken: "Up Arrow"),
    f1: Label(display: "F1", spoken: "F1"),
    f2: Label(display: "F2", spoken: "F2"),
    f3: Label(display: "F3", spoken: "F3"),
    f4: Label(display: "F4", spoken: "F4"),
    f5: Label(display: "F5", spoken: "F5"),
    f6: Label(display: "F6", spoken: "F6"),
    f7: Label(display: "F7", spoken: "F7"),
    f8: Label(display: "F8", spoken: "F8"),
    f9: Label(display: "F9", spoken: "F9"),
    f10: Label(display: "F10", spoken: "F10"),
    f11: Label(display: "F11", spoken: "F11"),
    f12: Label(display: "F12", spoken: "F12"),
    f13: Label(display: "F13", spoken: "F13"),
    f14: Label(display: "F14", spoken: "F14"),
    f15: Label(display: "F15", spoken: "F15"),
    f16: Label(display: "F16", spoken: "F16"),
    f17: Label(display: "F17", spoken: "F17"),
    f18: Label(display: "F18", spoken: "F18"),
    f19: Label(display: "F19", spoken: "F19"),
    f20: Label(display: "F20", spoken: "F20"),
  ]
}

/// Reason a candidate `GlobalShortcut` cannot be registered globally.
public enum GlobalShortcutValidationError: Error, Equatable, Sendable {
  /// Shortcuts must include at least one of Command, Option, or Control.
  case missingPrimaryModifier
  /// The virtual key code is a modifier key, out of range, or not in the supported key map.
  case unsupportedKeyCode
  /// Single-Command shortcuts reserved by macOS (`⌘Q`, `⌘W`, `⌘H`, `⌘M`).
  case reservedSystemShortcut
}

/// User-configurable key combination for an optional global shortcut.
public struct GlobalShortcut: Hashable, Codable, Sendable {
  /// Modifier flags stored as a compact 4-bit mask matching macOS shortcut ordering.
  public struct Modifiers: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt8

    public static let command = Self(rawValue: 1 << 0)
    public static let option = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let shift = Self(rawValue: 1 << 3)

    private static let knownMask: UInt8 = 0xF
    static let known = Self(rawValue: knownMask)
    static let primary: Self = [.command, .option, .control]

    public init(rawValue: UInt8) {
      self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      let raw = try container.decode(UInt8.self)
      self.init(rawValue: raw & Self.knownMask)
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.singleValueContainer()
      try container.encode(rawValue & Self.knownMask)
    }
  }

  public let keyCode: UInt32
  public let modifiers: Modifiers

  /// Recommended Command Palette shortcut (`⌥⇧Space`), avoiding Spotlight and Voice Capture.
  public static let recommendedCommandPalette = Self(
    keyCode: GlobalShortcutKey.space,
    modifiers: [.option, .shift]
  )

  /// Recommended Microphone Mute shortcut (`⌥⇧M`), distinct from `⌥⇧Space`, `⌥⇧L`, and `⌥Space`.
  public static let recommended = Self(
    keyCode: GlobalShortcutKey.m,
    modifiers: [.option, .shift]
  )

  public init(keyCode: UInt32, modifiers: Modifiers) {
    self.keyCode = keyCode
    self.modifiers = modifiers
  }

  /// First validation error for this shortcut, or `nil` when safe to persist and register.
  public var validationError: GlobalShortcutValidationError? {
    if keyCode > GlobalShortcutKey.maxValidKeyCode
      || GlobalShortcutKey.modifierKeyCodes.contains(keyCode)
      || GlobalShortcutKey.labels[keyCode] == nil
    {
      return .unsupportedKeyCode
    }
    if modifiers.intersection(Modifiers.primary).isEmpty {
      return .missingPrimaryModifier
    }
    if modifiers.intersection(Modifiers.known) == [.command],
      GlobalShortcutKey.reservedCommandKeys.contains(keyCode)
    {
      return .reservedSystemShortcut
    }
    return nil
  }

  public var isValid: Bool {
    validationError == nil
  }

  /// Compact macOS display label using standard modifier ordering (`⌃⌥⇧⌘`).
  public var displayString: String {
    var result = ""
    if modifiers.contains(.control) { result += "⌃" }
    if modifiers.contains(.option) { result += "⌥" }
    if modifiers.contains(.shift) { result += "⇧" }
    if modifiers.contains(.command) { result += "⌘" }
    result += GlobalShortcutKey.labels[keyCode]?.display ?? "Key \(keyCode)"
    return result
  }

  /// Spoken label suitable for VoiceOver announcements.
  public var accessibilityDescription: String {
    var parts: [String] = []
    if modifiers.contains(.control) { parts.append("Control") }
    if modifiers.contains(.option) { parts.append("Option") }
    if modifiers.contains(.shift) { parts.append("Shift") }
    if modifiers.contains(.command) { parts.append("Command") }
    parts.append(GlobalShortcutKey.labels[keyCode]?.spoken ?? "Key \(keyCode)")
    return parts.joined(separator: " ")
  }
}

/// Failure returned by a `GlobalHotkeyRegistrar` when registering a shortcut.
public enum GlobalHotkeyError: Error, Equatable, Sendable {
  /// The shortcut failed validation and was not sent to the OS.
  case invalidShortcut
  /// The OS rejected the shortcut (commonly because another app or system feature owns it).
  case conflict(osStatus: Int32)
  /// Global shortcut registration is unavailable in the current environment.
  case unavailable
}

/// Platform abstraction for registering an optional global shortcut without Accessibility
/// permission.
@MainActor
public protocol GlobalHotkeyRegistrar: AnyObject {
  var isAvailable: Bool { get }
  func register(
    _ shortcut: GlobalShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, GlobalHotkeyError>
  func unregister()
}

/// Default no-op registrar used on Linux and standalone tests.
@MainActor
public final class UnavailableGlobalHotkeyRegistrar: GlobalHotkeyRegistrar {
  public init() {}

  public var isAvailable: Bool { false }

  public func register(
    _ shortcut: GlobalShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, GlobalHotkeyError> {
    .failure(.unavailable)
  }

  public func unregister() {}
}
