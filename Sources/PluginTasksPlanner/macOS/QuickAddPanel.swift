#if os(macOS)
  import AppKit
  import SwiftUI

  /// Text field for a new task or note: the content of the popover in the notch and of the panel
  /// that the Command Palette opens.
  struct QuickAddForm: View {
    let kind: QuickAddKind
    let submit: (_ text: String, _ target: QuickAddTarget) -> QuickAddOutcome
    var onAccepted: () -> Void = {}

    @State private var text = ""
    @State private var target = QuickAddTarget.inbox
    @State private var message: String?
    @FocusState private var isFocused: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: kind == .task ? "checklist" : "note.text")
            .foregroundStyle(.secondary)
          TextField(kind == .task ? "New task" : "New note", text: $text)
            .textFieldStyle(.plain)
            .font(.title3)
            .focused($isFocused)
            .onSubmit(commit)
        }
        if kind == .task {
          Picker("Add to", selection: $target) {
            Text("Inbox").tag(QuickAddTarget.inbox)
            Text("Today").tag(QuickAddTarget.today)
            Text("Tomorrow").tag(QuickAddTarget.tomorrow)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
        }
        // Always there, so that a message never changes the size of the popover or the panel.
        Text(message ?? " ")
          .font(.caption)
          .foregroundStyle(.red)
          .lineLimit(1)
      }
      .onAppear { isFocused = true }
      .onChange(of: text) { message = nil }
    }

    private func commit() {
      switch submit(text, target) {
      case .accepted:
        text = ""
        message = nil
        onAccepted()
      case .rejected(let reason):
        message = reason
      }
    }
  }

  /// A small editor for the title of a task or the text of a note. It stays open, with the reason,
  /// when the change is refused, so that what was typed is not lost.
  struct TextEditForm: View {
    let initialText: String
    var isMultiline = false
    /// Returns why the change was refused, or `nil` if it was saved.
    let onSave: (String) -> String?
    let onDone: () -> Void

    @State private var text: String
    @State private var message: String?
    @FocusState private var isFocused: Bool

    init(
      initialText: String,
      isMultiline: Bool = false,
      onSave: @escaping (String) -> String?,
      onDone: @escaping () -> Void
    ) {
      self.initialText = initialText
      self.isMultiline = isMultiline
      self.onSave = onSave
      self.onDone = onDone
      _text = State(initialValue: initialText)
    }

    var body: some View {
      VStack(alignment: .trailing, spacing: 6) {
        if isMultiline {
          TextEditor(text: $text)
            .font(.body)
            .focused($isFocused)
            .frame(height: 96)
        } else {
          TextField("Text", text: $text)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .onSubmit(save)
        }
        HStack {
          Text(message ?? " ")
            .font(.caption)
            .foregroundStyle(.red)
            .lineLimit(1)
          Spacer(minLength: 8)
          Button("Save", action: save)
            .keyboardShortcut(.defaultAction)
        }
      }
      .onAppear { isFocused = true }
      .onChange(of: text) { message = nil }
    }

    private func save() {
      if let reason = onSave(text) {
        message = reason
      } else {
        onDone()
      }
    }
  }

  /// Floating field that the Command Palette's "Add Task…" and "Add Note…" open.
  ///
  /// A palette command has no text input, so this small panel takes the keyboard as `NotchPanel`
  /// does for the palette: borderless and non-activating, so the app the user came from keeps
  /// focus. It closes on Escape, on submit and when it loses focus.
  @MainActor
  final class QuickAddPanelPresenter: QuickAddPresenting {
    private static let width: CGFloat = 380

    private var panel: QuickAddPanel?

    func present(
      _ kind: QuickAddKind,
      submit: @escaping @MainActor (_ text: String, _ target: QuickAddTarget) -> QuickAddOutcome
    ) {
      dismiss()
      let panel = QuickAddPanel()
      let form = QuickAddForm(
        kind: kind, submit: submit, onAccepted: { [weak self] in self?.dismiss() }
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
      guard let panel else { return }
      self.panel = nil
      panel.onClose = {}
      panel.orderOut(nil)
    }

    /// Centered near the top of the screen that the pointer is on.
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

  private final class QuickAddPanel: NSPanel {
    var onClose: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
      super.init(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: true)
      level = .floating
      collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      backgroundColor = .clear
      isOpaque = false
      hasShadow = true
      // What the user types here is private, so screen capture does not see it.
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
      onClose()
    }
  }
#endif
