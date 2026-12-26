#if os(macOS)
  import AppKit
  import SwiftUI

  /// Borderless, non-activating pop-out input panel for offline translation.
  ///
  /// Hidden from screen capture (`sharingType = .none`). Clears input text and the undo stack
  /// on both submit and dismiss/`stop()` so sensitive text is not retained in memory.
  @MainActor
  final class MacTranslateInputPanelPresenter: TranslateInputPanelPresenter {
    private static let width: CGFloat = 420
    private var panel: TranslateFloatingPanel?
    private weak var activeTextView: NSTextView?

    func present(
      initialText: String,
      source: TranslationLanguage,
      target: TranslationLanguage,
      onSubmit: @escaping @MainActor (String) -> Void
    ) {
      dismiss()
      let panel = TranslateFloatingPanel()
      let form = TranslateInputForm(
        initialText: initialText,
        source: source,
        target: target,
        onTextViewReady: { [weak self] textView in
          self?.activeTextView = textView
        },
        onSubmit: { [weak self] text in
          self?.clearTextViewAndUndo()
          self?.dismiss()
          onSubmit(text)
        },
        onCancel: { [weak self] in
          self?.dismiss()
        }
      )
      .padding(14)
      .frame(width: Self.width)
      .background(.regularMaterial, in: .rect(cornerRadius: 14))

      let hosting = NSHostingView(rootView: form)
      panel.contentView = hosting
      panel.setContentSize(hosting.fittingSize)
      panel.onClose = { [weak self] in self?.dismiss() }
      position(panel)
      self.panel = panel
      panel.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
      if let panel {
        if let textView = panel.firstResponder as? NSTextView {
          textView.string = ""
          textView.undoManager?.removeAllActions()
        }
        if let fieldEditor = panel.fieldEditor(false, for: nil) as? NSTextView {
          fieldEditor.string = ""
          fieldEditor.undoManager?.removeAllActions()
        }
      }
      clearTextViewAndUndo()
      guard let panel else { return }
      self.panel = nil
      panel.onClose = {}
      panel.contentView = nil
      panel.orderOut(nil)
    }

    private func clearTextViewAndUndo() {
      if let textView = activeTextView {
        textView.string = ""
        textView.undoManager?.removeAllActions()
      }
      activeTextView = nil
    }

    private func position(_ panel: NSPanel) {
      let pointer = NSEvent.mouseLocation
      let screen =
        NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        ?? NSScreen.screens.first
      guard let frame = screen?.visibleFrame else { return }
      let size = panel.frame.size
      panel.setFrameOrigin(
        CGPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 80))
    }
  }

  private final class TranslateFloatingPanel: NSPanel {
    var onClose: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
      super.init(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
      )
      level = .floating
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      hasShadow = true
      sharingType = .none
      hidesOnDeactivate = false
      isReleasedWhenClosed = false
      animationBehavior = .none
    }

    override func cancelOperation(_ sender: Any?) {
      onClose()
    }

    override func resignKey() {
      super.resignKey()
      // Avoid dismissing while an input method (CJK/IME) candidate panel is active.
      if let textView = firstResponder as? NSTextView, textView.hasMarkedText() {
        return
      }
      onClose()
    }
  }

  private struct TranslateInputForm: View {
    let source: TranslationLanguage
    let target: TranslationLanguage
    let onTextViewReady: (NSTextView) -> Void
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var text: String
    @FocusState private var isFocused: Bool

    init(
      initialText: String,
      source: TranslationLanguage,
      target: TranslationLanguage,
      onTextViewReady: @escaping (NSTextView) -> Void,
      onSubmit: @escaping (String) -> Void,
      onCancel: @escaping () -> Void
    ) {
      self.source = source
      self.target = target
      self.onTextViewReady = onTextViewReady
      self.onSubmit = onSubmit
      self.onCancel = onCancel
      _text = State(initialValue: initialText)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: "translate")
            .foregroundStyle(.secondary)
          Text("\(source.displayName) → \(target.displayName)")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
          Spacer()
          Text("Offline")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }

        TextField("Type text to translate…", text: $text, axis: .vertical)
          .textFieldStyle(.plain)
          .lineLimit(1...5)
          .font(.body)
          .focused($isFocused)
          .onSubmit(submit)

        HStack {
          Spacer()
          Button("Cancel", action: cancel)
            .keyboardShortcut(.cancelAction)
          Button("Translate", action: submit)
            .keyboardShortcut(.defaultAction)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .onAppear {
        isFocused = true
        if let fieldEditor = NSApp.keyWindow?.firstResponder as? NSTextView {
          onTextViewReady(fieldEditor)
        }
      }
    }

    private func submit() {
      let submitted = text
      text = ""
      if let fieldEditor = NSApp.keyWindow?.firstResponder as? NSTextView {
        fieldEditor.string = ""
        fieldEditor.undoManager?.removeAllActions()
      }
      onSubmit(submitted)
    }

    private func cancel() {
      text = ""
      if let fieldEditor = NSApp.keyWindow?.firstResponder as? NSTextView {
        fieldEditor.string = ""
        fieldEditor.undoManager?.removeAllActions()
      }
      onCancel()
    }
  }
#endif
