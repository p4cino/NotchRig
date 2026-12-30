#if os(macOS)
  import Charts
  import SwiftUI

  /// The Usage half of the AI Quota tab: tokens and cost per day and per model.
  struct AIUsageView: View {
    let model: AIQuotaModel
    @State private var metric = Metric.cost

    private var usage: AIUsageModel { model.usage }

    enum Metric: CaseIterable, Identifiable {
      case cost
      case tokens

      var id: Self { self }

      var title: String {
        switch self {
        case .cost: L10n.string("Cost")
        case .tokens: L10n.string("Tokens")
        }
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        if model.configuration.usage.tracksLocalUsage {
          controls
        }
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
      .onAppear(perform: usage.viewAppeared)
    }

    private var controls: some View {
      @Bindable var usage = usage
      return HStack(spacing: 8) {
        Picker(L10n.string("Period"), selection: $usage.period) {
          ForEach(UsagePeriod.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 190)
        if usage.sources.count > 1 {
          Picker(L10n.string("Source"), selection: $usage.sourceFilter) {
            Text(L10n.string("All sources")).tag(UsageSourceID?.none)
            ForEach(usage.sources) { Text($0.title).tag(Optional($0)) }
          }
          .labelsHidden()
          .fixedSize()
        } else if let only = usage.sources.first {
          Text(only.title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        Picker(L10n.string("Chart"), selection: $metric) {
          ForEach(Metric.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 120)
      }
      .controlSize(.small)
    }

    @ViewBuilder private var content: some View {
      switch usage.phase {
      case .disabled:
        VStack(alignment: .leading, spacing: 6) {
          Label(L10n.string("Local usage tracking is off"), systemImage: "chart.bar.xaxis")
            .font(.callout.weight(.medium))
          Text(
            L10n.string(
              "Notch Hub reads the logs that AI tools keep on this Mac, only after you turn this on. Only token counts, model names and times are kept."
            )
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          Button(L10n.string("Track local AI usage")) {
            model.configuration.usage.tracksLocalUsage = true
          }
          .controlSize(.small)
        }
      case .failed(let reason):
        Label(reason, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.secondary)
      default:
        if usage.summary.isEmpty {
          emptyState
        } else {
          HStack(alignment: .top, spacing: 12) {
            overview.frame(maxWidth: 270, alignment: .topLeading)
            ModelTable(rows: usage.summary.models)
              .frame(maxWidth: .infinity, alignment: .topLeading)
          }
        }
      }
    }

    @ViewBuilder private var emptyState: some View {
      if usage.isScanning || usage.report == nil {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text(L10n.string("Reading local usage…"))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      } else {
        Label(usage.emptyReason ?? L10n.string("No usage in this period."), systemImage: "tray")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }

    private var overview: some View {
      let summary = usage.summary
      let showsCost = metric == .cost && summary.totals.costUsd > 0
      return VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .top, spacing: 14) {
          Stat(title: L10n.string("Cost"), value: costText(summary))
          Stat(title: L10n.string("Tokens"), value: UsageFormat.tokens(summary.totals.totalTokens))
          Stat(title: L10n.string("Cache saved"), value: savingsText(summary))
        }
        DayChart(points: summary.days, showsCost: showsCost)
        if let problem = usage.problem {
          Label(problem, systemImage: "exclamationmark.triangle")
            .font(.caption2)
            .foregroundStyle(.orange)
            .lineLimit(1)
        }
        if let caption = footnote(
          unpricedBars: showsCost && summary.hasUnpriced,
          noPrices: metric == .cost && summary.totals.costUsd == 0)
        {
          Text(caption)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
    }

    private func costText(_ summary: UsageSummary) -> String {
      let totals = summary.totals
      if totals.isFullyUnpriced { return L10n.string("unpriced") }
      let text = UsageFormat.dollars(totals.costUsd)
      // Part of the usage has no price, so the figure is a minimum.
      return summary.hasUnpriced ? "≥ " + text : text
    }

    private func savingsText(_ summary: UsageSummary) -> String {
      summary.totals.cacheSavingsUsd > 0
        ? UsageFormat.dollars(summary.totals.cacheSavingsUsd) : "—"
    }

    private func footnote(unpricedBars: Bool, noPrices: Bool) -> String? {
      guard let report = usage.report else { return nil }
      var parts = [
        report.pricesAreRefreshed
          ? L10n.format("Prices: refreshed %@", report.priceDate)
          : L10n.format("Prices: bundled %@", report.priceDate)
      ]
      if unpricedBars { parts.append(L10n.string("orange: some models unpriced")) }
      if noPrices { parts.append(L10n.string("no prices yet: bars show tokens")) }
      if report.skippedRecords > 0 {
        parts.append(L10n.format("%lld unreadable skipped", report.skippedRecords))
      }
      if report.failedFiles > 0 {
        parts.append(L10n.format("%lld files could not be read", report.failedFiles))
      }
      if usage.isScanning { parts.append(L10n.string("reading…")) }
      return parts.joined(separator: " · ")
    }
  }

  private struct Stat: View {
    let title: String
    let value: String

    var body: some View {
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Text(value)
          .font(.callout.monospacedDigit().weight(.semibold))
          .lineLimit(1)
          .minimumScaleFactor(0.7)
      }
    }
  }

  private struct DayChart: View {
    let points: [UsageDayPoint]
    let showsCost: Bool

    var body: some View {
      Chart(points) { point in
        BarMark(
          x: .value(L10n.string("Day"), point.date, unit: .day),
          y: .value(showsCost ? L10n.string("Cost") : L10n.string("Tokens"), value(of: point))
        )
        .foregroundStyle(showsCost && point.hasUnpriced ? Color.orange : Color.accentColor)
      }
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
          AxisValueLabel(format: .dateTime.day().month(.abbreviated))
        }
      }
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 2)) { value in
          AxisGridLine()
          AxisValueLabel {
            if let number = value.as(Double.self) {
              Text(showsCost ? UsageFormat.dollars(number) : UsageFormat.tokens(Int(number)))
            }
          }
        }
      }
      .frame(height: 78)
      .accessibilityLabel(showsCost ? L10n.string("Cost per day") : L10n.string("Tokens per day"))
    }

    private func value(of point: UsageDayPoint) -> Double {
      showsCost ? point.costUsd : Double(point.tokens)
    }
  }

  private struct ModelTable: View {
    let rows: [UsageModelRow]

    var body: some View {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(L10n.string("Model")).frame(maxWidth: .infinity, alignment: .leading)
          Text(L10n.string("Tokens")).frame(width: 46, alignment: .trailing)
          Text(L10n.string("Cost")).frame(width: 58, alignment: .trailing)
          Text(L10n.string("Share")).frame(width: 34, alignment: .trailing)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 3) {
            ForEach(rows) { row in
              HStack(spacing: 6) {
                Text(row.model)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .frame(maxWidth: .infinity, alignment: .leading)
                Text(UsageFormat.tokens(row.bucket.totalTokens))
                  .frame(width: 46, alignment: .trailing)
                cost(of: row)
                  .frame(width: 58, alignment: .trailing)
                Text("\(Int((row.share * 100).rounded()))%")
                  .frame(width: 34, alignment: .trailing)
              }
              .font(.caption.monospacedDigit())
            }
          }
        }
      }
    }

    @ViewBuilder private func cost(of row: UsageModelRow) -> some View {
      if row.isUnpriced {
        Text(L10n.string("unpriced"))
          .font(.caption2.weight(.medium))
          .padding(.horizontal, 4)
          .background(.orange.opacity(0.25), in: Capsule())
          .foregroundStyle(.orange)
          .lineLimit(1)
          .accessibilityLabel(L10n.string("Unpriced model"))
      } else {
        Text((row.bucket.hasUnpriced ? "≥ " : "") + UsageFormat.dollars(row.bucket.costUsd))
          .lineLimit(1)
      }
    }
  }
#endif
