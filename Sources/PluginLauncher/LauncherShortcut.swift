import Foundation

/// Reason a candidate `LauncherShortcut` cannot be registered globally.
public enum LauncherShortcutValidationError: Error, Equatable, Sendable {
  case missingPrimaryModifier
  case unsupportedKeyCode
  case reservedSystemShortcut
}

/// Optional global shortcut configuration owned locally by `PluginLauncher`.
public struct LauncherShortcut: Hashable, Codable, Sendable {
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

  /// ANSI virtual key code for `L` (`kVK_ANSI_L`).
  public static let keyCodeL: UInt32 = 37
  /// ANSI virtual key codes reserved when combined with Command alone (`Q`, `W`, `H`, `M`).
  private static let reservedCommandKeys: Set<UInt32> = [12, 13, 4, 46]
  private static let modifierKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
  private static let keyLabels: [UInt32: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
    11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 31: "O", 32: "U",
    34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M", 49: L10n.string("Space"),
  ]

  /// Default opt-in launcher shortcut (`⌥⇧L`), distinct from `⌥⇧Space` and `⌥Space`.
  public static let defaultShortcut = Self(keyCode: keyCodeL, modifiers: [.option, .shift])

  public let keyCode: UInt32
  public let modifiers: Modifiers

  public init(keyCode: UInt32, modifiers: Modifiers) {
    self.keyCode = keyCode
    self.modifiers = modifiers
  }

  public var validationError: LauncherShortcutValidationError? {
    if Self.modifierKeyCodes.contains(keyCode) || Self.keyLabels[keyCode] == nil {
      return .unsupportedKeyCode
    }
    if modifiers.intersection(Modifiers.primary).isEmpty {
      return .missingPrimaryModifier
    }
    if modifiers.intersection(Modifiers.known) == [.command],
      Self.reservedCommandKeys.contains(keyCode)
    {
      return .reservedSystemShortcut
    }
    return nil
  }

  public var isValid: Bool {
    validationError == nil
  }

  public var displayString: String {
    var result = ""
    if modifiers.contains(.control) { result += "⌃" }
    if modifiers.contains(.option) { result += "⌥" }
    if modifiers.contains(.shift) { result += "⇧" }
    if modifiers.contains(.command) { result += "⌘" }
    result += Self.keyLabels[keyCode] ?? L10n.format("Key %u", keyCode)
    return result
  }
}

/// Failure when registering the optional global launcher hotkey.
public enum LauncherHotkeyError: Error, Equatable, Sendable {
  case invalidShortcut
  case conflict(osStatus: Int32)
  case unavailable
}

/// Current state of the optional global launcher hotkey.
public enum LauncherHotkeyStatus: Equatable, Sendable {
  case disabled
  case registered(LauncherShortcut)
  case conflict(LauncherShortcut, osStatus: Int32)
  case unavailable
}

/// Abstraction over optional global hotkey registration (Carbon on macOS, no-op elsewhere).
@MainActor
public protocol LauncherHotkeyRegistrar: AnyObject {
  var isAvailable: Bool { get }
  func register(
    _ shortcut: LauncherShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, LauncherHotkeyError>
  func unregister()
}

/// Default no-op registrar for non-macOS builds and standalone tests.
@MainActor
final class UnavailableLauncherHotkeyRegistrar: LauncherHotkeyRegistrar {
  var isAvailable: Bool { false }

  func register(
    _ shortcut: LauncherShortcut,
    onTrigger: @escaping @MainActor @Sendable () -> Void
  ) -> Result<Void, LauncherHotkeyError> {
    .failure(.unavailable)
  }

  func unregister() {}
}
