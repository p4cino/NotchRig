#if os(macOS)
  import SwiftUI

  struct ClipboardOCRSettingsView: View {
    @Bindable var model: ClipboardOCRModel

    var body: some View {
      Stepper(
        L10n.format("History limit: %lld items", model.configuration.maxHistoryCount),
        value: $model.configuration.maxHistoryCount,
        in: ClipboardConfiguration.maxHistoryRange,
        step: 10
      )
      Picker(L10n.string("Retention"), selection: $model.configuration.retentionHours) {
        ForEach(retentionOptions, id: \.self) { hours in
          Text(retentionLabel(for: hours)).tag(hours)
        }
      }
      Picker(L10n.string("OCR languages"), selection: $model.configuration.ocrLanguagePreset) {
        ForEach(OCRLanguagePreset.allCases, id: \.self) { preset in
          Text(preset.title).tag(preset)
        }
      }
      Toggle(L10n.string("Pause clipboard capture"), isOn: $model.configuration.isCapturePaused)
      Button(L10n.string("Clear Clipboard History"), role: .destructive, action: model.clearHistory)
        .disabled(model.items.isEmpty)
    }

    private var retentionOptions: [Int] {
      let presets = [0, 1, 24, 168]
      if presets.contains(model.configuration.retentionHours) {
        return presets
      }
      return (presets + [model.configuration.retentionHours]).sorted()
    }

    private func retentionLabel(for hours: Int) -> String {
      switch hours {
      case 0: L10n.string("Forever")
      case 1: L10n.string("1 hour")
      case 24: L10n.string("24 hours")
      case 168: L10n.string("7 days")
      default: L10n.format("%lld hours", hours)
      }
    }
  }
#endif
