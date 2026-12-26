#if os(macOS)
  import SwiftUI

  extension Binding where Value == [String] {
    /// Edits the list as text with one element per line.
    @MainActor public var lines: Binding<String> {
      Binding<String> {
        wrappedValue.joined(separator: "\n")
      } set: {
        wrappedValue = $0.isEmpty ? [] : $0.components(separatedBy: "\n")
      }
    }
  }
#endif
