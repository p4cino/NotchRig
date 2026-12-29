#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The expanded tab: now, today's range, and the next days.
  ///
  /// The view tells the model when it is on screen, which is what switches the refresh on and off.
  /// A text field cannot take keyboard input in the notch (its panel is never the key window), so
  /// the city is chosen in Settings; the location button works here because it is only a click.
  struct WeatherView: View {
    let model: WeatherModel
    @State private var viewID = UUID()

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        content
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        footer
      }
      .onAppear { model.viewDidAppear(viewID) }
      .onDisappear { model.viewDidDisappear(viewID) }
    }

    @ViewBuilder private var content: some View {
      switch model.display {
      case .needsPlace:
        NeedsPlaceView(model: model)
      case .loading:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(L10n.string("Loading the forecast…"))
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      case .error(let error):
        VStack(alignment: .leading, spacing: 6) {
          Label(error.message, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .lineLimit(2)
          Button(L10n.string("Try again"), action: model.retry)
            .controlSize(.small)
        }
      case .data(let forecast, _, let badge):
        ForecastView(
          model: model, forecast: forecast, place: model.place, badge: badge, now: model.now)
      }
    }

    @ViewBuilder private var footer: some View {
      HStack(spacing: 6) {
        if case .data(_, let fetchedAt, let badge) = model.display {
          StatusLabel(fetchedAt: fetchedAt, badge: badge)
          if model.canRetry {
            Button(L10n.string("Try again"), action: model.retry)
              .controlSize(.small)
          }
        }
        Spacer(minLength: 0)
        Text("Open-Meteo.com")
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
      }
    }
  }

  private struct NeedsPlaceView: View {
    let model: WeatherModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Label(
          L10n.string("Choose a city in Settings › Plugins › Weather."), systemImage: "gearshape"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        LocationButton(model: model)
      }
    }
  }

  /// "Use my location", with what happened to the last press.
  struct LocationButton: View {
    let model: WeatherModel

    var body: some View {
      HStack(spacing: 8) {
        switch model.locationStatus {
        case .locating:
          ProgressView().controlSize(.small)
          Text(L10n.string("Waiting for your location…"))
            .font(.caption)
            .foregroundStyle(.secondary)
          Button(L10n.string("Cancel"), action: model.cancelLocating)
            .controlSize(.small)
        case .denied, .restricted, .failed, .idle:
          // Always offered, so that a later change in System Settings can be tried again.
          Button(
            L10n.string("Use my location"), systemImage: "location", action: model.useMyLocation
          )
          .controlSize(.small)
          switch model.locationStatus {
          case .denied:
            Button(L10n.string("Open Location Settings"), action: model.openLocationSettings)
              .controlSize(.small)
            Text(L10n.string("Location access was refused."))
              .font(.caption)
              .foregroundStyle(.secondary)
          case .restricted:
            Text(L10n.string("Location is switched off or restricted on this Mac."))
              .font(.caption)
              .foregroundStyle(.secondary)
          case .failed:
            Text(L10n.string("The location could not be read."))
              .font(.caption)
              .foregroundStyle(.secondary)
          case .idle, .locating:
            EmptyView()
          }
        }
      }
      .lineLimit(1)
    }
  }

  private struct ForecastView: View {
    let model: WeatherModel
    let forecast: Forecast
    let place: SavedPlace?
    let badge: WeatherDisplay.Badge
    let now: Date

    var body: some View {
      let unit = model.unit
      let days = forecast.upcomingDays(now: now, limit: 4)
      let today = days.first.flatMap { forecast.isToday($0, now: now) ? $0 : nil }
      let condition = WeatherCondition(code: forecast.current?.code ?? today?.code)
      let isDay = forecast.current?.isDay ?? true
      HStack(alignment: .center, spacing: 16) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 8) {
            Image(systemName: condition.symbol(isDay: isDay))
              .symbolRenderingMode(.multicolor)
              .font(.system(size: 30))
            Text(verbatim: TemperatureFormat.text(forecast.current?.temperatureC, unit: unit))
              .font(.system(size: 34, weight: .semibold).monospacedDigit())
          }
          Text(verbatim: condition.title)
            .font(.callout.weight(.medium))
          if let place {
            Label {
              Text(verbatim: place.name)
            } icon: {
              Image(systemName: place.kind == .located ? "location.fill" : "mappin")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          }
          if let today {
            Text(verbatim: range(today, unit: unit))
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
        .frame(minWidth: 130, alignment: .leading)
        Divider()
        HStack(alignment: .top, spacing: 10) {
          ForEach(days.filter { !forecast.isToday($0, now: now) }.prefix(3)) { day in
            DayColumn(day: day, unit: unit)
          }
        }
        Spacer(minLength: 0)
      }
      .opacity(badge == .none || badge == .refreshing ? 1 : 0.75)
    }

    private func range(_ day: DayForecast, unit: TemperatureUnit) -> String {
      L10n.format(
        "H %@  L %@", TemperatureFormat.text(day.highC, unit: unit),
        TemperatureFormat.text(day.lowC, unit: unit))
    }
  }

  private struct DayColumn: View {
    let day: DayForecast
    let unit: TemperatureUnit

    var body: some View {
      VStack(spacing: 3) {
        Text(
          day.date.noonUTC,
          format: Date.FormatStyle(timeZone: .gmt).weekday(.abbreviated)
        )
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        Image(systemName: WeatherCondition(code: day.code).symbol(isDay: true))
          .symbolRenderingMode(.multicolor)
          .font(.title3)
        Text(verbatim: TemperatureFormat.text(day.highC, unit: unit))
          .font(.caption.weight(.semibold).monospacedDigit())
        Text(verbatim: TemperatureFormat.text(day.lowC, unit: unit))
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .frame(minWidth: 44)
    }
  }

  /// "Updated 5 min ago", plus why the data is not fresh.
  private struct StatusLabel: View {
    let fetchedAt: Date
    let badge: WeatherDisplay.Badge

    var body: some View {
      HStack(spacing: 4) {
        switch badge {
        case .none:
          EmptyView()
        case .refreshing:
          ProgressView().controlSize(.mini)
        case .outdated:
          Image(systemName: "clock.badge.exclamationmark")
        case .offline:
          Image(systemName: "wifi.slash")
        case .failed:
          Image(systemName: "exclamationmark.triangle")
        }
        // The system keeps the age current, so nothing here ticks.
        updatedLabel
        if badge == .offline {
          Text(L10n.string("· offline"))
        }
      }
      .font(.caption2)
      .foregroundStyle(badge == .none || badge == .refreshing ? Color.secondary : Color.orange)
      .lineLimit(1)
    }

    private var updatedLabel: some View {
      let parts = L10n.string("Updated %@ ago").components(separatedBy: "%@")
      return HStack(spacing: 0) {
        if let prefix = parts.first, !prefix.isEmpty {
          Text(prefix)
        }
        Text(fetchedAt, style: .relative)
        if parts.count > 1, !parts[1].isEmpty {
          Text(parts[1])
        }
      }
    }
  }
#endif
