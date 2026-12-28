import Foundation
import Testing

@testable import PluginDisks

struct DisksLogicTests {
  // MARK: Filtering

  @Test func listsExternalDrivesAndCards() {
    let listed = DiskFilter.listed(
      [.backup, .stick, .sdCard], preferences: DiskPreferences())
    #expect(listed.map(\.name) == ["Backup", "SD", "STICK"])
  }

  @Test func skipsSystemAndInternalFixedVolumes() {
    let preferences = DiskPreferences()
    #expect(!DiskFilter.shouldList(.boot, preferences: preferences))
    #expect(!DiskFilter.shouldList(.internalData, preferences: preferences))
    for path in ["/System/Volumes/Data", "/private/var/vm", "/System/Volumes/Preboot"] {
      let volume = DiskVolume(mountPath: path, name: "x", isInternal: false, isEjectable: true)
      #expect(DiskFilter.isSystemVolume(volume), "\(path)")
      #expect(!DiskFilter.shouldList(volume, preferences: preferences))
    }
  }

  @Test func aPathThatMerelyStartsLikeASystemPathIsNotSystem() {
    let volume = DiskVolume(mountPath: "/Volumes/Systematic", name: "Systematic")
    #expect(!DiskFilter.isSystemVolume(volume))
    #expect(DiskFilter.shouldList(volume, preferences: DiskPreferences()))
  }

  @Test func networkSharesAndImagesNeedTheirSetting() {
    var preferences = DiskPreferences()
    #expect(!DiskFilter.shouldList(.share, preferences: preferences))
    #expect(!DiskFilter.shouldList(.image, preferences: preferences))

    preferences.includesNetworkVolumes = true
    #expect(DiskFilter.shouldList(.share, preferences: preferences))
    #expect(!DiskFilter.shouldList(.image, preferences: preferences))

    preferences.includesDiskImages = true
    #expect(DiskFilter.shouldList(.image, preferences: preferences))
  }

  @Test func theBootVolumeIsNeverListedEvenWithEverySettingOn() {
    var preferences = DiskPreferences()
    preferences.includesNetworkVolumes = true
    preferences.includesDiskImages = true
    #expect(!DiskFilter.shouldList(.boot, preferences: preferences))
  }

  @Test func orderIsByNameThenMountPoint() {
    let a = DiskVolume(mountPath: "/Volumes/B 1", name: "Disk")
    let b = DiskVolume(mountPath: "/Volumes/A 1", name: "disk")
    let c = DiskVolume(mountPath: "/Volumes/Z", name: "Archive")
    #expect(
      DiskFilter.listed([a, b, c], preferences: DiskPreferences()).map(\.mountPath)
        == ["/Volumes/Z", "/Volumes/A 1", "/Volumes/B 1"])
  }

  // MARK: Volume model

  @Test func usedSpaceAndFraction() {
    #expect(DiskVolume.backup.usedBytes == 412_000_000_000)
    #expect(abs((DiskVolume.backup.usedFraction ?? 0) - 0.412) < 0.0001)
  }

  @Test func inconsistentOrMissingCapacitiesAreUnknown() {
    let moreFreeThanTotal = DiskVolume(
      mountPath: "/Volumes/X", name: "X", totalBytes: 100, availableBytes: 200)
    #expect(moreFreeThanTotal.usedBytes == nil)
    #expect(moreFreeThanTotal.usedFraction == nil)
    let zeroTotal = DiskVolume(mountPath: "/Volumes/X", name: "X", totalBytes: 0, availableBytes: 0)
    #expect(zeroTotal.totalBytes == nil)
    #expect(zeroTotal.usedFraction == nil)
    let negative = DiskVolume(mountPath: "/Volumes/X", name: "X", availableBytes: -5)
    #expect(negative.availableBytes == nil)
  }

  @Test func displayNameFallsBackToThePathThenToUntitled() {
    #expect(DiskVolume(mountPath: "/Volumes/Cam Card", name: "  ").displayName == "Cam Card")
    #expect(DiskVolume(mountPath: "/", name: "").displayName == "Untitled")
    #expect(DiskVolume(mountPath: "/Volumes/X", name: " Photos ").displayName == "Photos")
  }

  // MARK: Formatting

  @Test(arguments: [
    (Int64(0), "0 B"), (999, "999 B"), (1_000, "1 KB"), (1_500, "1.5 KB"),
    (999_499, "999 KB"), (999_500, "1 MB"), (512_000_000, "512 MB"),
    (9_940_000_000, "9.9 GB"), (30_500_000_000, "31 GB"), (588_000_000_000, "588 GB"),
    (1_500_000_000_000, "1.5 TB"), (-4, "0 B"),
  ])
  func formatsBytesInDecimalUnits(count: Int64, expected: String) {
    #expect(DiskFormatting.bytes(count) == expected)
  }

  @Test func detailLeavesOutWhatIsUnknown() {
    #expect(DiskFormatting.detail(.backup) == "ExFAT · 412 GB used · 588 GB free")
    let bare = DiskVolume(mountPath: "/Volumes/X", name: "X")
    #expect(DiskFormatting.detail(bare) == "")
    let onlyFree = DiskVolume(mountPath: "/Volumes/X", name: "X", availableBytes: 2_000_000_000)
    #expect(DiskFormatting.detail(onlyFree) == "2 GB free")
  }

  @Test func symbolsFollowTheKindOfVolume() {
    #expect(DiskFormatting.symbol(for: .share) == "network")
    #expect(DiskFormatting.symbol(for: .image) == "opticaldiscdrive")
    #expect(DiskFormatting.symbol(for: .sdCard) == "sdcard")
    #expect(DiskFormatting.symbol(for: .stick) == "externaldrive.badge.plus")
    #expect(DiskFormatting.symbol(for: .backup) == "externaldrive")
  }

  // MARK: Activity content

  @Test func connectedActivityShowsNameAndFreeSpace() {
    let activity = DiskActivities.connected(.backup)
    #expect(activity.title == "Backup connected")
    #expect(activity.content == .text("588 GB free"))
    #expect(activity.key == "connected./Volumes/Backup")
  }

  @Test func connectedActivityWithoutCapacityJustSaysConnected() {
    let activity = DiskActivities.connected(DiskVolume(mountPath: "/Volumes/X", name: "X"))
    #expect(activity.content == .text("Connected"))
  }

  @Test func safeToRemoveActivity() {
    let activity = DiskActivities.safeToRemove(.stick)
    #expect(activity.title == "STICK ejected")
    #expect(activity.content == .text("Safe to remove"))
  }

  // MARK: Eject result mapping

  @Test func failureUsesTheErrorText() {
    #expect(
      DiskEjectOutcome.failure(from: DisksBusyError())
        == .failed("The disk is in use by another application."))
  }

  @Test func failureAddsADistinctReason() {
    let error = NSError(
      domain: NSCocoaErrorDomain, code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: "The volume could not be ejected.",
        NSLocalizedFailureReasonErrorKey: "A file is open.",
      ])
    #expect(
      DiskEjectOutcome.failure(from: error)
        == .failed("The volume could not be ejected. A file is open."))
  }

  @Test func failureDoesNotRepeatTheReason() {
    let error = NSError(
      domain: NSCocoaErrorDomain, code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: "Busy: a file is open.",
        NSLocalizedFailureReasonErrorKey: "a file is open",
      ])
    #expect(DiskEjectOutcome.failure(from: error) == .failed("Busy: a file is open."))
  }

  @Test func failureWithoutTextFallsBack() {
    let error = NSError(
      domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "  "])
    #expect(DiskEjectOutcome.failure(from: error) == .failed(DiskEjectOutcome.fallbackFailure))
  }

  @Test func longFailureTextIsTruncated() {
    let error = NSError(
      domain: "x", code: 1,
      userInfo: [NSLocalizedDescriptionKey: String(repeating: "a", count: 500)])
    guard case .failed(let message) = DiskEjectOutcome.failure(from: error) else {
      Issue.record("expected a failure")
      return
    }
    #expect(message.count == DiskEjectOutcome.maxMessageLength)
    #expect(message.hasSuffix("…"))
  }

  // MARK: Preferences

  @Test func preferencesDecodeToleratesMissingAndBadValues() throws {
    let json = Data(#"{"includesNetworkVolumes": true, "showsConnectActivity": "yes"}"#.utf8)
    let decoded = try JSONDecoder().decode(DiskPreferences.self, from: json)
    #expect(decoded.includesNetworkVolumes)
    #expect(decoded.showsConnectActivity)
    #expect(!decoded.includesDiskImages)
  }

  @Test func preferencesRoundTrip() throws {
    var preferences = DiskPreferences()
    preferences.includesDiskImages = true
    preferences.showsConnectActivity = false
    let decoded = try JSONDecoder().decode(
      DiskPreferences.self, from: JSONEncoder().encode(preferences))
    #expect(decoded == preferences)
  }
}
