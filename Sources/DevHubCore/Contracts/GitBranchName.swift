import Foundation

/// A validated Git branch name.
///
/// Stricter than `git check-ref-format`: only `[A-Za-z0-9._/-]`. A name can therefore never be
/// read as an option, a revision range or a refspec.
public struct GitBranchName: Hashable, Sendable, CustomStringConvertible {
  public let rawValue: String

  public init?(_ rawValue: String) {
    let isAllowed = rawValue.utf8.allSatisfy {
      switch $0 {
      case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
      case UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "/"), UInt8(ascii: "-"): true
      default: false
      }
    }
    let components = rawValue.split(separator: "/", omittingEmptySubsequences: false)
    guard
      isAllowed, rawValue.utf8.count <= 200, rawValue != "HEAD", !rawValue.contains(".."),
      components.allSatisfy({ component in
        !component.isEmpty && !component.hasPrefix("-") && !component.hasPrefix(".")
          && !component.hasSuffix(".") && !component.hasSuffix(".lock")
      })
    else { return nil }
    self.rawValue = rawValue
  }

  /// `feat/<KEY>-<slug>`.
  public static func feature(for key: IssueKey, summary: String) -> GitBranchName {
    GitBranchName(unchecked: "\(featurePrefix(for: key))-\(Slug.make(from: summary))")
  }

  /// Whether the branch was made for `key`, whatever the ticket was called at the time.
  public func belongs(to key: IssueKey) -> Bool {
    let prefix = Self.featurePrefix(for: key)
    return rawValue == prefix || rawValue.hasPrefix("\(prefix)-")
  }

  public var description: String { rawValue }

  static func featurePrefix(for key: IssueKey) -> String { "feat/\(key)" }

  /// For names built from parts that are valid by construction.
  private init(unchecked rawValue: String) {
    self.rawValue = rawValue
  }
}
