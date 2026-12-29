import NotchTestSupport

@testable import PluginTimers

extension TestClock {
  var timeSource: TimeSource {
    TimeSource(
      now: { self.now },
      sleep: { try await self.sleep($0) }
    )
  }
}
