#if os(macOS)
  import SwiftUI

  struct WindowSnappingSettingsView: View {
    let model: WindowSnappingModel

    var body: some View {
      Toggle(
        "Enable drag-to-top-edge snapping",
        isOn: Binding(
          get: { model.isDragToTopEnabled },
          set: { enabled in
            Task { await model.setDragToTopEnabled(enabled) }
          }
        )
      )
      Text(
        "OFF by default. When enabled, dragging a window to an exposed top screen edge snaps it left, maximize, or right. Accessibility permission is requested only when you snap a window or turn this on."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
