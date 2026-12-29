#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct ColorPickerQRView: View {
    @Bindable var model: ColorPickerQRModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Button {
            model.pickColor()
          } label: {
            Label(
              model.isPickingColor ? L10n.string("Picking…") : L10n.string("Pick Color"),
              systemImage: "eyedropper"
            )
          }
          .buttonStyle(.notchProminent)
          .disabled(model.isPickingColor)

          Button {
            model.scanQR()
          } label: {
            Label(
              model.scanState == .scanning
                ? L10n.string("Scanning…") : L10n.string("Scan QR on Screen"),
              systemImage: "qrcode.viewfinder"
            )
          }
          .buttonStyle(.notch)
          .disabled(model.scanState == .scanning)

          Spacer(minLength: 4)

          if let copied = model.lastCopiedText {
            Text(L10n.string("Copied"))
              .font(.caption2.weight(.medium))
              .foregroundStyle(.secondary)
              .help(copied)
          }
        }

        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 10) {
            if let color = model.currentColor {
              currentColorCard(color)
            }

            if !model.recentSwatches.isEmpty {
              swatchStrip
            }

            qrSection
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func currentColorCard(_ color: ColorValue) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 10) {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
            .frame(width: 36, height: 36)
            .overlay {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.white.opacity(0.2))
            }

          VStack(alignment: .leading, spacing: 2) {
            Text(color.formatted(as: model.selectedFormat))
              .font(.system(.callout, design: .monospaced).weight(.semibold))
              .textSelection(.enabled)
            HStack(spacing: 8) {
              contrastBadge(L10n.string("vs White"), ratio: color.contrastRatio(against: .white))
              contrastBadge(L10n.string("vs Black"), ratio: color.contrastRatio(against: .black))
            }
          }

          Spacer()

          Button {
            model.copyCurrent()
          } label: {
            Image(systemName: "doc.on.doc")
          }
          .buttonStyle(.notch)
          .controlSize(.small)
          .help(L10n.string("Copy formatted color"))
        }

        Picker(L10n.string("Format"), selection: $model.selectedFormat) {
          ForEach(ColorFormat.allCases, id: \.self) { format in
            Text(format.displayName).tag(format)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
      }
      .notchCard()
    }

    private func contrastBadge(_ label: String, ratio: Double) -> some View {
      let grade = WCAGGrade.grade(for: ratio)
      return Text(L10n.format("%@ %.1f:1 (%@)", label, ratio, grade.label))
        .font(.caption2)
        .foregroundStyle(grade == .fail ? .orange : .secondary)
    }

    private var swatchStrip: some View {
      HStack(spacing: 6) {
        ForEach(Array(model.recentSwatches.enumerated()), id: \.offset) { _, swatch in
          Button {
            model.selectSwatch(swatch)
          } label: {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
              .fill(
                Color(
                  red: swatch.red, green: swatch.green, blue: swatch.blue, opacity: swatch.alpha)
              )
              .frame(width: 18, height: 18)
              .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                  .strokeBorder(.white.opacity(swatch == model.currentColor ? 0.85 : 0.18))
              }
          }
          .buttonStyle(.plain)
          .help(L10n.format("%@ — click to copy", swatch.hex))
        }
        Spacer(minLength: 0)
      }
    }

    @ViewBuilder
    private var qrSection: some View {
      switch model.scanState {
      case .idle:
        EmptyView()
      case .scanning:
        Text(L10n.string("Scanning displays offline for QR codes…"))
          .font(.caption)
          .foregroundStyle(.secondary)
      case .permissionDenied:
        Text(L10n.string("Screen Recording permission is required to scan QR codes on screen."))
          .font(.caption)
          .foregroundStyle(.orange)
      case .noCodeFound:
        Text(L10n.string("No QR codes found on screen."))
          .font(.caption)
          .foregroundStyle(.secondary)
      case .failed(let message):
        Text(message)
          .font(.caption)
          .foregroundStyle(.red)
      case .found:
        VStack(alignment: .leading, spacing: 6) {
          ForEach(model.qrResults) { result in
            HStack(spacing: 8) {
              Image(systemName: result.safeURL != nil ? "link" : "qrcode")
                .foregroundStyle(.secondary)
              VStack(alignment: .leading, spacing: 1) {
                Text(result.rawPayload)
                  .font(.caption)
                  .lineLimit(2)
                  .textSelection(.enabled)
                if let safeURL = result.safeURL, safeURL.isNonASCIIHost {
                  Text(L10n.format("IDN host: %@", safeURL.asciiHost))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                }
                if result.wasTruncated {
                  Text(L10n.string("Payload truncated for display safety."))
                    .font(.caption2)
                    .foregroundStyle(.orange)
                }
              }
              Spacer(minLength: 4)
              Button(L10n.string("Copy")) {
                model.copyQRPayload(result)
              }
              .buttonStyle(.notch)
              .controlSize(.small)

              if result.safeURL != nil && !result.wasTruncated {
                Button(L10n.string("Open")) {
                  model.openQRURL(result)
                }
                .buttonStyle(.notchProminent)
                .controlSize(.small)
              }
            }
            .notchCard()
          }
        }
      }
    }
  }

  struct ColorPickerQRSettingsView: View {
    @Bindable var model: ColorPickerQRModel

    var body: some View {
      Form {
        Picker(L10n.string("Default Format"), selection: $model.selectedFormat) {
          ForEach(ColorFormat.allCases, id: \.self) { format in
            Text(format.displayName).tag(format)
          }
        }
        LabeledContent(
          L10n.string("Recent Swatches"),
          value: "\(model.recentSwatches.count) / \(ColorValue.maxRecentSwatches)")
        Button(L10n.string("Clear Recent Swatches"), role: .destructive) {
          model.clearSwatches()
        }
        .disabled(model.recentSwatches.isEmpty)
        Text(
          L10n.string(
            "100% offline. Color picking uses the system eyedropper without Screen Recording permission. Screen Recording is requested only when you click Scan QR on Screen. Scanned URLs are never opened automatically."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }
#endif
