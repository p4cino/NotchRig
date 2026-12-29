#if os(macOS)
  import SwiftUI

  struct QuickCalcSettingsView: View {
    let model: QuickCalcModel

    @State private var rateDrafts: [CurrencyCode: String] = [:]
    @State private var rateError: String?

    var body: some View {
      @Bindable var settings = model.settings

      VStack(alignment: .leading, spacing: 12) {
        Toggle(
          L10n.string("Hide quick-input panel from screen capture"),
          isOn: $settings.values.hideInputFromScreenCapture)

        Divider()

        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(L10n.string("Currency rates (1 EUR = …)"))
              .font(.headline)
            Spacer()
            Text(model.activeRates.dateLabel)
              .font(.caption)
              .foregroundStyle(.secondary)
          }

          Text(
            L10n.string(
              "Bundled static reference rates are used offline with zero network requests by default."
            )
          )
          .font(.caption)
          .foregroundStyle(.secondary)

          ForEach(CurrencyCode.nonBaseCodes) { code in
            HStack {
              Text(code.rawValue)
                .font(.caption.monospaced().weight(.semibold))
                .frame(width: 40, alignment: .leading)
              TextField(
                formattedRate(code),
                text: Binding(
                  get: { rateDrafts[code] ?? formattedRate(code) },
                  set: { rateDrafts[code] = $0 }
                )
              )
              .textFieldStyle(.roundedBorder)
              .font(.caption.monospaced())
              .frame(width: 110)
              Button(L10n.string("Save")) {
                if let draft = rateDrafts[code] {
                  rateError = model.updateCustomRate(draft, for: code)
                  if rateError == nil {
                    rateDrafts[code] = formattedRate(code)
                  }
                }
              }
              .controlSize(.small)
            }
          }

          if let rateError {
            Text(rateError)
              .font(.caption)
              .foregroundStyle(.red)
          }

          HStack {
            Button(L10n.string("Reset to Static Rates")) {
              model.resetRatesToBundled()
              rateDrafts = [:]
              rateError = nil
            }
            Spacer()
          }
        }

        Divider()

        Toggle(isOn: $settings.values.allowManualCurrencyRefresh) {
          VStack(alignment: .leading, spacing: 2) {
            Text(L10n.string("Allow manual currency refresh"))
            Text(
              L10n.string(
                "Off by default. Sends a single HTTPS GET to api.frankfurter.dev only when you click Refresh."
              )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          }
        }

        HStack {
          Button {
            model.refreshCurrencyRates()
          } label: {
            if model.isRefreshingRates {
              ProgressView()
                .controlSize(.small)
            } else {
              Label(L10n.string("Refresh Rates Now"), systemImage: "arrow.clockwise")
            }
          }
          .disabled(!settings.values.allowManualCurrencyRefresh || model.isRefreshingRates)

          if let status = model.statusMessage {
            Text(status)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }
      .onAppear { syncDrafts() }
      .onChange(of: model.activeRates) { syncDrafts() }
    }

    private func formattedRate(_ code: CurrencyCode) -> String {
      let value = model.activeRates.rate(for: code) ?? 1.0
      return String(format: "%.4f", value)
    }

    private func syncDrafts() {
      var updated: [CurrencyCode: String] = [:]
      for code in CurrencyCode.nonBaseCodes {
        updated[code] = formattedRate(code)
      }
      rateDrafts = updated
    }
  }
#endif
