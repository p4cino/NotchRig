#if os(macOS)
  import SwiftUI

  struct FileConverterSettingsView: View {
    @Bindable var model: FileConverterModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Text("Local ffmpeg (Optional)")
          .font(.headline)

        Text(model.ffmpegStatusDescription)
          .font(.caption)
          .foregroundStyle(.secondary)

        HStack(spacing: 8) {
          Button("Choose ffmpeg…", action: model.chooseFFmpegPath)
          if model.preferences.ffmpegPath != nil {
            Button("Clear Path", action: model.clearFFmpegPath)
          }
        }

        Divider()

        Text("Image Encoder Availability")
          .font(.headline)

        let supported = model.capabilities.availableImageOutputs
        HStack(spacing: 12) {
          ForEach([ConverterOutputFormat.png, .jpg, .heic, .webp]) { format in
            Label(
              format.displayName,
              systemImage: supported.contains(format) ? "checkmark.circle.fill" : "xmark.circle"
            )
            .font(.caption)
            .foregroundStyle(supported.contains(format) ? .primary : .secondary)
          }
        }

        Text(
          "All conversions run 100% offline on this Mac with zero network uploads. Temporary "
            + "output files are stored in a private folder (mode 0700) and deleted on Clear or quit."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .onAppear { model.refreshHostChecks() }
    }
  }
#endif
