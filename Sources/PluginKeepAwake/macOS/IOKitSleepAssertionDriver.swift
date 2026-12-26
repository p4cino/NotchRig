#if os(macOS)
  import Foundation
  import IOKit.pwr_mgt

  /// Acquires real IOKit power assertions paired with `ProcessInfo` activity tokens.
  @MainActor
  final class IOKitSleepAssertionDriver: SleepAssertionDriver {
    func acquire(mode: KeepAwakeMode, reason: String) throws -> any SleepAssertionToken {
      let assertionType =
        (mode == .preventDisplaySleep
        ? kIOPMAssertionTypePreventUserIdleDisplaySleep
        : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
      var assertionID: IOPMAssertionID = 0
      let status = IOPMAssertionCreateWithName(
        assertionType,
        IOPMAssertionLevel(kIOPMAssertionLevelOn),
        reason as CFString,
        &assertionID
      )
      guard status == kIOReturnSuccess else {
        throw SleepAssertionError.creationFailed(code: status)
      }
      let activityOptions: ProcessInfo.ActivityOptions =
        mode == .preventDisplaySleep ? .idleDisplaySleepDisabled : .idleSystemSleepDisabled
      let processActivity = ProcessInfo.processInfo.beginActivity(
        options: activityOptions,
        reason: reason
      )
      return IOKitSleepAssertionToken(
        assertionID: assertionID,
        processActivity: processActivity
      )
    }
  }

  @MainActor
  private final class IOKitSleepAssertionToken: SleepAssertionToken {
    private var assertionID: IOPMAssertionID?
    private var processActivity: (any NSObjectProtocol)?

    init(assertionID: IOPMAssertionID, processActivity: any NSObjectProtocol) {
      self.assertionID = assertionID
      self.processActivity = processActivity
    }

    isolated deinit {
      release()
    }

    func release() {
      if let id = assertionID {
        assertionID = nil
        IOPMAssertionRelease(id)
      }
      if let activity = processActivity {
        processActivity = nil
        ProcessInfo.processInfo.endActivity(activity)
      }
    }
  }
#endif
