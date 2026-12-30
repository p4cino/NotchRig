import Foundation
import NotchTestSupport
import PluginMediaCore
import Testing

#if canImport(CoreAudio)
  @testable import PluginEqualizer
  @testable import PluginPerAppAudio

  /// Per-App Audio announces the process objects it taps and the Equalizer leaves them out of its
  /// own tap. The two plugins cannot import each other, so they meet through `NotificationCenter`.
  /// These tests connect the real sender to the real receiver.
  ///
  /// Serialized: the notifications are process-wide, so two tests running side by side would hear
  /// each other. No other test builds the real publisher or observer; they use fakes.
  @Suite(.serialized)
  @MainActor
  struct AudioTapExclusionContractTests {
    /// What an Equalizer receives, in order. A test suspends in `waitForCount` until the
    /// notification has been delivered, so a lost one fails after the guard instead of hanging.
    @MainActor
    private final class AudioTapExclusionInbox {
      private(set) var received: [Set<UInt32>] = []
      private var observation: (any EqualizerObservation)?

      init() {
        observation = NotificationExcludedProcessObserver().observe { [weak self] ids in
          self?.received.append(ids)
        }
      }

      func waitForCount(_ count: Int) async throws {
        try await waitUntil { received.count >= count }
      }

      func stop() {
        observation?.cancel()
        observation = nil
      }
    }

    @Test func aSetPublishedByPerAppAudioReachesTheEqualizerSorted() async throws {
      let inbox = AudioTapExclusionInbox()
      let publisher = NotificationPerAppAudioExclusionPublisher()
      defer { publisher.stop() }

      publisher.publish(excludedProcessObjectIDs: [305, 7, 42])
      try await inbox.waitForCount(1)

      #expect(inbox.received == [[7, 42, 305]])
      inbox.stop()
    }

    @Test func anEqualizerThatStartsLaterAsksForTheCurrentSet() async throws {
      let publisher = NotificationPerAppAudioExclusionPublisher()
      defer { publisher.stop() }
      // Nobody listens yet.
      publisher.publish(excludedProcessObjectIDs: [11, 12])

      // Starting the observer posts the request, and the publisher answers it.
      let inbox = AudioTapExclusionInbox()
      try await inbox.waitForCount(1)

      #expect(inbox.received == [[11, 12]])
      inbox.stop()
    }

    @Test func stoppingThePublisherReleasesTheProcessesToTheEqualizer() async throws {
      let inbox = AudioTapExclusionInbox()
      let publisher = NotificationPerAppAudioExclusionPublisher()
      publisher.publish(excludedProcessObjectIDs: [5])
      try await inbox.waitForCount(1)

      publisher.stop()
      try await inbox.waitForCount(2)

      #expect(inbox.received == [[5], []])
      inbox.stop()
    }

    @Test func aCancelledEqualizerObserverHearsNothingMore() async throws {
      let cancelled = AudioTapExclusionInbox()
      let listening = AudioTapExclusionInbox()
      let publisher = NotificationPerAppAudioExclusionPublisher()
      defer { publisher.stop() }
      cancelled.stop()

      publisher.publish(excludedProcessObjectIDs: [9])
      try await listening.waitForCount(1)

      // The cancelled observer was registered first, so it would have been called first.
      #expect(listening.received == [[9]])
      #expect(cancelled.received.isEmpty)
      listening.stop()
    }
  }
#endif

/// The part of the contract that needs no Core Audio, so it also runs where the platform code does
/// not.
struct AudioTapExclusionChannelTests {
  @Test func theNamesAreTheOnesBothPluginsShip() {
    // Pinned: a change of either name changes the contract between two plugins.
    #expect(
      AudioTapExclusionChannel.changedNotification.rawValue
        == "dev.notchrig.audio.perAppTappedProcesses")
    #expect(
      AudioTapExclusionChannel.requestNotification.rawValue
        == "dev.notchrig.audio.requestPerAppTappedProcesses")
    #expect(AudioTapExclusionChannel.objectIDsKey == "objectIDs")
  }

  @Test func theChannelRoundTripsAndToleratesAMissingOrForeignPayload() {
    let userInfo = AudioTapExclusionChannel.userInfo(for: [3, 1, 2])
    #expect(userInfo[AudioTapExclusionChannel.objectIDsKey] == [1, 2, 3])
    #expect(AudioTapExclusionChannel.objectIDs(from: userInfo) == [1, 2, 3])
    #expect(AudioTapExclusionChannel.objectIDs(from: nil).isEmpty)
    #expect(AudioTapExclusionChannel.objectIDs(from: ["objectIDs": "nope"]).isEmpty)
    #expect(AudioTapExclusionChannel.objectIDs(from: ["other": [UInt32(1)]]).isEmpty)
  }
}
