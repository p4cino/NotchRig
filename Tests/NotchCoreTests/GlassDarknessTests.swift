import Foundation
import NotchTestSupport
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
    ("scrim below housing", \.scrimBelowHousingOpacity),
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
    #expect(style.scrimBelowHousingOpacity == 0)
    #expect(style.edgeTopOpacity == 0.5)
    #expect(style.edgeBottomOpacity == 0.16)
  }

  @Test func darkEndIsTheFormerLook() {
    let style = NotchGlassStyle(darkness: 1)
    #expect(style.tintOpacity == 0.3)
    #expect(style.scrimTopOpacity == 0.7)
    #expect(style.scrimBottomOpacity == 0.55)
    // Below a camera housing the old gradient started at fully black.
    #expect(style.scrimBelowHousingOpacity == 1)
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

  @Test func scrimBelowTheHousingIsNeverLighterThanTheOneAtTheTop() {
    for darkness in Self.steps {
      let style = NotchGlassStyle(darkness: darkness)
      #expect(style.scrimBelowHousingOpacity >= style.scrimTopOpacity, "at \(darkness)")
    }
    // Middle of the slider: the top scrim (0.35) still leads the squared ramp (0.25).
    #expect(NotchGlassStyle(darkness: 0.5).scrimBelowHousingOpacity == 0.35)
    // Near the dark end the squared ramp (0.81) overtakes the top scrim (0.63).
    #expect(NotchGlassStyle(darkness: 0.9).scrimBelowHousingOpacity > 0.8)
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

  @Test func defaultIsTheChosenOneAndBetweenTheEnds() {
    // 0.5 keeps white text at 4.3:1 over a near-white wallpaper; see ARCHITECTURE.md.
    #expect(NotchGlassStyle.defaultDarkness == 0.5)
    #expect(NotchGlassStyle.darknessRange.contains(NotchGlassStyle.defaultDarkness))
  }

  @Test func reducedTransparencyAndIncreasedContrastUseTheNearlyOpaqueStyle() {
    let accessible = NotchGlassStyle.accessible
    for darkness in [0.0, 0.5, 1.0, .nan] {
      #expect(
        NotchGlassStyle(darkness: darkness, reduceTransparency: true, increaseContrast: false)
          == accessible)
      #expect(
        NotchGlassStyle(darkness: darkness, reduceTransparency: false, increaseContrast: true)
          == accessible)
    }
    // Darker than the dark end of the slider, in every layer that darkens.
    let darkest = NotchGlassStyle(darkness: 1)
    for layer in Self.darkening {
      #expect(accessible[keyPath: layer.layer] >= darkest[keyPath: layer.layer], "\(layer.name)")
    }
    #expect(accessible.scrimBottomOpacity >= 0.9)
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

  @Test func cameraHousingStaysOpaqueAtEveryDarkness() throws {
    hub.host.expand()
    for darkness in [0.0, 0.5, 1.0] {
      hub.settings.values.glassDarkness = darkness
      #expect(try #require(hub.presentation).opaqueHeight == 32)
    }
  }
}
