#if os(macOS)
  import AppKit
  import NotchPluginSDK
  import SwiftUI

  struct FileConverterView: View {
    let model: FileConverterModel

    var body: some View {
      VStack(spacing: 10) {
        if model.stagedInputs.isEmpty && model.outputs.isEmpty && model.activeJob == nil {
          emptyState
        } else {
          contentArea
        }

        if let notice = model.notice {
          Label(notice, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .help(notice)
        }

        footerBar
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onAppear {
        model.refreshOutputs()
        model.refreshHostChecks()
      }
    }

    private var emptyState: some View {
      VStack(spacing: 6) {
        Label(
          L10n.string("Drop files to convert offline"), systemImage: "arrow.triangle.2.circlepath"
        )
        .foregroundStyle(.secondary)
        Text(L10n.string("Images, video, audio, PDF, TXT, RTF, and Markdown (up to 10 files)."))
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5]))
      }
    }

    private var contentArea: some View {
      ScrollView(.vertical) {
        VStack(spacing: 8) {
          if !model.stagedInputs.isEmpty {
            stagedSection
          }
          if !model.outputs.isEmpty {
            outputsSection
          }
        }
        .frame(maxWidth: .infinity)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var stagedSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 6) {
            ForEach(model.stagedInputs) { item in
              HStack(spacing: 4) {
                Text(item.name)
                  .font(.caption)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .frame(maxWidth: 120, alignment: .leading)
                Button(L10n.format("Remove %@", item.name), systemImage: "xmark") {
                  model.removeInput(item.id)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .disabled(model.activeJob != nil)
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 4)
              .background(.white.opacity(0.08), in: Capsule())
            }
          }
        }
        .scrollIndicators(.never)

        if !model.availableTargets.isEmpty {
          let caps = model.capabilities
          ScrollView(.horizontal) {
            HStack(spacing: 6) {
              Text(L10n.string("To"))
                .font(.caption)
                .foregroundStyle(.secondary)
              ForEach(model.availableTargets) { format in
                let isSelected = model.selectedTarget == format
                let unavailability = caps.unavailabilityReason(for: format)
                Button {
                  model.selectTarget(format)
                } label: {
                  HStack(spacing: 3) {
                    Text(format.displayName)
                    if unavailability != nil {
                      Image(systemName: "lock")
                        .font(.caption2)
                    }
                  }
                }
                .buttonStyle(isSelected ? .notchProminent : .notch)
                .controlSize(.small)
                .disabled(model.activeJob != nil)
                .help(unavailability ?? L10n.format("Convert to %@", format.displayName))
              }
            }
          }
          .scrollIndicators(.never)
        }
      }
      .notchCard()
    }

    private var outputsSection: some View {
      ScrollView(.horizontal) {
        LazyHStack(spacing: 8) {
          ForEach(model.outputs.reversed()) { item in
            ConvertedOutputTile(item: item, model: model)
          }
        }
      }
      .scrollIndicators(.never)
    }

    @ViewBuilder private var footerBar: some View {
      HStack(spacing: 8) {
        if let job = model.activeJob {
          ProgressView(value: job.progress)
            .frame(maxWidth: 160)
          Text("\(job.completedCount)/\(job.totalCount) \(job.target.displayName)")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button(L10n.string("Cancel"), systemImage: "xmark", action: model.cancel)
            .buttonStyle(.notch)
            .controlSize(.small)
        } else {
          if !model.outputs.isEmpty {
            Text(L10n.string("Drag output to copy"))
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          Spacer()
          if !model.stagedInputs.isEmpty, let target = model.selectedTarget {
            let canRun = model.capabilities.isAvailable(target)
            Button(
              L10n.format("Convert to %@", target.displayName),
              systemImage: "arrow.triangle.2.circlepath"
            ) {
              model.convert()
            }
            .buttonStyle(.notchProminent)
            .controlSize(.small)
            .disabled(!canRun)
          }
          if !model.stagedInputs.isEmpty || !model.outputs.isEmpty {
            Button(L10n.string("Clear"), systemImage: "trash", action: model.clear)
              .buttonStyle(.notch)
              .controlSize(.small)
          }
        }
      }
    }
  }

  /// One converted output file. Drag it out to copy the original URL via AppKit `NSPasteboard`.
  private struct ConvertedOutputTile: View {
    let item: ConverterOutputItem
    let model: FileConverterModel

    var body: some View {
      VStack(spacing: 2) {
        summary
          .opacity(item.isMissing ? 0.5 : 1)
          .overlay {
            if !item.isMissing {
              FileDragSource { [model, id = item.id] in model.availableOutputURL(for: id) }
            }
          }
          .help(item.isMissing ? L10n.string("File is no longer available") : item.url.path)

        HStack(spacing: 8) {
          Button(L10n.string("Reveal in Finder"), systemImage: "magnifyingglass") {
            model.reveal(item.id)
          }
          .disabled(item.isMissing)
          Button(L10n.format("Remove %@", item.name), systemImage: "xmark") {
            model.removeOutput(item.id)
          }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
      }
      .padding(6)
      .frame(width: 102)
      .notchCard()
    }

    private var summary: some View {
      VStack(spacing: 2) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
          .resizable()
          .frame(width: 32, height: 32)
          .accessibilityHidden(true)
        Text(item.name)
          .font(.caption)
          .lineLimit(1)
          .truncationMode(.middle)
        Text(item.isMissing ? L10n.string("Missing") : ByteSizeFormat.string(from: item.byteCount))
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
    }
  }
#endif
