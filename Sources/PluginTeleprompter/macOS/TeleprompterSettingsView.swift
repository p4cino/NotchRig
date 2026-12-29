#if os(macOS)
  import SwiftUI

  /// Settings rows: the script editor, which cannot live in the notch because the notch never
  /// takes the keyboard, and the options.
  struct TeleprompterSettingsView: View {
    let model: TeleprompterModel

    @State private var draft: String
    @State private var error: TeleprompterScriptError?

    init(model: TeleprompterModel) {
      self.model = model
      _draft = State(initialValue: model.scriptText)
    }

    private var draftBytes: Int { draft.utf8.count }
    private var isTooLarge: Bool { draftBytes > TeleprompterLimits.maxScriptBytes }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(L10n.string("Script"))
          .font(.headline)
        TextEditor(text: $draft)
          .font(.body)
          .frame(minHeight: 150)
          .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
          .accessibilityLabel(L10n.string("Teleprompter script"))
        HStack {
          Button(L10n.string("Save Script")) { error = model.saveScript(draft) }
            .disabled(isTooLarge || draft == model.scriptText)
          Button(L10n.string("Revert")) {
            draft = model.scriptText
            error = nil
          }
          .disabled(draft == model.scriptText)
          Spacer()
          Text(
            L10n.format(
              "%lld of %lld KiB", draftBytes / 1024, TeleprompterLimits.maxScriptBytes / 1024)
          )
          .font(.caption.monospacedDigit())
          .foregroundStyle(isTooLarge ? .red : .secondary)
        }
        if let error {
          Text(error.message)
            .font(.caption)
            .foregroundStyle(.red)
        }
        if let notice = model.notice {
          Text(notice)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Text(L10n.string("Saving starts the script over from the top."))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      options
      privacy
    }

    private var options: some View {
      VStack(alignment: .leading, spacing: 8) {
        Toggle(
          L10n.string("Pause while the pointer is over the script"),
          isOn: Binding(get: { model.preferences.pausesOnHover }, set: model.setPausesOnHover))
        Toggle(
          L10n.string("Mirror the text"),
          isOn: Binding(get: { model.preferences.isMirrored }, set: model.setMirrored))
        LabeledContent(L10n.string("Speed")) {
          Slider(
            value: Binding(get: { model.preferences.speed }, set: model.setSpeed),
            in: TeleprompterLimits.speedRange)
        }
        LabeledContent(L10n.string("Text size")) {
          Slider(
            value: Binding(get: { model.preferences.fontSize }, set: model.setFontSize),
            in: TeleprompterLimits.fontSizeRange, step: TeleprompterLimits.fontSizeStep)
        }
        LabeledContent(L10n.string("Text opacity")) {
          Slider(
            value: Binding(get: { model.preferences.opacity }, set: model.setOpacity),
            in: TeleprompterLimits.opacityRange)
        }
      }
    }

    private var privacy: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(
          L10n.string(
            "The script stays on this Mac, in a file in Application Support. It is never sent anywhere and needs no permission."
          )
        )
        Text(
          L10n.string(
            "The window under the camera is hidden from screen sharing and recording. In the notch, the script is hidden only while Hide from screen capture is on in Settings › General. macOS does not guarantee that every capture tool respects this, and accessibility tools can still read the text."
          )
        )
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
