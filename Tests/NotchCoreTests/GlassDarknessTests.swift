import Foundation
import Testing

@testable import NotchCore

/// The "Glass darkness" slider: its mapping to the glass layers, its persistence, and how it
/// reaches the notch presentation.
@MainActor
struct GlassDarknessStyleTests {
  private static let darkening: [(name: String, layer: KeyPath<NotchGlassStyle, Double>)] = [
    ("tint", \.tintOpacity),
    ("scrim top", \.scrimTopOpacity),
    ("scrim bottom", \.scrimBottomOpacity),
  ]
  /// The specular edge gets weaker as the glass gets darker, the reverse of the layers above.
  private static let fading: [(name: String, layer: KeyPath<NotchGlassStyle, Double>)] = [
    ("edge top", \.edgeTopOpacity),
    ("edge bottom", \.edgeBottomOpacity),
  ]
  private static let layers = darkening + fading
  private static let steps = (0...200).map { Double($0) / 200 }

  @Test func clearEndIsTheWidgetLookWithNoBlackLayer() {
    let style = NotchGlassStyle(darkness: 0)
    #expect(style.tintOpacity == 0)
    #expect(style.scrimTopOpacity == 0)
    #expect(style.scrimBottomOpacity == 0)
    #expect(style.edgeTopOpacity == 0.5)
    #expect(style.edgeBottomOpacity == 0.16)
  }

  @Test func darkEndIsTheFormerLook() {
    let style = NotchGlassStyle(darkness: 1)
    #expect(style.tintOpacity == 0.3)
    #expect(style.scrimTopOpacity == 0.7)
    #expect(style.scrimBottomOpacity == 0.55)
    #expect(style.edgeTopOpacity == 0.1)
    #expect(style.edgeBottomOpacity == 0.1)
  }

  @Test func darkeningLayersNeverGetLighter() {
    for layer in Self.darkening {
      let values = Self.steps.map { NotchGlassStyle(darkness: $0)[keyPath: layer.layer] }
      #expect(values == values.sorted(), "\(layer.name) is not monotonic")
      #expect(values.first! < values.last!, "\(layer.name) does not move")
    }
  }

  @Test func specularEdgeNeverGetsBrighterAsTheGlassDarkens() {
    for layer in Self.fading {
      let values = Self.steps.map { NotchGlassStyle(darkness: $0)[keyPath: layer.layer] }
      #expect(values == values.sorted(by: >), "\(layer.name) is not monotonic")
    }
  }

  @Test func everyOpacityStaysBetweenZeroAndOne() {
    for darkness in Self.steps + [-5, 5, .infinity, -.infinity, .nan] {
      let style = NotchGlassStyle(darkness: darkness)
      for layer in Self.layers {
        #expect((0...1).contains(style[keyPath: layer.layer]), "\(layer.name) at \(darkness)")
      }
    }
  }

  @Test func outOfRangeValuesClampToTheEnds() {
    #expect(NotchGlassStyle(darkness: -3) == NotchGlassStyle(darkness: 0))
    #expect(NotchGlassStyle(darkness: -.infinity) == NotchGlassStyle(darkness: 0))
    #expect(NotchGlassStyle(darkness: 7) == NotchGlassStyle(darkness: 1))
    #expect(NotchGlassStyle(darkness: .infinity) == NotchGlassStyle(darkness: 1))
    #expect(NotchGlassStyle.clamped(0.25) == 0.25)
  }

  @Test func notANumberGivesTheDefault() {
    #expect(NotchGlassStyle.clamped(.nan) == NotchGlassStyle.defaultDarkness)
    #expect(
      NotchGlassStyle(darkness: .nan) == NotchGlassStyle(darkness: NotchGlassStyle.defaultDarkness))
  }

  @Test func defaultIsInsideTheRangeAndBetweenTheEnds() {
    let value = NotchGlassStyle.defaultDarkness
    #expect(NotchGlassStyle.darknessRange.contains(value))
    #expect(value > 0 && value < 1)
  }

  @Test func reducedTransparencyAndIncreasedContrastUseTheDarkestStyle() {
    let darkest = NotchGlassStyle(darkness: 1)
    for darkness in [0.0, 0.5, 1.0] {
      #expect(
        NotchGlassStyle(darkness: darkness, reduceTransparency: true, increaseContrast: false)
          == darkest)
      #expect(
        NotchGlassStyle(darkness: darkness, reduceTransparency: false, increaseContrast: true)
          == darkest)
    }
    #expect(
      NotchGlassStyle(darkness: 0.2, reduceTransparency: false, increaseContrast: false)
        == NotchGlassStyle(darkness: 0.2))
  }
}

@MainActor
struct GlassDarknessSettingsTests {
  private let store = InMemoryStore()

  private func load(_ json: String) -> NotchSettings {
    store.setData(Data(json.utf8), forKey: NotchSettings.storageKey)
    return NotchSettings(store: store)
  }

  @Test func newSettingsStartAtTheDefault() {
    #expect(NotchSettings(store: store).values.glassDarkness == NotchGlassStyle.defaultDarkness)
  }

  @Test func settingsStoredBeforeTheSliderExistedGetTheDefault() {
    let settings = load(#"{"theme": "liquidGlass", "visibleActivityLimit": 3}"#)
    #expect(settings.values.glassDarkness == NotchGlassStyle.defaultDarkness)
    #expect(settings.values.theme == .liquidGlass)
    #expect(settings.values.visibleActivityLimit == 3)
  }

  @Test func storedValueSurvivesARestart() {
    let settings = NotchSettings(store: store)
    settings.values.glassDarkness = 0.8
    #expect(NotchSettings(store: store).values.glassDarkness == 0.8)
  }

  @Test func storedValueOutOfRangeIsClamped() {
    #expect(load(#"{"glassDarkness": 4}"#).values.glassDarkness == 1)
    #expect(load(#"{"glassDarkness": -2}"#).values.glassDarkness == 0)
  }

  @Test func storedValueOfTheWrongTypeFallsBackWithoutLosingTheRest() {
    let settings = load(#"{"glassDarkness": "very dark", "theme": "classicBlack"}"#)
    #expect(settings.values.glassDarkness == NotchGlassStyle.defaultDarkness)
    #expect(settings.values.theme == .classicBlack)
  }

  @Test func assigningOutOfRangeOrNaNStaysUsable() {
    let settings = NotchSettings(store: store)
    settings.values.glassDarkness = 9
    #expect(settings.values.glassDarkness == 1)
    settings.values.glassDarkness = -9
    #expect(settings.values.glassDarkness == 0)
    settings.values.glassDarkness = .nan
    #expect(settings.values.glassDarkness == NotchGlassStyle.defaultDarkness)
  }
}

@MainActor
struct GlassDarknessPresentationTests {
  private let hub: NotchHub

  init() {
    hub = NotchHub(store: InMemoryStore())
    hub.host.displays = [.macBook, .external]
    hub.host.pointer = CGPoint(x: 700, y: 500)
  }

  @Test func presentationCarriesTheSliderValue() throws {
    hub.host.expand()
    hub.settings.values.glassDarkness = 0.2
    #expect(try #require(hub.presentation).glassDarkness == 0.2)
    hub.settings.values.glassDarkness = 0.9
    #expect(try #require(hub.presentation).glassDarkness == 0.9)
  }

  @Test func sliderDoesNotChangeWhichSurfaceIsDrawn() throws {
    hub.host.expand()
    for darkness in [0.0, 0.5, 1.0] {
      hub.settings.values.glassDarkness = darkness
      #expect(try #require(hub.presentation).surface == .glass)
    }
    hub.settings.values.theme = .classicBlack
    for darkness in [0.0, 1.0] {
      hub.settings.values.glassDarkness = darkness
      #expect(try #require(hub.presentation).surface == .black)
    }
  }

  @Test func camerahousingStaysOpaqueAtEveryDarkness() throws {
    hub.host.expand()
    for darkness in [0.0, 0.5, 1.0] {
      hub.settings.values.glassDarkness = darkness
      #expect(try #require(hub.presentation).opaqueHeight == 32)
    }
  }
}
