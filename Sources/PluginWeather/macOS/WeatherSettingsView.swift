#if os(macOS)
  import SwiftUI

  /// The city search and its result list, the unit, and what the plugin sends.
  ///
  /// Settings exist only while the plugin is enabled, so a disabled plugin has no way to search
  /// or to ask for the location.
  struct WeatherSettingsView: View {
    let model: WeatherModel
    @State private var query = ""

    var body: some View {
      placeSection
      Picker(
        "Temperature",
        selection: Binding(get: { model.preferences.unit }, set: { model.setUnit($0) })
      ) {
        Text("Automatic (follows the region)").tag(TemperatureUnitSetting.automatic)
        Text("Celsius").tag(TemperatureUnitSetting.celsius)
        Text("Fahrenheit").tag(TemperatureUnitSetting.fahrenheit)
      }
      PrivacyNote()
    }

    @ViewBuilder private var placeSection: some View {
      if let place = model.place {
        LabeledContent("Place") {
          Text(verbatim: place.detail.isEmpty ? place.name : "\(place.name), \(place.detail)")
            .lineLimit(1)
          Button("Forget", role: .destructive, action: model.forgetPlace)
        }
        if place.kind == .located {
          Text(
            "Saved from one location reading, rounded to about 1 km, on this Mac only. "
              + "Press “Use my location” again after you move."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
      LabeledContent("City") {
        TextField("City", text: $query, prompt: Text("Search for a city"))
          .labelsHidden()
          .onSubmit(search)
        Button("Search", action: search)
          .disabled(OpenMeteo.normalizedQuery(query) == nil)
      }
      results
      LabeledContent("Location") {
        LocationButton(model: model)
      }
    }

    private func search() {
      model.searchCities(query)
    }

    @ViewBuilder private var results: some View {
      switch model.search {
      case .idle:
        EmptyView()
      case .searching:
        ProgressView().controlSize(.small)
      case .empty:
        Text("No city found.")
          .font(.caption)
          .foregroundStyle(.secondary)
      case .failed(let error):
        Label(error.message, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.secondary)
      case .results(let places):
        ForEach(places) { place in
          Button {
            model.choose(place)
            query = ""
          } label: {
            Text(verbatim: place.detail.isEmpty ? place.name : "\(place.name), \(place.detail)")
              .lineLimit(1)
          }
          .buttonStyle(.link)
        }
      }
    }
  }

  private struct PrivacyNote: View {
    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(
          "What leaves this Mac: the position of your city, rounded to two decimals (about 1 km), "
            + "goes to api.open-meteo.com while this tab is open and the forecast is older than "
            + "30 minutes. A city search sends the text you typed to geocoding-api.open-meteo.com. "
            + "No account, key, name or device identifier is sent. Like any server, Open-Meteo "
            + "sees your IP address. Your location is read only after you press “Use my "
            + "location”, once, and kept on this Mac."
        )
        Text(
          "Weather data by Open-Meteo.com (CC BY 4.0). Their free service is for non-commercial use."
        )
        Link(
          "open-meteo.com",
          destination: URL(string: "https://open-meteo.com") ?? URL(fileURLWithPath: "/"))
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
#endif
