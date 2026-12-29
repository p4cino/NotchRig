#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The tab of the expanded notch: the script right below the camera and its controls.
  ///
  /// `onDisappear` also fires when the notch collapses, which is when the script must stand still.
  /// It runs when the view is removed, a moment after the collapse animation starts.
  struct TeleprompterView: View {
    let model: TeleprompterModel

    var body: some View {
      VStack(spacing: 8) {
        if let notice = model.notice {
          Label(notice, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        surface
        TeleprompterControls(model: model)
        Text(captureNote)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onAppear { model.notchViewAppeared() }
      .onDisappear { model.notchViewDisappeared() }
    }

    @ViewBuilder private var surface: some View {
      if model.isPanelOpen {
        Label(
          L10n.string("Showing in the window under the camera"),
          systemImage: "rectangle.topthird.inset.filled"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        TeleprompterScrollSurface(model: model, surface: .notch)
      }
    }

    private var captureNote: String {
      model.isPanelOpen
        ? L10n.string("The window under the camera is hidden from screen capture.")
        : L10n.string(
          "Shown to screen sharing unless Hide from screen capture is on in Settings. The window under the camera is always hidden."
        )
    }
  }

  /// Play, speed, size, mirror and the button for the window under the camera.
  struct TeleprompterControls: View {
    let model: TeleprompterModel
    var showsPanelButton = true

    var body: some View {
      HStack(spacing: 8) {
        Button(
          model.isPlaying ? L10n.string("Pause") : L10n.string("Play"),
          systemImage: model.isPlaying ? "pause.fill" : "play.fill",
          action: model.togglePlayback
        )
        .buttonStyle(.notchProminent)
        .help(model.isPlaying ? L10n.string("Pause") : L10n.string("Play"))
        Button(L10n.string("Restart"), systemImage: "arrow.counterclockwise", action: model.restart)
          .help(L10n.string("Back to the top"))
        Image(systemName: "gauge.with.dots.needle.33percent")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Slider(
          value: Binding(get: { model.preferences.speed }, set: model.setSpeed),
          in: TeleprompterLimits.speedRange
        )
        .frame(width: 120)
        .accessibilityLabel(L10n.string("Scroll speed"))
        Button(L10n.string("Smaller text"), systemImage: "textformat.size.smaller") {
          model.adjustFontSize(by: -TeleprompterLimits.fontSizeStep)
        }
        .disabled(model.preferences.fontSize <= TeleprompterLimits.fontSizeRange.lowerBound)
        Text("\(Int(model.preferences.fontSize))")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
        Button(L10n.string("Larger text"), systemImage: "textformat.size.larger") {
          model.adjustFontSize(by: TeleprompterLimits.fontSizeStep)
        }
        .disabled(model.preferences.fontSize >= TeleprompterLimits.fontSizeRange.upperBound)
        Button(
          L10n.string("Mirror"),
          systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        ) {
          model.setMirrored(!model.preferences.isMirrored)
        }
        .buttonStyle(model.preferences.isMirrored ? .notchProminent : .notch)
        .help(L10n.string("Mirror the text, for a teleprompter glass"))
        if showsPanelButton {
          Button(L10n.string("Under the camera"), systemImage: "rectangle.topthird.inset.filled") {
            model.togglePanel()
          }
          .buttonStyle(model.isPanelOpen ? .notchProminent : .notch)
          .help(
            model.isPanelOpen
              ? L10n.string("Close the window under the camera")
              : L10n.string("Show the script in a window under the camera")
          )
        }
      }
      .labelStyle(.iconOnly)
      .controlSize(.small)
    }
  }
#endif
