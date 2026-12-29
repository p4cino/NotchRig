import Foundation
import NotchTestSupport
import Testing

@testable import PluginTasksPlanner

struct PlannerBoardTests {
  private let today = PlannerDay(2026, 1, 14)
  private let done = Date(timeIntervalSinceReferenceDate: 1000)

  private func board(_ tasks: [PlannerTask]) -> PlannerBoard {
    PlannerBoard(tasks: tasks, today: today)
  }

  @Test func inboxHoldsOpenUnscheduledTasksInOrder() {
    let board = board([
      .stub("third", position: 3),
      .stub("first", position: 1),
      .stub("scheduled", day: today, position: 0),
      .stub("finished", done: done, position: 0),
      .stub("second", position: 2),
    ])
    #expect(board.inbox.map(\.title) == ["first", "second", "third"])
  }

  @Test func tasksWithTheSamePositionKeepTheirCreationOrder() {
    let early = PlannerTask.stub("early", created: Date(timeIntervalSinceReferenceDate: 1))
    let late = PlannerTask.stub("late", created: Date(timeIntervalSinceReferenceDate: 2))
    #expect(board([late, early]).inbox.map(\.title) == ["early", "late"])
  }

  @Test func overdueMeansOpenAndScheduledBeforeToday() {
    let board = board([
      .stub("yesterday", day: PlannerDay(2026, 1, 13)),
      .stub("last week", day: PlannerDay(2026, 1, 7)),
      .stub("today", day: today),
      .stub("tomorrow", day: PlannerDay(2026, 1, 15)),
      .stub("done yesterday", day: PlannerDay(2026, 1, 13), done: done),
    ])
    #expect(board.overdue.map(\.title) == ["last week", "yesterday"])
  }

  @Test func aDayListsOpenTasksThenFinishedOnesNewestFirst() {
    let board = board([
      .stub("done early", day: today, done: Date(timeIntervalSinceReferenceDate: 10)),
      .stub("b", day: today, position: 2),
      .stub("done late", day: today, done: Date(timeIntervalSinceReferenceDate: 20)),
      .stub("a", day: today, position: 1),
      .stub("other day", day: PlannerDay(2026, 1, 15)),
    ])
    #expect(
      board.tasks(on: today).map(\.title) == ["a", "b", "done late", "done early"])
    #expect(board.openCount(on: today) == 2)
    #expect(board.openCount(on: PlannerDay(2026, 1, 15)) == 1)
    #expect(board.openCount(on: PlannerDay(2026, 1, 16)) == 0)
  }

  @Test func finishedInboxTasksLeaveTheInbox() {
    let board = board([
      .stub("old", done: Date(timeIntervalSinceReferenceDate: 1)),
      .stub("new", done: Date(timeIntervalSinceReferenceDate: 2)),
      .stub("open"),
    ])
    #expect(board.inbox.map(\.title) == ["open"])
    #expect(board.doneInbox.map(\.title) == ["new", "old"])
  }

  @Test func positionsAppendAndPrependPerBucket() {
    let board = board([
      .stub("inbox", position: 5),
      .stub("day", day: today, position: 2),
    ])
    #expect(board.endPosition(of: nil) == 6)
    #expect(board.startPosition(of: nil) == 4)
    #expect(board.endPosition(of: today) == 3)
    #expect(board.startPosition(of: today) == 1)
    #expect(board.endPosition(of: PlannerDay(2026, 2, 1)) == 1)
  }

  @Test func inputIsTrimmedAndBounded() throws {
    #expect(try PlannerInput.title("  buy milk \n") == "buy milk")
    #expect(try PlannerInput.title("a\nb") == "a b")
    #expect(throws: PlannerError.empty) { try PlannerInput.title(" \n\t ") }
    #expect(throws: PlannerError.tooLong) {
      try PlannerInput.title(String(repeating: "x", count: PlannerLimits.titleLength + 1))
    }
    #expect(try PlannerInput.note(" line one\nline two \n") == "line one\nline two")
    #expect(throws: PlannerError.empty) { try PlannerInput.note("") }
    #expect(throws: PlannerError.tooLong) {
      try PlannerInput.note(String(repeating: "x", count: PlannerLimits.noteLength + 1))
    }
  }

  @Test func dragPayloadsOnlyDecodeTheirOwnForm() {
    let id = UUID()
    #expect(TaskDragPayload.decode(TaskDragPayload.encode(id)) == id)
    #expect(TaskDragPayload.decode(id.uuidString) == nil)
    #expect(TaskDragPayload.decode("notchhub.task:not-a-uuid") == nil)
    #expect(TaskDragPayload.decode("hello world") == nil)
    #expect(TaskDragPayload.decode("") == nil)
    #expect(TaskDragPayload.decode("file:///etc/passwd") == nil)
  }
}
