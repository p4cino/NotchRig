#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct AudioOutputView: View {
    let model: AudioOutputModel

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Label(L10n.string("Output"), systemImage: "speaker.wave.2")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          // Symbols differ in height; a fixed row keeps the card from shifting between states.
          .frame(height: 16)
        if model.state.devices.isEmpty {
          Text(L10n.string("No output devices"))
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            VStack(spacing: 2) {
              ForEach(model.state.devices) { device in
                DeviceRow(
                  device: device, isCurrent: device.id == model.state.defaultID,
                  select: { model.select(device.id) })
              }
            }
          }
          .scrollIndicators(.never)
        }
        // Always reserves its line, so an error appearing does not move the list.
        Text(model.lastError?.message ?? " ")
          .font(.caption2)
          .foregroundStyle(.red)
          .frame(height: 14)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .notchCard()
    }
  }

  private struct DeviceRow: View {
    let device: AudioOutputDevice
    let isCurrent: Bool
    let select: () -> Void

    @State private var isHovered = false

    var body: some View {
      Button(action: select) {
        HStack(spacing: 8) {
          Image(systemName: device.transport.systemImage)
            .frame(width: 20)
            .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          Text(device.name)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(device.transport.title)
            .font(.caption2)
            .foregroundStyle(.secondary)
          Image(systemName: "checkmark")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .opacity(isCurrent ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(.white.opacity(isHovered ? 0.1 : 0), in: .rect(cornerRadius: 8))
        .contentShape(.rect(cornerRadius: 8))
      }
      .buttonStyle(.plain)
      .onHover { isHovered = $0 }
      .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
  }
#endif
