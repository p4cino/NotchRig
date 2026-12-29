import Foundation
import NotchPluginSDK
import Observation

/// State of an on-screen QR scan request.
public enum QRScanState: Equatable, Sendable {
  case idle
  case scanning
  case permissionDenied
  case noCodeFound
  case found(Int)
  case failed(String)
}

/// State and orchestration for the Color Picker & QR Scanner plugin.
///
/// Everything is 100% offline. `start()` never prompts for permissions and never starts polling;
/// `.screenRecording` is requested lazily only when the user clicks *Scan QR on Screen*.
@MainActor
@Observable
public final class ColorPickerQRModel {
  static let recentSwatchesPreferenceKey = "recentSwatches"
  static let selectedFormatPreferenceKey = "selectedFormat"

  public private(set) var currentColor: ColorValue?
  public private(set) var recentSwatches: [ColorValue] = []
  public var selectedFormat: ColorFormat = .hex {
    didSet {
      guard !isStopped, oldValue != selectedFormat else { return }
      persistFormat()
    }
  }
  public var contrastBackground: ColorValue = .black

  public private(set) var isPickingColor = false
  public private(set) var scanState: QRScanState = .idle
  public private(set) var qrResults: [QRScanResult] = []
  public private(set) var lastCopiedText: String?
  public private(set) var lastErrorMessage: String?

  private let context: PluginContext
  private let services: ColorPickerQRServices
  private var isStopped = false
  private var generation: UInt64 = 0

  public init(context: PluginContext, services: ColorPickerQRServices) {
    self.context = context
    self.services = services
    loadPreferences()
    registerCommands()
  }

  public var formattedCurrentColor: String? {
    currentColor?.formatted(as: selectedFormat)
  }

  public var contrastRatioAgainstWhite: Double? {
    currentColor?.contrastRatio(against: .white)
  }

  public var contrastRatioAgainstBlack: Double? {
    currentColor?.contrastRatio(against: .black)
  }

  public var selectedContrastRatio: Double? {
    currentColor?.contrastRatio(against: contrastBackground)
  }

  public func pickColor() {
    guard !isStopped, context.isActive, !isPickingColor else { return }
    isPickingColor = true
    lastErrorMessage = nil
    let activeGeneration = generation

    context.run { [weak self] in
      guard let self else { return }
      let picked = await self.services.sampler.pickColor()
      guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
        return
      }
      self.isPickingColor = false
      guard let picked else { return }
      self.recordColor(picked, copyToPasteboard: true)
    }
  }

  public func selectSwatch(_ color: ColorValue) {
    guard !isStopped, context.isActive else { return }
    recordColor(color, copyToPasteboard: true)
  }

  public func copyCurrent(format: ColorFormat? = nil) {
    guard !isStopped, context.isActive, let color = currentColor else { return }
    let text = color.formatted(as: format ?? selectedFormat)
    services.pasteboard.copy(text)
    lastCopiedText = text
  }

  public func copyQRPayload(_ result: QRScanResult) {
    guard !isStopped, context.isActive else { return }
    services.pasteboard.copy(result.rawPayload)
    lastCopiedText = result.rawPayload
  }

  /// Opens a scanned QR URL ONLY after re-validating it strictly as `http`/`https` without credentials.
  @discardableResult
  public func openQRURL(_ result: QRScanResult) -> Bool {
    guard !isStopped, context.isActive, !result.wasTruncated else { return false }
    guard let validated = try? ValidatedQRURL.validate(result.rawPayload) else {
      return false
    }
    return services.urlOpener.open(validated.url)
  }

  public func scanQR() {
    guard !isStopped, context.isActive, scanState != .scanning else { return }
    scanState = .scanning
    lastErrorMessage = nil
    let activeGeneration = generation

    context.run { [weak self] in
      guard let self else { return }
      let granted: Bool
      do {
        granted = try await self.context.requestAccess(to: .screenRecording) {
          await self.services.permissionPrompt.requestAccess()
        }
      } catch PluginContextError.inactive {
        return
      } catch {
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
          return
        }
        self.scanState = .failed(error.localizedDescription)
        return
      }

      guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
        return
      }
      guard granted else {
        self.scanState = .permissionDenied
        return
      }

      do {
        let payloads = try await self.services.scanner.scanScreen()
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
          return
        }
        let now = self.services.now()
        var seen: Set<String> = []
        let results: [QRScanResult] = payloads.compactMap { raw in
          guard !raw.isEmpty, seen.insert(raw).inserted else { return nil }
          return QRScanResult(id: self.services.makeID(), rawPayload: raw, scannedAt: now)
        }
        self.qrResults = results
        self.scanState = results.isEmpty ? .noCodeFound : .found(results.count)
      } catch is CancellationError {
        return
      } catch {
        guard !self.isStopped, self.context.isActive, self.generation == activeGeneration else {
          return
        }
        self.scanState = .failed(error.localizedDescription)
      }
    }
  }

  public func clearSwatches() {
    guard !isStopped, context.isActive else { return }
    recentSwatches = []
    currentColor = nil
    persistSwatches()
  }

  public func clearQRResults() {
    guard !isStopped, context.isActive else { return }
    qrResults = []
    scanState = .idle
  }

  public func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    isPickingColor = false
    scanState = .idle
    qrResults = []
    lastCopiedText = nil
    lastErrorMessage = nil
  }

  private func recordColor(_ color: ColorValue, copyToPasteboard: Bool) {
    let normalized = ColorValue(
      red8: color.red8, green8: color.green8, blue8: color.blue8, alpha8: color.alpha8)
    currentColor = normalized
    recentSwatches = ColorValue.prependRecent(
      normalized, to: recentSwatches, limit: ColorValue.maxRecentSwatches)
    persistSwatches()
    if copyToPasteboard {
      let text = normalized.formatted(as: selectedFormat)
      services.pasteboard.copy(text)
      lastCopiedText = text
    }
  }

  private func loadPreferences() {
    if let storedFormat = context.preference(
      ColorFormat.self, forKey: Self.selectedFormatPreferenceKey)
    {
      selectedFormat = storedFormat
    }
    if let stored = context.preference(
      [ColorValue].self, forKey: Self.recentSwatchesPreferenceKey)
    {
      recentSwatches = ColorValue.sanitizeRecent(stored, limit: ColorValue.maxRecentSwatches)
      currentColor = recentSwatches.first
    }
  }

  private func persistSwatches() {
    try? context.setPreference(recentSwatches, forKey: Self.recentSwatchesPreferenceKey)
  }

  private func persistFormat() {
    try? context.setPreference(selectedFormat, forKey: Self.selectedFormatPreferenceKey)
  }

  private func registerCommands() {
    context.setCommands([
      PluginCommand(
        key: ColorPickerQRPlugin.CommandKey.pickColor,
        title: L10n.string("Pick Color from Screen"),
        keywords: ["color", "eyedropper", "hex", "rgb", "hsl", "sample"],
        systemImage: "eyedropper"
      ) { [weak self] in
        self?.pickColor()
      },
      PluginCommand(
        key: ColorPickerQRPlugin.CommandKey.scanQR,
        title: L10n.string("Scan QR Code on Screen"),
        keywords: ["qr", "barcode", "scan", "screen"],
        systemImage: "qrcode.viewfinder"
      ) { [weak self] in
        self?.scanQR()
      },
      PluginCommand(
        key: ColorPickerQRPlugin.CommandKey.copyHex,
        title: L10n.string("Copy Last Color (HEX)"),
        keywords: ["copy", "hex", "swatch", "color"],
        systemImage: "doc.on.doc"
      ) { [weak self] in
        self?.copyCurrent(format: .hex)
      },
    ])
  }
}
