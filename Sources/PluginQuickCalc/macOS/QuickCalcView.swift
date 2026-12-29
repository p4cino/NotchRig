#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct QuickCalcView: View {
    let model: QuickCalcModel

    @State private var selectedCategory: UnitCategory = .length
    @State private var fromUnitID = "len.km"
    @State private var toUnitID = "len.mi"
    @State private var unitSampleValue = "10"

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        header
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 10) {
            if let result = model.lastResult {
              resultCard(result)
            } else {
              emptyCard
            }
            converterCard
            if !model.history.isEmpty {
              historyCard
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
      HStack(spacing: 8) {
        Button {
          model.presentQuickInput()
        } label: {
          Label(L10n.string("Calculate…"), systemImage: "function")
        }
        .buttonStyle(.notchProminent)

        if let result = model.lastResult {
          Button {
            model.copyText(result.copyText)
          } label: {
            Label(L10n.string("Copy"), systemImage: "doc.on.doc")
          }
        }

        Spacer(minLength: 8)

        Text(model.activeRates.sourceDescription)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)

        if model.settings.values.allowManualCurrencyRefresh {
          Button {
            model.refreshCurrencyRates()
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .controlSize(.small)
          .disabled(model.isRefreshingRates)
          .help(L10n.string("Refresh currency rates manually"))
        }
      }
    }

    private func resultCard(_ result: QuickCalcResult) -> some View {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(result.expression)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Text(result.value)
            .font(.title3.monospaced().weight(.semibold))
            .textSelection(.enabled)
          if let detail = result.detail {
            Text(detail)
              .font(.caption2.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Spacer()
        Text(result.sourceBadge)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .notchCard()
    }

    private var emptyCard: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(L10n.string("Press Calculate… to evaluate math, units, or currency offline."))
          .font(.caption)
          .foregroundStyle(.secondary)
        Text(L10n.string("Examples:  15% of 240  ·  0xff + 1  ·  1 GiB to MB  ·  50 USD to EUR"))
          .font(.caption2.monospaced())
          .foregroundStyle(.tertiary)
      }
      .notchCard()
    }

    private var converterCard: some View {
      let units = UnitConverter.units(in: selectedCategory)
      let fromUnit = units.first { $0.id == fromUnitID } ?? units.first
      let toUnit = units.first { $0.id == toUnitID } ?? units.dropFirst().first ?? units.first
      let previewText: String = {
        guard let fromUnit, let toUnit, let number = Double(unitSampleValue),
          let converted = try? UnitConverter.convert(number, from: fromUnit, to: toUnit)
        else { return "—" }
        return converted.formattedValue
      }()

      return HStack(spacing: 6) {
        Picker(L10n.string("Category"), selection: $selectedCategory) {
          ForEach(UnitCategory.allCases) { category in
            Text(category.displayName).tag(category)
          }
        }
        .labelsHidden()
        .frame(maxWidth: 120)
        .onChange(of: selectedCategory) {
          let nextUnits = UnitConverter.units(in: selectedCategory)
          fromUnitID = nextUnits.first?.id ?? ""
          toUnitID = nextUnits.dropFirst().first?.id ?? nextUnits.first?.id ?? ""
        }

        Picker(L10n.string("From"), selection: $fromUnitID) {
          ForEach(units) { unit in
            Text(unit.symbol).tag(unit.id)
          }
        }
        .labelsHidden()
        .frame(maxWidth: 72)

        Image(systemName: "arrow.right")
          .font(.caption2)
          .foregroundStyle(.secondary)

        Picker(L10n.string("To"), selection: $toUnitID) {
          ForEach(units) { unit in
            Text(unit.symbol).tag(unit.id)
          }
        }
        .labelsHidden()
        .frame(maxWidth: 72)

        Spacer(minLength: 4)

        Button {
          if let fromUnit, let toUnit {
            _ = model.submit("\(unitSampleValue) \(fromUnit.symbol) to \(toUnit.symbol)")
          }
        } label: {
          Text(previewText)
            .font(.caption.monospaced())
        }
        .controlSize(.small)
      }
      .notchCard()
    }

    private var historyCard: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(L10n.string("Recent"))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Spacer()
          Button(L10n.string("Clear"), role: .destructive) {
            model.clearHistory()
          }
          .controlSize(.small)
        }
        ForEach(Array(model.history.prefix(4).enumerated()), id: \.offset) { _, item in
          HStack(spacing: 8) {
            Text(item.expression)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(1)
            Spacer()
            Text(item.value)
              .font(.caption.monospaced().weight(.medium))
            Button {
              model.copyText(item.copyText)
            } label: {
              Image(systemName: "doc.on.doc")
            }
            .controlSize(.small)
          }
        }
      }
      .notchCard()
    }
  }
#endif
