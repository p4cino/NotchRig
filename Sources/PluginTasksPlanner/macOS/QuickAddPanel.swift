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
        if let message {
          Text(message)
            .font(.caption)
            .foregroundStyle(.red)
        }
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

  /// A small text field for changing the title of a task or the text of a note.
  struct TextEditForm: View {
    let initialText: String
    let onSave: (String) -> Void
    var onDone: () -> Void = {}

    @State private var text: String
    @FocusState private var isFocused: Bool

    init(initialText: String, onSave: @escaping (String) -> Void, onDone: @escaping () -> Void) {
      self.initialText = initialText
      self.onSave = onSave
      self.onDone = onDone
      _text = State(initialValue: initialText)
    }

    var body: some View {
      HStack(spacing: 8) {
        TextField("Text", text: $text)
          .textFieldStyle(.plain)
          .focused($isFocused)
          .onSubmit(save)
        Button("Save", action: save)
          .keyboardShortcut(.defaultAction)
      }
      .onAppear { isFocused = true }
    }

    private func save() {
      onSave(text)
      onDone()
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
