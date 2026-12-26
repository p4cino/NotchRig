import Foundation
import Testing

@testable import NotchCore

extension DisplayMetrics {
  /// 14-inch MacBook Pro at its default resolution.
  static let macBook = Self(
    id: 1,
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    safeAreaTop: 32,
    auxiliaryLeftWidth: 663,
    auxiliaryRightWidth: 664,
    menuBarHeight: 33,
    isBuiltIn: true
  )
  /// Placed left of and above the MacBook, so its origin is negative.
  static let external = Self(
    id: 2,
    frame: CGRect(x: -2560, y: 200, width: 2560, height: 1440),
    menuBarHeight: 30
  )
}

struct NotchGeometryTests {
  private let notch = NotchGeometry(display: .macBook)
  private let pill = NotchGeometry(display: .external)

  @Test func detectsStyleFromCameraHousing() {
    #expect(notch.style == .notch)
    #expect(notch.obscuredWidth == 185)
    #expect(notch.obscuredHeight == 32)
    #expect(pill.style == .pill)
    #expect(pill.obscuredWidth == 0)
    #expect(pill.obscuredHeight == 0)
  }

  @Test func idleNotchMatchesCameraHousingExactly() {
    #expect(
      notch.compactFrame(hasActivities: false) == CGRect(x: 663, y: 950, width: 185, height: 32))
  }

  @Test func activitiesWidenNotchEquallyOnBothSides() {
    let idle = notch.compactFrame(hasActivities: false)
    let active = notch.compactFrame(hasActivities: true)

    #expect(active.width > idle.width)
    #expect(active.midX == idle.midX)
    #expect(active.minY == idle.minY)
    #expect(active.maxY == idle.maxY)
  }

  @Test func pillFloatsBelowTopEdgeAndFitsMenuBar() {
    let frame = pill.compactFrame(hasActivities: true)

    #expect(frame.midX == DisplayMetrics.external.frame.midX)
    #expect(frame.maxY < DisplayMetrics.external.frame.maxY)
    #expect(frame.height < DisplayMetrics.external.menuBarHeight)
  }

  @Test func pillStaysUsableWithHiddenMenuBar() {
    let display = DisplayMetrics(id: 3, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    #expect(NotchGeometry(display: display).compactFrame(hasActivities: false).height == 22)
  }

  @Test func expandedNotchLeavesRoomForCameraHousing() {
    #expect(notch.expandedFrame.maxY == DisplayMetrics.macBook.frame.maxY)
    #expect(notch.expandedFrame.height == pill.expandedFrame.height + 32)
  }

  @Test func activitiesNeverMoveExpandedContent() {
    #expect(notch.expandedFrame(hasActivities: true) == notch.expandedFrame)

    let active = pill.expandedFrame(hasActivities: true)
    #expect(active.height > pill.expandedFrame.height)
    #expect(active.maxY == pill.expandedFrame.maxY)
    #expect(active.width == pill.expandedFrame.width)
    #expect(pill.canvasFrame.contains(active))
  }

  @Test(arguments: [DisplayMetrics.macBook, .external])
  func everyFrameStaysOnItsDisplay(display: DisplayMetrics) {
    let geometry = NotchGeometry(display: display)
    for frame in [
      geometry.compactFrame(hasActivities: false),
      geometry.compactFrame(hasActivities: true),
      geometry.expandedFrame,
      geometry.expandedFrame(hasActivities: true),
    ] {
      #expect(display.frame.contains(frame))
    }
  }

  @Test func shrinksToFitSmallDisplay() {
    let display = DisplayMetrics(id: 4, frame: CGRect(x: 0, y: 0, width: 400, height: 180))
    let frame = NotchGeometry(display: display).expandedFrame

    #expect(display.frame.contains(frame))
    #expect(frame.width == 368)
  }

  @Test func clampsNarrowAndAsymmetricNotchedDisplayInsideBounds() {
    let display = DisplayMetrics(
      id: 5,
      frame: CGRect(x: 0, y: 0, width: 400, height: 300),
      safeAreaTop: 32,
      auxiliaryLeftWidth: 40,
      auxiliaryRightWidth: 260,
      menuBarHeight: 33,
      isBuiltIn: true
    )
    let geometry = NotchGeometry(display: display)
    let active = geometry.compactFrame(hasActivities: true)
    let expanded = geometry.expandedFrame

    #expect(display.frame.contains(active))
    #expect(active.midX == display.cameraHousing?.midX)
    #expect(active.width == 180)
    #expect(display.frame.contains(expanded))
  }

  @Test func handlesDegenerateDisplayMetricsSafely() {
    let oversizedHousing = DisplayMetrics(
      id: 6,
      frame: CGRect(x: 0, y: 0, width: 100, height: 20),
      safeAreaTop: 32,
      auxiliaryLeftWidth: 20,
      auxiliaryRightWidth: 20
    )
    #expect(oversizedHousing.cameraHousing == nil)

    let tiny = DisplayMetrics(id: 7, frame: CGRect(x: 0, y: 0, width: 10, height: 2))
    let expanded = NotchGeometry(display: tiny).expandedFrame
    #expect(expanded.width >= 0)
    #expect(expanded.height >= 0)
  }
}

struct DisplayPolicyTests {
  private let displays = [DisplayMetrics.macBook, .external]

  private func hostID(_ policy: DisplayPolicy, pointer: CGPoint = .zero) -> UInt32? {
    policy.display(among: displays, pointer: pointer)?.id
  }

  @Test func followsPointerAcrossDisplays() {
    #expect(hostID(.followActiveDisplay, pointer: CGPoint(x: 700, y: 500)) == 1)
    #expect(hostID(.followActiveDisplay, pointer: CGPoint(x: -1, y: 500)) == 2)
  }

  @Test func countsTopEdgeAsPartOfDisplay() {
    #expect(hostID(.followActiveDisplay, pointer: CGPoint(x: -1280, y: 1640)) == 2)
    #expect(hostID(.followActiveDisplay, pointer: CGPoint(x: 756, y: 982)) == 1)
  }

  @Test func keepsOuterBottomAndRightEdgesOnTheirDisplay() {
    #expect(hostID(.followActiveDisplay, pointer: CGPoint(x: -1280, y: 200)) == 2)
    #expect(hostID(.followActiveDisplay, pointer: CGPoint(x: 1512, y: 500)) == 1)

    // On a vertical seam, the lower display's top edge still wins over the upper display's bottom.
    let upper = DisplayMetrics(id: 3, frame: CGRect(x: 0, y: 982, width: 2560, height: 1440))
    let stacked = [DisplayMetrics.macBook, upper]
    #expect(
      DisplayPolicy.followActiveDisplay.display(among: stacked, pointer: CGPoint(x: 756, y: 982))?
        .id == 1)
    #expect(
      DisplayPolicy.followActiveDisplay.display(among: stacked, pointer: CGPoint(x: 2000, y: 982))?
        .id == 3)
  }

  @Test func fallsBackToPrimaryWhenPointerIsOffscreen() {
    #expect(hostID(.followActiveDisplay, pointer: CGPoint(x: 9999, y: 9999)) == 1)
  }

  @Test func pinnedPoliciesIgnorePointer() {
    let onExternal = CGPoint(x: -1280, y: 900)
    #expect(hostID(.builtInDisplay, pointer: onExternal) == 1)
    #expect(hostID(.primaryDisplay, pointer: onExternal) == 1)
  }

  @Test func builtInPolicySurvivesClosedLid() {
    let onlyExternal = [DisplayMetrics.external]
    #expect(DisplayPolicy.builtInDisplay.display(among: onlyExternal, pointer: .zero)?.id == 2)
    #expect(DisplayPolicy.builtInDisplay.display(among: [], pointer: .zero) == nil)
  }

  @Test func defaultStableIDFallsBackToNumericID() {
    #expect(DisplayMetrics.macBook.stableID == "1")
    #expect(DisplayMetrics.external.stableID == "2")
    #expect(DisplayMetrics.macBook.name == "")
  }

  @Test func pinnedPolicySelectsExactDisplayRegardlessOfPointer() {
    let builtIn = DisplayMetrics(
      id: 1,
      frame: DisplayMetrics.macBook.frame,
      isBuiltIn: true,
      stableID: "UUID-BUILTIN",
      name: "Built-in"
    )
    let external = DisplayMetrics(
      id: 2,
      frame: DisplayMetrics.external.frame,
      stableID: "UUID-EXTERNAL",
      name: "Studio Display"
    )
    let list = [builtIn, external]

    #expect(
      DisplayPolicy.pinned("UUID-EXTERNAL").display(
        among: list, pointer: CGPoint(x: 700, y: 500)
      )?.stableID == "UUID-EXTERNAL")
    #expect(
      DisplayPolicy.pinned("UUID-BUILTIN").display(
        among: list, pointer: CGPoint(x: -1280, y: 900)
      )?.stableID == "UUID-BUILTIN")
  }

  @Test func pinnedPolicySurvivesDirectDisplayIDChange() {
    let reconnected = DisplayMetrics(
      id: 99,
      frame: DisplayMetrics.external.frame,
      stableID: "UUID-EXTERNAL",
      name: "Studio Display"
    )
    let list = [DisplayMetrics.macBook, reconnected]

    let picked = DisplayPolicy.pinned("UUID-EXTERNAL").display(
      among: list, pointer: CGPoint(x: 700, y: 500))
    #expect(picked?.id == 99)
    #expect(picked?.stableID == "UUID-EXTERNAL")
  }

  @Test func pinnedPolicyFallsBackToPrimaryWhenDisconnectedOrNilWhenEmpty() {
    let policy = DisplayPolicy.pinned("UUID-MISSING")
    #expect(policy.display(among: displays, pointer: CGPoint(x: -1280, y: 900))?.id == 1)
    #expect(policy.display(among: [], pointer: .zero) == nil)
  }
}
