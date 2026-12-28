import Foundation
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
    /// What an Equalizer receives, kept in order and as a stream a test can await. Nothing here
    /// sleeps: the test suspends until the notification has been delivered.
    @MainActor
    private final class AudioTapExclusionInbox {
      private(set) var received: [Set<UInt32>] = []
      let sets: AsyncStream<Set<UInt32>>
      var observation: (any EqualizerObservation)?

      init() {
        let (stream, continuation) = AsyncStream<Set<UInt32>>.makeStream()
        sets = stream
        observation = NotificationExcludedProcessObserver().observe { [weak self] ids in
          self?.received.append(ids)
          continuation.yield(ids)
        }
      }

      func stop() {
        observation?.cancel()
        observation = nil
      }
    }

    @Test func aSetPublishedByPerAppAudioReachesTheEqualizerSorted() async {
      let inbox = AudioTapExclusionInbox()
      let publisher = NotificationPerAppAudioExclusionPublisher()
      defer { publisher.stop() }
      var arrivals = inbox.sets.makeAsyncIterator()

      publisher.publish(excludedProcessObjectIDs: [305, 7, 42])

      #expect(await arrivals.next() == [7, 42, 305])
      inbox.stop()
    }

    @Test func anEqualizerThatStartsLaterAsksForTheCurrentSet() async {
      let publisher = NotificationPerAppAudioExclusionPublisher()
      defer { publisher.stop() }
      // Nobody listens yet.
      publisher.publish(excludedProcessObjectIDs: [11, 12])

      // Starting the observer posts the request, and the publisher answers it.
      let inbox = AudioTapExclusionInbox()
      var arrivals = inbox.sets.makeAsyncIterator()

      #expect(await arrivals.next() == [11, 12])
      inbox.stop()
    }

    @Test func stoppingThePublisherReleasesTheProcessesToTheEqualizer() async {
      let inbox = AudioTapExclusionInbox()
      var arrivals = inbox.sets.makeAsyncIterator()
      let publisher = NotificationPerAppAudioExclusionPublisher()
      publisher.publish(excludedProcessObjectIDs: [5])
      #expect(await arrivals.next() == [5])

      publisher.stop()

      #expect(await arrivals.next() == [])
      inbox.stop()
    }

    @Test func aCancelledEqualizerObserverHearsNothingMore() async {
      let cancelled = AudioTapExclusionInbox()
      let listening = AudioTapExclusionInbox()
      var arrivals = listening.sets.makeAsyncIterator()
      let publisher = NotificationPerAppAudioExclusionPublisher()
      defer { publisher.stop() }
      cancelled.stop()

      publisher.publish(excludedProcessObjectIDs: [9])

      // The cancelled observer was registered first, so it would have been called first.
      #expect(await arrivals.next() == [9])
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
        == "dev.notchhub.audio.perAppTappedProcesses")
    #expect(
      AudioTapExclusionChannel.requestNotification.rawValue
        == "dev.notchhub.audio.requestPerAppTappedProcesses")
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
