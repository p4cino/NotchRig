#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct CameraMirrorView: View {
    let model: CameraMirrorModel

    var body: some View {
      HStack(alignment: .top, spacing: 14) {
        preview
          // Fixed proportions: the card keeps its size in every state.
          .aspectRatio(16 / 9, contentMode: .fit)
        VStack(alignment: .leading, spacing: 6) {
          Label("Camera Mirror", systemImage: "camera")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Text("The camera is on only while the preview is running, and turns off when you leave.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
          mainButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .notchCard()
      .onAppear { model.checkAccess() }
      .onDisappear { model.viewDidDisappear() }
    }

    private var shape: RoundedRectangle {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
    }

    private var preview: some View {
      ZStack {
        shape.fill(.black)
        content
      }
      .clipShape(shape)
      .overlay { shape.strokeBorder(.white.opacity(0.07)) }
    }

    @ViewBuilder private var content: some View {
      switch model.phase {
      case .running:
        livePreview
      case .requestingAccess, .starting:
        ProgressView()
          .controlSize(.small)
      case .failed(let failure):
        placeholder(message(for: failure), systemImage: "exclamationmark.triangle")
      case .idle:
        if model.access == .denied {
          placeholder("Camera access is off", systemImage: "video.slash")
        } else {
          placeholder("Camera is off", systemImage: "video.slash")
        }
      }
    }

    @ViewBuilder private var livePreview: some View {
      #if canImport(AVFoundation)
        if let camera = model.session as? AVFoundationCameraSession {
          CameraPreview(session: camera.previewSession)
        }
      #endif
    }

    private func placeholder(_ text: String, systemImage: String) -> some View {
      VStack(spacing: 6) {
        Image(systemName: systemImage)
          .font(.title3)
        Text(text)
          .font(.caption)
      }
      .foregroundStyle(.secondary)
    }

    @ViewBuilder private var mainButton: some View {
      if model.isActive {
        Button("Stop", systemImage: "stop.fill", action: model.stopPreview)
          .buttonStyle(.notch)
      } else if model.access == .denied {
        Button("Open Settings", systemImage: "gearshape", action: model.showPreview)
          .buttonStyle(.notchProminent)
      } else {
        Button("Start Mirror", systemImage: "video.fill", action: model.showPreview)
          .buttonStyle(.notchProminent)
      }
    }

    private func message(for failure: CameraFailure) -> String {
      switch failure {
      case .noCamera: "No camera found"
      case .cannotStart: "Camera could not start"
      case .interrupted: "Camera was interrupted"
      }
    }
  }
#endif
