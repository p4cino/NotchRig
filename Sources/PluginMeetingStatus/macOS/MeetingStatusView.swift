#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The tab: whether a call is on, what is in use, and minutes per day for the last week.
  struct MeetingStatusView: View {
    let model: MeetingStatusModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        statusCard
        weekChart
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var statusCard: some View {
      HStack(spacing: 10) {
        Image(systemName: model.isInCall ? "person.wave.2.fill" : "person.wave.2")
          .font(.title2)
          .foregroundStyle(model.isInCall ? Color.green : Color.secondary)
          .frame(width: 30)
        VStack(alignment: .leading, spacing: 2) {
          Text(model.isInCall ? L10n.string("In a call") : L10n.string("Not in a call"))
            .font(.headline)
          Text(detail)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        if let start = model.callStartedAt {
          Text(timerInterval: start...Date.distantFuture, countsDown: false)
            .font(.title3.monospacedDigit())
        }
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      .notchCard()
      .accessibilityElement(children: .combine)
    }

    private var detail: String {
      if model.isInCall, let app = model.callAppName {
        return "\(app) · \(MeetingStatusFormatting.sourceSummary(model.snapshot))"
      }
      return MeetingStatusFormatting.sourceSummary(model.snapshot)
    }

    private var weekChart: some View {
      let days = model.weekDays()
      let longest = max(days.map(\.seconds).max() ?? 0, 60)
      return VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .bottom, spacing: 6) {
          ForEach(days, id: \.day) { day in
            VStack(spacing: 2) {
              Text(day.minutes > 0 ? "\(day.minutes)" : " ")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
              RoundedRectangle(cornerRadius: 2)
                .fill(day.seconds > 0 ? Color.accentColor : Color.secondary.opacity(0.25))
                .frame(height: max(2, 36 * day.seconds / longest))
              Text(day.day, format: .dateTime.weekday(.narrow))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .bottom)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
              "\(day.day.formatted(.dateTime.weekday(.wide))): "
                + MeetingStatusFormatting.duration(minutes: day.minutes))
          }
        }
        .frame(height: 64, alignment: .bottom)
        Text(
          L10n.format(
            "Last 7 days: %@", MeetingStatusFormatting.duration(minutes: model.weekTotalMinutes()))
            + (model.isInCall ? L10n.string(" · this call is added when it ends") : "")
            + (model.persistsDailyTotals ? "" : L10n.string(" · kept in memory only"))
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
  }
#endif
