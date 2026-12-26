#if os(macOS)
  import SwiftUI

  /// Capsule button for the notch. The host applies it to every plugin view, so a plugin names a
  /// style only to emphasize a button.
  ///
  /// Drawn by hand: the system's prominent and glass buttons turn gray while their window is not
  /// key, and the notch is key only for the Command Palette.
  public struct NotchButtonStyle: ButtonStyle {
    let isProminent: Bool

    public func makeBody(configuration: Configuration) -> some View {
      NotchButtonBody(configuration: configuration, isProminent: isProminent)
    }
  }

  extension ButtonStyle where Self == NotchButtonStyle {
    /// Secondary action: a translucent capsule.
    public static var notch: NotchButtonStyle { NotchButtonStyle(isProminent: false) }
    /// The one main action of a view: a capsule in the accent color.
    public static var notchProminent: NotchButtonStyle { NotchButtonStyle(isProminent: true) }
  }

  private struct NotchButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isProminent: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
      configuration.label
        .font(isSmall ? .caption.weight(.medium) : .callout.weight(.medium))
        .lineLimit(1)
        .foregroundStyle(foreground)
        .padding(.horizontal, isSmall ? 8 : 12)
        .frame(minWidth: height, minHeight: height)
        .background {
          Capsule()
            .fill(backgroundFill)
          Capsule()
            .fill(.white.opacity(isHovered && isEnabled ? 0.1 : 0))
          Capsule()
            .strokeBorder(.white.opacity(isProminent ? 0.2 : 0.08))
        }
        .contentShape(.capsule)
        .fixedSize()
        .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }

    private var isSmall: Bool { controlSize == .small || controlSize == .mini }
    private var height: CGFloat { isSmall ? 20 : 28 }

    private var backgroundFill: AnyShapeStyle {
      guard isProminent else { return AnyShapeStyle(.white.opacity(0.1)) }
      return configuration.role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.tint)
    }

    private var foreground: AnyShapeStyle {
      if isProminent { return AnyShapeStyle(.white) }
      return configuration.role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary)
    }
  }

  extension View {
    /// Groups related content of a plugin view on a subtly lighter surface.
    public func notchCard() -> some View {
      let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
      return
        padding(12)
        .background(.white.opacity(0.06), in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.07)) }
    }
  }
#endif
