#if os(macOS)
  import SwiftUI

  /// The scrolling script, shared by the notch and the panel beneath the camera.
  ///
  /// The position is not state of this view: the `TimelineView` samples the model once per frame
  /// and stops sampling while the model is not running, so a paused or hidden script costs
  /// nothing. The first lines sit right at the top, beneath the camera.
  struct TeleprompterScrollSurface: View {
    let model: TeleprompterModel
    let surface: TeleprompterModel.Surface

    @State private var contentHeight = 0.0
    @State private var viewportHeight = 0.0

    var body: some View {
      Color.clear
        .overlay(alignment: .top) { content }
        .clipped()
        .mask { fade }
        .onGeometryChange(for: Double.self) {
          Double($0.size.height)
        } action: {
          viewportHeight = $0
          report()
        }
        .overlay(alignment: .topTrailing) { pausedBadge }
        .onHover { model.setHovering($0, on: surface) }
        .onAppear { report() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.string("Teleprompter script"))
        .accessibilityValue(model.hasScript ? model.scriptText : L10n.string("No script"))
    }

    @ViewBuilder private var content: some View {
      if model.hasScript {
        TimelineView(.animation(paused: !model.isRunning)) { _ in
          text.offset(y: -model.offset())
        }
      } else {
        Text(L10n.string("No script yet. Write one in Settings › Plugins › Teleprompter."))
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.top, 12)
      }
    }

    private var text: some View {
      Text(model.scriptText)
        .font(.system(size: model.preferences.fontSize, weight: .semibold))
        .foregroundStyle(.white.opacity(model.preferences.opacity))
        .multilineTextAlignment(.center)
        .lineSpacing(model.preferences.fontSize * 0.25)
        .frame(maxWidth: .infinity)
        .scaleEffect(x: model.preferences.isMirrored ? -1 : 1, y: 1)
        // Room below the last line so that it can reach the top.
        .padding(.bottom, viewportHeight * 0.8)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Double.self) {
          Double($0.size.height)
        } action: {
          contentHeight = $0
          report()
        }
    }

    private var fade: some View {
      LinearGradient(
        stops: [
          .init(color: .black, location: 0),
          .init(color: .black, location: 0.8),
          .init(color: .clear, location: 1),
        ],
        startPoint: .top, endPoint: .bottom)
    }

    @ViewBuilder private var pausedBadge: some View {
      if model.isPausedByHover {
        Label(L10n.string("Paused"), systemImage: "pause.fill")
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(.black.opacity(0.7), in: .capsule)
          .padding(4)
          .allowsHitTesting(false)
      }
    }

    private func report() {
      model.updateLayout(
        contentHeight: contentHeight, viewportHeight: viewportHeight, on: surface)
    }
  }
#endif
