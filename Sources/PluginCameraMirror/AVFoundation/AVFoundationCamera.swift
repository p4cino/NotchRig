#if canImport(AVFoundation)
  import AVFoundation
  import Synchronization

  #if os(macOS)
    import AppKit
    import SwiftUI
  #endif

  /// The camera of this Mac, through AVFoundation.
  @MainActor
  final class AVFoundationCameraSource: CameraSource {
    var access: CameraAccess {
      switch AVCaptureDevice.authorizationStatus(for: .video) {
      case .authorized: .granted
      case .notDetermined: .undetermined
      case .denied, .restricted: .denied
      @unknown default: .denied
      }
    }

    func requestAccess() async -> Bool {
      await AVCaptureDevice.requestAccess(for: .video)
    }

    func makeSession() -> any CameraSession {
      AVFoundationCameraSession()
    }
  }

  /// One capture session. The blocking calls run in `CaptureDriver`, off the main actor.
  @MainActor
  final class AVFoundationCameraSession: CameraSession {
    private let driver = CaptureDriver()
    private var observers: [any NSObjectProtocol] = []
    private var onFailure: (@MainActor (CameraFailure) -> Void)?
    private var deviceID: String?
    private var isStopped = false

    /// For the preview layer only.
    var previewSession: AVCaptureSession { driver.session }

    func start(onFailure: @escaping @MainActor (CameraFailure) -> Void) async throws {
      guard !isStopped else { throw CancellationError() }
      self.onFailure = onFailure
      observe()
      do {
        deviceID = try await driver.run()
      } catch {
        // Remove the observers here too, so a failed session never needs its owner's cleanup.
        stop()
        throw error
      }
      // A stop during the start turns the camera off through the driver. Report it as stopped.
      guard !isStopped else { throw CancellationError() }
    }

    func stop() {
      guard !isStopped else { return }
      isStopped = true
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
      observers.removeAll()
      onFailure = nil
      driver.requestStop()
    }

    private func observe() {
      let center = NotificationCenter.default
      let session = driver.session
      let sessionNotifications = [
        AVCaptureSession.wasInterruptedNotification,
        AVCaptureSession.runtimeErrorNotification,
      ]
      for name in sessionNotifications {
        observers.append(
          center.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.report(.interrupted) }
          })
      }
      // Other cameras being unplugged is not our failure, so only this device counts.
      observers.append(
        center.addObserver(
          forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main
        ) { [weak self] notification in
          // Only the String crosses into the main actor; the device itself is not Sendable.
          let disconnectedID = (notification.object as? AVCaptureDevice)?.uniqueID
          MainActor.assumeIsolated {
            guard let self, let disconnectedID, disconnectedID == self.deviceID else { return }
            self.report(.noCamera)
          }
        })
    }

    private func report(_ failure: CameraFailure) {
      guard !isStopped, let onFailure else { return }
      onFailure(failure)
    }
  }

  /// Runs the blocking AVCaptureSession calls on its own executor, never on the main actor.
  ///
  /// `AVCaptureSession` is not `Sendable` in the macOS SDK, so it cannot cross into the main actor
  /// in a checked way. The one unchecked property below is the escape hatch, and it is sound
  /// because:
  /// - the session is created here, and only this actor's methods start, configure or stop it;
  /// - the main actor only passes it to an `AVCaptureVideoPreviewLayer`, which is how AVFoundation
  ///   displays a session, and it never calls a method that mutates the session.
  /// Runs an actor's jobs on one serial queue, so a blocking call cannot hold a cooperative thread.
  private final class DispatchQueueExecutor: SerialExecutor, @unchecked Sendable {
    let queue: DispatchQueue

    init(queue: DispatchQueue) {
      self.queue = queue
    }

    func enqueue(_ job: consuming ExecutorJob) {
      let unowned = UnownedJob(job)
      let executor = asUnownedSerialExecutor()
      queue.async {
        unowned.runSynchronously(on: executor)
      }
    }

    func asUnownedSerialExecutor() -> UnownedSerialExecutor {
      UnownedSerialExecutor(ordinary: self)
    }
  }

  private actor CaptureDriver {
    /// `session.startRunning()` blocks for hundreds of milliseconds, seconds on some USB cameras.
    /// A plain actor would occupy a thread of the shared cooperative pool for that whole time and
    /// could starve unrelated tasks, so the driver runs on a queue of its own.
    private nonisolated let executorQueue = DispatchQueue(
      label: "dev.notchrig.camera-mirror.capture-driver", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor {
      DispatchQueueExecutor(queue: executorQueue).asUnownedSerialExecutor()
    }

    nonisolated(unsafe) let session = AVCaptureSession()
    /// Set from the main actor, before the stop task runs. A start that begins after a stop
    /// request must not turn the camera on.
    nonisolated private let stopRequested = Mutex(false)

    /// Configures and starts the session. Returns the identifier of the camera it uses.
    func run() throws -> String {
      guard !stopRequested.withLock({ $0 }) else { throw CancellationError() }
      let device = try chooseDevice()
      let input: AVCaptureDeviceInput
      do {
        input = try AVCaptureDeviceInput(device: device)
      } catch {
        throw CameraFailure.cannotStart
      }
      session.beginConfiguration()
      session.sessionPreset = session.canSetSessionPreset(.high) ? .high : .medium
      let canAddInput = session.canAddInput(input)
      if canAddInput {
        session.addInput(input)
      }
      session.commitConfiguration()
      guard canAddInput else { throw CameraFailure.cannotStart }

      guard !stopRequested.withLock({ $0 }) else { throw CancellationError() }
      session.startRunning()
      // A stop that arrived while this call blocked is queued behind it and turns the camera off.
      guard !stopRequested.withLock({ $0 }) else { throw CancellationError() }
      guard session.isRunning else { throw CameraFailure.cannotStart }
      return device.uniqueID
    }

    /// Called from the main actor. It returns at once, so the caller never waits for a start
    /// that is still blocking. The stop runs as soon as that start returns.
    nonisolated func requestStop() {
      stopRequested.withLock { $0 = true }
      Task { await self.halt() }
    }

    private func halt() {
      session.stopRunning()
    }

    private func chooseDevice() throws -> AVCaptureDevice {
      if let device = AVCaptureDevice.default(for: .video) {
        return device
      }
      let discovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified
      )
      guard let device = discovery.devices.first else { throw CameraFailure.noCamera }
      return device
    }
  }

  #if os(macOS)
    /// Shows a session through `AVCaptureVideoPreviewLayer`, mirrored like a mirror.
    struct CameraPreview: NSViewRepresentable {
      let session: AVCaptureSession

      func makeNSView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.wantsLayer = true
        view.show(session)
        return view
      }

      func updateNSView(_ view: CameraPreviewView, context: Context) {
        view.show(session)
      }

      /// Detaches the session, so the view does not keep the camera's pipeline alive.
      static func dismantleNSView(_ view: CameraPreviewView, coordinator: ()) {
        view.show(nil)
      }
    }

    /// The preview layer is the view's backing layer, so it always fills the view.
    final class CameraPreviewView: NSView {
      override func makeBackingLayer() -> CALayer {
        let layer = AVCaptureVideoPreviewLayer()
        layer.videoGravity = .resizeAspectFill
        return layer
      }

      func show(_ session: AVCaptureSession?) {
        guard let previewLayer = layer as? AVCaptureVideoPreviewLayer,
          previewLayer.session !== session
        else { return }
        previewLayer.session = session
        // The connection exists once the session has its input. Mirroring is set by hand, because
        // automatic adjustment would undo it.
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
          connection.automaticallyAdjustsVideoMirroring = false
          connection.isVideoMirrored = true
        }
      }
    }

    extension CameraMirrorPlugin {
      public convenience init() {
        self.init(source: AVFoundationCameraSource(), open: { NSWorkspace.shared.open($0) })
      }
    }
  #endif
#endif
