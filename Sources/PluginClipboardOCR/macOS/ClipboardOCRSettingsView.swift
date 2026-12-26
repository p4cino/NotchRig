#if os(macOS)
  import SwiftUI

  struct ClipboardOCRSettingsView: View {
    @Bindable var model: ClipboardOCRModel

    var body: some View {
      Stepper(
        "History limit: \(model.configuration.maxHistoryCount) items",
        value: $model.configuration.maxHistoryCount,
        in: ClipboardConfiguration.maxHistoryRange,
        step: 10
      )
      Picker("Retention", selection: $model.configuration.retentionHours) {
        ForEach(retentionOptions, id: \.self) { hours in
          Text(retentionLabel(for: hours)).tag(hours)
        }
      }
      Picker("OCR languages", selection: $model.configuration.ocrLanguagePreset) {
        ForEach(OCRLanguagePreset.allCases, id: \.self) { preset in
          Text(preset.title).tag(preset)
        }
      }
      Toggle("Pause clipboard capture", isOn: $model.configuration.isCapturePaused)
      Button("Clear Clipboard History", role: .destructive, action: model.clearHistory)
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
      case 0: "Forever"
      case 1: "1 hour"
      case 24: "24 hours"
      case 168: "7 days"
      default: "\(hours) hours"
      }
    }
  }
#endif
