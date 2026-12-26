#if os(macOS)
  import CoreTransferable
  import Foundation

  /// A task being dragged to a day, inside the planner.
  ///
  /// It travels as text that only this process can read, so dragging a task out of the notch
  /// offers nothing to other apps. The planner's drop targets accept this type and nothing else:
  /// not files, so they never take part in the notch's file-drop routing, and not text from
  /// elsewhere, which fails to decode.
  struct TaskDragItem: Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
      ProxyRepresentation(
        exporting: { TaskDragPayload.encode($0.id) },
        importing: { text in
          guard let id = TaskDragPayload.decode(text) else {
            throw CocoaError(.coderInvalidValue)
          }
          return TaskDragItem(id: id)
        }
      )
      .visibility(.ownProcess)
    }
  }

  extension TasksPlannerModel {
    /// Schedules dropped tasks. Returns whether any task moved.
    func drop(_ items: [TaskDragItem], on day: PlannerDay?) -> Bool {
      var moved = false
      attempt {
        for item in items {
          try schedule(item.id, on: day)
          moved = true
        }
      }
      return moved
    }
  }
#endif
