#if os(macOS)
  import SwiftUI

  /// The expanded tab of the Breaks plugin: one segmented switch between the two sections.
  struct BreaksView: View {
    enum Section: Hashable {
      case eyes
      case movement
    }

    @Bindable var eye: EyeBreakModel
    @Bindable var movement: MovementModel
    @State private var section: Section

    init(eye: EyeBreakModel, movement: MovementModel) {
      self.eye = eye
      self.movement = movement
      _section = State(initialValue: movement.state.isDue ? .movement : .eyes)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Picker("Section", selection: $section) {
          Text("Eyes").tag(Section.eyes)
          Text("Movement").tag(Section.movement)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()

        switch section {
        case .eyes: EyeBreakView(model: eye)
        case .movement: MovementView(model: movement)
        }
      }
    }
  }
#endif
