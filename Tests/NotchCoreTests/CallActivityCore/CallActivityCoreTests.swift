import CallActivityCore
import Testing

struct CallActivityCoreTests {
  private let ownPID: Int32 = 4242

  private func client(_ pid: Int32, _ name: String?) -> CallInputClient {
    CallInputClient(processID: pid, bundleID: nil, displayName: name)
  }

  @Test func duplexHeadsetPlaybackProducesNoFalsePositive() {
    let raw = CallRawSignals(inputDeviceRunning: false, inputClients: [], cameraInUse: false)
    let snapshot = CallActivitySnapshot.interpret(raw, ownProcessID: ownPID)
    #expect(snapshot == .idle)
    #expect(!snapshot.isMicrophoneInUse)
    #expect(!snapshot.isActive)
    #expect(snapshot.appName == nil)
  }

  @Test func ownProcessOnlyInputIsExcludedEvenWhenDeviceRunning() {
    let raw = CallRawSignals(
      inputDeviceRunning: true,
      inputClients: [client(ownPID, "Notch Hub")],
      cameraInUse: false
    )
    let snapshot = CallActivitySnapshot.interpret(raw, ownProcessID: ownPID)
    #expect(snapshot == .idle)
    #expect(!snapshot.isMicrophoneInUse)
    #expect(!snapshot.isActive)
    #expect(snapshot.appName == nil)
  }

  @Test func ownProcessAlongsideOtherProcessNamesOnlyOther() {
    let raw = CallRawSignals(
      inputDeviceRunning: true,
      inputClients: [client(ownPID, "Notch Hub"), client(99, "Zoom")],
      cameraInUse: false
    )
    let snapshot = CallActivitySnapshot.interpret(raw, ownProcessID: ownPID)
    #expect(snapshot.isMicrophoneInUse)
    #expect(snapshot.isActive)
    #expect(snapshot.appName == "Zoom")
  }

  @Test func inputOnlyDeviceRunningWithoutClientsIsActive() {
    let raw = CallRawSignals(inputDeviceRunning: true, inputClients: [], cameraInUse: false)
    let snapshot = CallActivitySnapshot.interpret(raw, ownProcessID: ownPID)
    #expect(snapshot.isMicrophoneInUse)
    #expect(snapshot.isActive)
    #expect(snapshot.appName == nil)
  }

  @Test func otherProcessInputIsActiveWithCleanedAppName() {
    let raw = CallRawSignals(
      inputDeviceRunning: false,
      inputClients: [client(77, "Google Chrome Helper (Renderer)")],
      cameraInUse: false
    )
    let snapshot = CallActivitySnapshot.interpret(raw, ownProcessID: ownPID)
    #expect(snapshot.isMicrophoneInUse)
    #expect(snapshot.isActive)
    #expect(snapshot.appName == "Google Chrome")
  }

  @Test func includeCameraControlsCameraSignal() {
    let cameraOnly = CallRawSignals(cameraInUse: true)
    let withCamera = CallActivitySnapshot.interpret(
      cameraOnly, ownProcessID: ownPID, includeCamera: true)
    #expect(withCamera.isCameraInUse)
    #expect(!withCamera.isMicrophoneInUse)
    #expect(withCamera.isActive)

    let withoutCamera = CallActivitySnapshot.interpret(
      cameraOnly, ownProcessID: ownPID, includeCamera: false)
    #expect(!withoutCamera.isCameraInUse)
    #expect(!withoutCamera.isMicrophoneInUse)
    #expect(!withoutCamera.isActive)

    let micAndCamera = CallRawSignals(
      inputClients: [client(12, "Slack")],
      cameraInUse: true
    )
    let audioOnly = CallActivitySnapshot.interpret(
      micAndCamera, ownProcessID: ownPID, includeCamera: false)
    #expect(audioOnly.isMicrophoneInUse)
    #expect(!audioOnly.isCameraInUse)
    #expect(audioOnly.isActive)
    #expect(audioOnly.appName == "Slack")
  }

  @Test func appNameCleaningStripsHelperAndParentheticalSuffixes() {
    #expect(CallAppName.cleaned("Google Chrome Helper (Renderer)") == "Google Chrome")
    #expect(CallAppName.cleaned("Google Chrome Helper") == "Google Chrome")
    #expect(CallAppName.cleaned("zoom.us") == "zoom.us")
    #expect(CallAppName.cleaned("  Slack  ") == "Slack")
  }

  @Test func multipleAppsSortDeterministically() {
    let a = CallRawSignals(inputClients: [client(7, "Zoom"), client(8, "Discord")])
    let b = CallRawSignals(inputClients: [client(8, "Discord"), client(7, "Zoom")])
    #expect(CallActivitySnapshot.interpret(a, ownProcessID: ownPID).appName == "Discord")
    #expect(CallActivitySnapshot.interpret(b, ownProcessID: ownPID).appName == "Discord")
  }
}
