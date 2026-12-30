#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import QuartzCore
  import SwiftUI

  /// Core Animation compact music visualizer mandated by the `#70` spike.
  ///
  /// - `.live`: a single 20 Hz `DispatchSourceTimer` polls ``AudioLevelSink`` and updates bar
  ///   transforms inside `CATransaction.setDisableActions(true)`.
  /// - `.decorative`: render-server-driven `CABasicAnimation` on bar layers with zero timer.
  /// - Inactive / sleeping / screen-locked / Reduce Motion: static bars with zero timer and zero
  ///   animation.
  struct CompactVisualizerView: View {
    static let barWidth: CGFloat = 2.5
    static let barSpacing: CGFloat = 2.0
    static let minBarHeight: CGFloat = 3.0
    static let maxBarHeight: CGFloat = 14.0
    static let cornerRadius: CGFloat = 1.25
    static let liveFrameIntervalMilliseconds = 50

    let spec: AudioVisualizerSpec
    let sink: AudioLevelSink?
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      let effectiveActive = isActive && !reduceMotion
      let totalWidth = Self.width(forBarCount: spec.barCount)
      CompactVisualizerRepresentable(
        spec: spec,
        sink: sink,
        isActive: effectiveActive
      )
      .frame(width: totalWidth, height: Self.maxBarHeight)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilityLabel)
    }

    static func width(forBarCount count: Int) -> CGFloat {
      let clamped = min(
        max(count, AudioVisualizerSpec.minBarCount), AudioVisualizerSpec.maxBarCount)
      return CGFloat(clamped) * barWidth + CGFloat(clamped - 1) * barSpacing
    }

    private var accessibilityLabel: String {
      switch spec.source {
      case .decorative:
        NotchStrings.string("Playing, decorative animation")
      case .live:
        NotchStrings.string("Live audio levels")
      }
    }
  }

  private struct CompactVisualizerRepresentable: NSViewRepresentable {
    let spec: AudioVisualizerSpec
    let sink: AudioLevelSink?
    let isActive: Bool

    func makeNSView(context: Context) -> VisualizerBarView {
      let view = VisualizerBarView()
      view.configure(spec: spec, sink: sink, isActive: isActive)
      return view
    }

    func updateNSView(_ nsView: VisualizerBarView, context: Context) {
      nsView.configure(spec: spec, sink: sink, isActive: isActive)
    }

    static func dismantleNSView(_ nsView: VisualizerBarView, coordinator: ()) {
      nsView.stopAnimationsAndTimer()
    }
  }

  @MainActor
  private final class VisualizerBarView: NSView {
    private static let decorativeAnimationKey = "notchrig.compactVisualizer.decorative"
    private static let decorativeHeights: [CGFloat] = [
      0.40, 0.85, 0.55, 0.95, 0.45, 0.75, 0.50, 0.80,
    ]
    private static let decorativeDurations: [CFTimeInterval] = [
      0.55, 0.42, 0.63, 0.39, 0.58, 0.47, 0.66, 0.51,
    ]
    private static let decorativeOffsets: [CFTimeInterval] = [
      0.0, 0.14, 0.27, 0.08, 0.31, 0.19, 0.05, 0.22,
    ]

    private var barLayers: [CALayer] = []
    private var timer: (any DispatchSourceTimer)?
    private var currentSpec: AudioVisualizerSpec?
    private var currentSink: AudioLevelSink?
    private var isActive = false
    private var isDecorativeAnimating = false

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      stopAnimationsAndTimer()
    }

    override var intrinsicContentSize: NSSize {
      let barCount = currentSpec?.barCount ?? AudioVisualizerSpec.defaultBarCount
      return NSSize(
        width: CompactVisualizerView.width(forBarCount: barCount),
        height: CompactVisualizerView.maxBarHeight
      )
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil {
        stopAnimationsAndTimer()
      } else {
        reconcileAnimation()
      }
    }

    func configure(spec: AudioVisualizerSpec, sink: AudioLevelSink?, isActive: Bool) {
      let specChanged = currentSpec != spec
      let sinkChanged = currentSink !== sink
      let activeChanged = self.isActive != isActive
      guard specChanged || sinkChanged || activeChanged else { return }

      currentSpec = spec
      currentSink = sink
      self.isActive = isActive

      if specChanged || barLayers.count != spec.barCount {
        rebuildLayers(barCount: spec.barCount)
        invalidateIntrinsicContentSize()
      }
      updateBarColors()
      reconcileAnimation()
    }

    func stopAnimationsAndTimer() {
      stopTimer()
      stopDecorativeAnimations()
    }

    private var minScale: CGFloat {
      CompactVisualizerView.minBarHeight / CompactVisualizerView.maxBarHeight
    }

    private func rebuildLayers(barCount: Int) {
      stopAnimationsAndTimer()
      for layer in barLayers {
        layer.removeFromSuperlayer()
      }
      barLayers.removeAll(keepingCapacity: true)

      guard let rootLayer = layer else { return }
      let barWidth = CompactVisualizerView.barWidth
      let barSpacing = CompactVisualizerView.barSpacing
      let maxHeight = CompactVisualizerView.maxBarHeight
      let centerY = maxHeight / 2

      for index in 0..<barCount {
        let bar = CALayer()
        bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: maxHeight)
        bar.position = CGPoint(
          x: CGFloat(index) * (barWidth + barSpacing) + barWidth / 2,
          y: centerY
        )
        bar.cornerRadius = CompactVisualizerView.cornerRadius
        bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        bar.transform = CATransform3DMakeScale(1, minScale, 1)
        rootLayer.addSublayer(bar)
        barLayers.append(bar)
      }
    }

    private func updateBarColors() {
      let color: CGColor =
        if isActive {
          NSColor.controlAccentColor.cgColor
        } else {
          NSColor.white.withAlphaComponent(0.45).cgColor
        }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for bar in barLayers {
        bar.backgroundColor = color
      }
      CATransaction.commit()
    }

    private func reconcileAnimation() {
      guard window != nil, let spec = currentSpec else {
        stopAnimationsAndTimer()
        applyRestingBars()
        return
      }
      guard isActive else {
        stopAnimationsAndTimer()
        applyRestingBars()
        return
      }

      switch spec.source {
      case .live:
        stopDecorativeAnimations()
        if currentSink != nil {
          startTimerIfNeeded()
        } else {
          stopTimer()
          applyRestingBars()
        }
      case .decorative:
        stopTimer()
        startDecorativeAnimationsIfNeeded()
      }
    }

    private func applyRestingBars() {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let isDecorative =
        if case .decorative = currentSpec?.source { true } else { false }
      for (index, bar) in barLayers.enumerated() {
        let scale: CGFloat
        if isDecorative {
          let pattern = Self.decorativeHeights[index % Self.decorativeHeights.count]
          scale = max(minScale, min(1, pattern * 0.7))
        } else {
          // Honest flat floor for live mode when inactive, silent, or disconnected.
          scale = minScale
        }
        bar.transform = CATransform3DMakeScale(1, scale, 1)
      }
      CATransaction.commit()
    }

    private func startTimerIfNeeded() {
      guard timer == nil else { return }
      let source = DispatchSource.makeTimerSource(queue: .main)
      source.schedule(
        deadline: .now(),
        repeating: .milliseconds(CompactVisualizerView.liveFrameIntervalMilliseconds),
        leeway: .milliseconds(5)
      )
      source.setEventHandler { [weak self] in
        MainActor.assumeIsolated {
          self?.pollLiveLevels()
        }
      }
      source.resume()
      timer = source
    }

    private func stopTimer() {
      timer?.setEventHandler {}
      timer?.cancel()
      timer = nil
    }

    private func pollLiveLevels() {
      guard timer != nil, let sink = currentSink else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let floor = minScale
      for (index, bar) in barLayers.enumerated() {
        let level = CGFloat(sink.load(bar: index))
        let clamped = min(1, max(0, level))
        let scale = floor + (1 - floor) * clamped
        bar.transform = CATransform3DMakeScale(1, scale, 1)
      }
      CATransaction.commit()
    }

    private func startDecorativeAnimationsIfNeeded() {
      guard !isDecorativeAnimating else { return }
      isDecorativeAnimating = true
      let floor = minScale
      for (index, bar) in barLayers.enumerated() {
        let peak = Self.decorativeHeights[index % Self.decorativeHeights.count]
        let animation = CABasicAnimation(keyPath: "transform.scale.y")
        animation.fromValue = floor
        animation.toValue = max(floor, peak)
        animation.duration = Self.decorativeDurations[index % Self.decorativeDurations.count]
        animation.timeOffset = Self.decorativeOffsets[index % Self.decorativeOffsets.count]
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bar.add(animation, forKey: Self.decorativeAnimationKey)
      }
    }

    private func stopDecorativeAnimations() {
      guard isDecorativeAnimating else { return }
      isDecorativeAnimating = false
      for bar in barLayers {
        bar.removeAnimation(forKey: Self.decorativeAnimationKey)
      }
    }
  }
#endif
