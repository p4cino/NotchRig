#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct TranslateView: View {
    @Bindable var model: TranslateModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 6) {
          Picker(L10n.string("Source"), selection: $model.sourceLanguage) {
            ForEach(model.availableLanguages) { language in
              Text(language.displayName).tag(language)
            }
          }
          .labelsHidden()
          .frame(maxWidth: 130)

          Button {
            model.swapLanguages()
          } label: {
            Image(systemName: "arrow.left.arrow.right")
          }
          .buttonStyle(.notch)
          .controlSize(.small)
          .help(L10n.string("Swap languages"))

          Picker(L10n.string("Target"), selection: $model.targetLanguage) {
            ForEach(model.availableLanguages) { language in
              Text(language.displayName).tag(language)
            }
          }
          .labelsHidden()
          .frame(maxWidth: 130)

          Spacer(minLength: 4)

          if model.packStatus == .notInstalled {
            Image(systemName: "arrow.down.circle")
              .foregroundStyle(.orange)
              .help(L10n.string("Offline language pack not installed"))
          }
        }

        HStack(spacing: 8) {
          Button {
            model.openQuickInput()
          } label: {
            Label(L10n.string("Type Text…"), systemImage: "square.and.pencil")
          }
          .buttonStyle(.notchProminent)

          Button {
            model.translateClipboard()
          } label: {
            Label(L10n.string("Translate Clipboard"), systemImage: "doc.on.clipboard")
          }
          .buttonStyle(.notch)

          Spacer(minLength: 4)

          if model.isTranslating {
            ProgressView()
              .controlSize(.small)
          }
        }

        if let error = model.lastError {
          Text(error.localizedDescription)
            .font(.caption)
            .foregroundStyle(.orange)
            .notchCard()
        }

        if let result = model.lastResult {
          resultCard(result)
        }

        if !model.history.isEmpty {
          historySection
        }
      }
      .onAppear {
        model.refreshPackStatus()
      }
    }

    private func resultCard(_ result: TranslationResult) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("\(result.sourceLanguage.displayName) → \(result.targetLanguage.displayName)")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
          Spacer()
          Button {
            model.copyResult()
          } label: {
            Label(L10n.string("Copy"), systemImage: "doc.on.doc")
          }
          .buttonStyle(.notch)
          .controlSize(.small)
        }

        Text(result.translatedText)
          .font(.callout.weight(.medium))
          .textSelection(.enabled)

        if let definition = result.definition {
          Text(definition)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(3)
        }
      }
      .notchCard()
    }

    private var historySection: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(L10n.string("Session History"))
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
          Spacer()
          Button(L10n.string("Clear")) {
            model.clearHistory()
          }
          .buttonStyle(.plain)
          .font(.caption2)
          .foregroundStyle(.secondary)
        }

        ForEach(model.history.prefix(4)) { entry in
          HStack(spacing: 8) {
            Text(entry.result.sourceText)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
            Image(systemName: "arrow.right")
              .font(.caption2)
              .foregroundStyle(.tertiary)
            Text(entry.result.translatedText)
              .font(.caption)
              .lineLimit(1)
            Spacer(minLength: 4)
            Button {
              model.copyHistoryEntry(entry)
            } label: {
              Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.plain)
            .font(.caption2)
            .help(L10n.string("Copy translation"))
          }
        }
      }
    }
  }

  struct TranslateSettingsView: View {
    @Bindable var model: TranslateModel

    var body: some View {
      Form {
        Picker(L10n.string("Source Language"), selection: $model.sourceLanguage) {
          ForEach(model.availableLanguages) { language in
            Text(language.displayName).tag(language)
          }
        }
        Picker(L10n.string("Target Language"), selection: $model.targetLanguage) {
          ForEach(model.availableLanguages) { language in
            Text(language.displayName).tag(language)
          }
        }
        LabeledContent(
          L10n.string("Session History"),
          value: "\(model.history.count) / \(TranslateModel.maxHistoryCount)")
        Button(L10n.string("Clear Session History"), role: .destructive) {
          model.clearHistory()
        }
        .disabled(model.history.isEmpty)
        Text(
          L10n.string(
            "100% offline using Apple's native Translation framework and system dictionaries. No text is sent over the network, the clipboard is read only when you click Translate Clipboard, and history is kept only in memory until the plugin stops."
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
  }
#endif
