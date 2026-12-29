# Backlog produktu: Notch Hub

Darmowa aplikacja open source na macOS: bez paywalla, kont i telemetrii, z danymi tylko na Macu
użytkownika. Wyłącznie Apple Silicon (`arm64`) i macOS 26.0+.

Szczegóły techniczne opisuje [`ARCHITECTURE.md`](ARCHITECTURE.md). Zakres i kryteria akceptacji
zadań, które mają issue na GitHubie, są rozstrzygane w issue.

> **Uwaga (mapowanie fal i ID):** część identyfikatorów `PLG-*` w tabelach poniżej rozjechała się z
> tytułami otwartych GitHub Issues (`#20`–`#47`). Autorytatywnym źródłem zakresu, ID oraz kolejności
> realizacji jest [`docs/ORCHESTRATION_PLAN.md`](docs/ORCHESTRATION_PLAN.md) oraz same issue.

## Legenda

- **Priorytet:** P0 = fundament, P1 = główna wartość produktu, P2 = rozszerzenie, P3 = opcjonalne.
- **Status:** ✅ gotowe · 🟡 kod gotowy, otwarta weryfikacja · ⬜ do zrobienia.
- **⚠️ Spike:** wykonalność niepewna. Najpierw prototyp i decyzja, dopiero potem implementacja.
- **Uprawnienia:** zgody macOS, o które wtyczka poprosi przy pierwszym użyciu funkcji.

## Definition of Done każdej wtyczki

1. Osobny moduł SPM zależny tylko od `NotchPluginSDK` (i ewentualnie współdzielonej biblioteki wtyczek).
2. `isEnabledByDefault = true` dla wbudowanych, przełącznik w *Settings › Plugins*.
3. Test, że po `stop()` nie zostają zadania, obserwatory, procesy, komendy ani Live Activities.
4. Test, że wyłączona wtyczka nie prosi o uprawnienia.
5. Swift 6 bez ostrzeżeń, testy logiki, zielone CI na macOS 26 i 27.
6. Plan sprawdzony przed kodowaniem i niezależny audyt kodu przed merge (bramka jakości z issue).

---

## E0. Core

Tylko okno, rejestr wtyczek, koordynacja aktywności, paleta komend, ustawienia i filtr skupienia.

| ID | Zadanie | Prio | Status |
| --- | --- | --- | --- |
| CORE-01 | Silnik okna: `NSPanel`, geometria notcha i pigułki, wiele ekranów, podążanie za aktywnym ekranem ([#1](https://github.com/p4cino/cmw-ai-apple/issues/1)) | P0 | 🟡 |
| CORE-02 | Wygląd Liquid Glass i Classic Black przełączany na żywo, ukrywanie przed przechwytywaniem ekranu ([#1](https://github.com/p4cino/cmw-ai-apple/issues/1)) | P0 | 🟡 |
| CORE-03 | `NotchPlugin`, `PluginRegistry`, *Settings › Plugins*, zerowy narzut wyłączonej wtyczki ([#2](https://github.com/p4cino/cmw-ai-apple/issues/2)) | P0 | 🟡 |
| CORE-04 | `LiveActivityCoordinator`: 1–3 aktywności naraz w kompaktowym notchu (ustawienie, domyślnie 2), rozwinięty pasek pokazuje wszystkie i przycina po ok. 4–5, Smart Context ([#2](https://github.com/p4cino/cmw-ai-apple/issues/2)) | P0 | 🟡 |
| CORE-05 | `CommandPaletteRegistry`, host ustawień, filtr skupienia (App Intents, [#24](https://github.com/p4cino/cmw-ai-apple/issues/24)) | P0 | 🟡 |
| CORE-06 | Własna kolejność priorytetów ustawiana przez użytkownika (PR [#107](https://github.com/p4cino/cmw-ai-apple/pull/107)): `NotchSettings.activityPriorityOrder`, `LiveActivityCoordinator` (tie-break po priorytecie krytycznym, Smart Context i poziomie priorytetu), UI w *Settings › General › Live Activities › Priority Order*; zweryfikowane lokalnie testami jednostkowymi (`CustomPriorityOrderTests`) | P1 | ✅ |
| CORE-07 | Konfigurowalny globalny skrót palety, bez uprawnienia Accessibility | P1 | 🟡 |
| CORE-08 | Uruchamianie przy logowaniu (`SMAppService`, [#24](https://github.com/p4cino/cmw-ai-apple/issues/24)) | P1 | 🟡 |
| CORE-09 | Lokalizacja PL i EN (String Catalogs, PR [#110](https://github.com/p4cino/cmw-ai-apple/pull/110)): `Localizable.xcstrings` w `NotchCore` (143 klucze w tym PR, dziś 187) i `NotchHubApp` (11 kluczy), `defaultLocalization: "en"`, zasoby w `#if os(macOS)`, helpery `NotchStrings` / `AppStrings`; zweryfikowane przez `xcstringstool compile --dry-run`, `LocalizationCatalogTests` i sondę `Bundle(url:)` w `.app`. Nieuruchomione lokalnie: CI Linux `swift:6.2`. `Packaging/Info.plist.template` deklaruje już `CFBundleLocalizations` (`en`, `pl`; PR [#126](https://github.com/p4cino/cmw-ai-apple/pull/126), z testem zgodności z katalogiem tłumaczeń); nie uruchomiono podpisanego `.app` z systemem przełączonym na polski | P1 | 🟡 |
| CORE-10 | Ukrywanie wybranych wtyczek w filtrze skupienia (PR [#112](https://github.com/p4cino/cmw-ai-apple/pull/112)). 🟡 Kod i testy gotowe: ukryta wtyczka traci zakładkę, komendy palety i niekrytyczne aktywności, aktywność krytyczna nadal się pokazuje; nic nie jest wyłączane ani zapisywane (tylko `NotchHub.focusPolicy` w pamięci), wybór obejmuje też wykryte wtyczki zewnętrzne. Metadane `Metadata.appintents` wyodrębniono i sprawdzono; nie próbowano w *System Settings › Focus* na Macu z włączonym Focusem | P2 | 🟡 |
| CORE-11 | Onboarding: pierwsze uruchomienie i wybór wtyczek, bez próśb o uprawnienia (PR [#113](https://github.com/p4cino/cmw-ai-apple/pull/113)). 🟡 Kod i testy gotowe: okno z grupami wtyczek, presetami Default / Essentials / Minimal / Everything, `PluginRegistry.deferActivation()` (żadna wtyczka nie startuje przed *Done* lub *Skip*), wynik w `NotchSettings.onboardingStatus`, ponowne otwarcie w *Settings › General › Welcome*. Okno wyrenderowano tylko raz, na wtyczkach demo, w narzędziu do zrzutów (`docs/screenshots/onboarding.png`); nie widziano go przy prawdziwym pierwszym uruchomieniu (fokus okna aplikacji z paska menu, dłuższe wiersze wtyczek), a użytkownik po aktualizacji, który nigdy nie zmienił żadnego ustawienia ani przełącznika wtyczki, nie ma zapisu `core.settings` i zobaczy okno jeden raz | P2 | 🟡 |
| CORE-12 | ⚠️ Spike: ekran z „kamerą-wyspą” Apple (MacBook Pro z PROLED, według źródła konkurenta od listopada 2026). Wstępny spike [`docs/spikes/camera-island-geometry.md`](docs/spikes/camera-island-geometry.md): **Wait for hardware / Defer** — na dostępnym Macu (`Mac17,8`, `MacBook Pro (16-inch, M5 Pro)`, zwykły notch Liquid Retina XDR) i w `MacOSX.sdk 27.3` brak sprzętu z kamerą-wyspą i brak nowych publicznych API poza `safeAreaInsets` / `auxiliaryTop*Area`; issue [#66](https://github.com/p4cino/cmw-ai-apple/issues/66) zostaje otwarte do pomiaru na prawdziwym sprzęcie (z przeglądu konkurencji) | P2 | ⬜ |
| CORE-13 | Ustawienia osobno dla każdego ekranu (tryb, wygląd, wtyczki), nie tylko podążanie za aktywnym ekranem ([#67](https://github.com/p4cino/cmw-ai-apple/issues/67), z przeglądu konkurencji). 🟡 Kod i testy gotowe: konfiguracja po stabilnym UUID ekranu (pokazywanie notcha, motyw, tryb otwierania, widoczne wtyczki), wybór ekranu w *Ustawienia › Ogólne*, bez zmian dla ekranu bez własnej konfiguracji. Nie sprawdzono na prawdziwych dwóch ekranach | P3 | 🟡 |

Wraz z #24 doszły ustawienia ogólne: wybór ekranu, wyzwalacz notcha (najechanie i klik) i jego
opóźnienia, uruchamianie przy logowaniu oraz filtr skupienia zastosowany od razu, bez restartu.
Filtr skupienia i `SMAppService` da się sprawdzić tylko w spakowanym `.app` (DIST-01), więc CORE-05
i CORE-08 zostają 🟡 do próby na Macu.

Na runnerach CI z macOS 26 i 27 sprawdzono tryb pigułki, zmianę motywu na żywo, ukrywanie przed
`screencapture` i zużycie CPU w spoczynku (< 0,2%). Do domknięcia CORE-01 i CORE-02 zostaje test na
fizycznym MacBooku: położenie przy notchu, przełączanie ekranów, pełny ekran, gesty i wygląd szkła.

---

## E1. Media i audio

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-MEDIA-01 | `MediaProvider` i współdzielona biblioteka `PluginMediaCore`: stan, okładka, czas, przewijanie, wybór źródła ([#6](https://github.com/p4cino/cmw-ai-apple/issues/6)) | P1 | – |
| PLG-MEDIA-02 | `PluginSpotify` i `PluginAppleMusic`, dwie niezależne wtyczki ([#6](https://github.com/p4cino/cmw-ai-apple/issues/6)) | P1 | Automation |
| PLG-MEDIA-03 | Kolejka Spotify przez OAuth PKCE z Client ID użytkownika (PR [#118](https://github.com/p4cino/cmw-ai-apple/pull/118)). 🟡 Kod i testy gotowe: logowanie przez przeglądarkę i przekierowanie na `http://127.0.0.1/callback` (wspólny moduł `OAuthLoopback`), tokeny w Keychain, odświeżanie, lista „Playing Next” w odtwarzaczu. 🟡 Nie użyto prawdziwego konta, Client ID ani panelu Spotify; dokumentacja Spotify jest niespójna co do przekierowania bez portu (patrz decyzje niżej) | P2 | Keychain |
| PLG-MEDIA-04 | `PluginYouTubeMusic` ([#32](https://github.com/p4cino/cmw-ai-apple/issues/32)): utwór z YouTube Music w Safari lub Chrome przez Automation, z miniodtwarzaczem. Opcjonalny fallback to `mediaremote-adapter`, który użytkownik instaluje sam | P2 | Automation |
| PLG-MEDIA-05 | `PluginLyrics` ([#29](https://github.com/p4cino/cmw-ai-apple/issues/29)): zsynchronizowane teksty z LRCLIB po HTTPS, z lokalnym cache; klik w linię przewija utwór. Wysyła tytuł i wykonawcę, więc wymaga jasnej informacji | P2 | – |
| PLG-MEDIA-06 | Waveform z Core Audio process tap. ✅ Kod i testy gotowe jako `PluginAudioWaveform` ([#25](https://github.com/p4cino/cmw-ai-apple/issues/25)): tap tylko gdy widok jest na ekranie i coś gra, prośba o zgodę dopiero po *Connect*, bez animacji zastępczej (bez dźwięku pokazuje podpowiedź). 🟡 Nie sprawdzono na prawdziwym tapie i prawdziwym wyjściu audio | P2 | System Audio Recording |
| PLG-MEDIA-07 | Przełączanie wyjścia audio (Core Audio). ✅ Kod i testy gotowe jako `PluginAudioOutput` ([#25](https://github.com/p4cino/cmw-ai-apple/issues/25)): lista urządzeń z rodzajem połączenia, przełączenie jednym kliknięciem lub z palety, śledzi zmiany z zewnątrz bez odpytywania. 🟡 Nie sprawdzono z prawdziwymi AirPods, USB i HDMI | P1 | – |
| PLG-MEDIA-08 | [#69](https://github.com/p4cino/cmw-ai-apple/issues/69) (zamknięte, PR [#136](https://github.com/p4cino/cmw-ai-apple/pull/136)). 🟡 Kod i testy gotowe: kolejka „Playing Next” i kliknięcie, by przeskoczyć do utworu (`MediaQueueProvider.canPlayQueuedTrack` / `playQueuedTrack`, `NowPlayingView.UpNextList` dopasowane do `608 × 192 pt`, limit `50`): `PluginAppleMusic` (uczciwa pusta kolejka przy `shuffle enabled`, separatory `\u{1E}` / `\u{1F}`, `apple-music-db:<int>` przez `argv`) i `PluginYouTubeMusic` (kolejka DOM w jednym wywołaniu `stateJavaScript`, zero dodatkowego odpytywania, `playQueueItemScript` przez `argv`, fallback czyści kolejkę). `PluginSpotify` pozostaje tylko do odczytu (bez zakresu `user-modify-playback-state`). Nie sprawdzono na prawdziwym Music.app ani YouTube Music. Z przeglądu konkurencji | P3 | zależnie od źródła |
| PLG-MEDIA-09 | [#70](https://github.com/p4cino/cmw-ai-apple/issues/70). 🟡 Kod i testy gotowe (spike [`docs/spikes/compact-music-visualizer.md`](docs/spikes/compact-music-visualizer.md), implementacja PR [#135](https://github.com/p4cino/cmw-ai-apple/pull/135)): `NotchPluginSDK 1.1.0`, `AudioVisualizerSpec` (`3...8`, domyślnie `5`), bezblokadowy `AudioLevelSink` (`Synchronization`, `InlineArray<8, Atomic<UInt32>>`, zero `@unchecked Sendable`), `LiveActivity.Content.audioVisualizer`, `AudioLevelChannelRegistry` z synchronicznym czyszczeniem w `PluginRegistry.release`, `NotchHub.visibleCompactAudioVisualizerChannels`, obowiązkowy renderer `CALayer` `CompactVisualizerView` (`20 Hz` `DispatchSourceTimer` dla `.live`, `CABasicAnimation` po stronie render servera dla `.decorative`, statyczne paski przy Reduce Motion), obserwatory snu / blokady / Reduce Motion w `NotchWindowController`, oraz `CompactVisualizerMode` w `PluginAudioWaveform` domyślnie **`.off`** z **`priority: .ambient`** i **`relevantContexts: []`**. Nie sprawdzono na prawdziwym Process Tap, śnie/blokadzie ekranu, Reduce Motion ani wpływu na baterię. Z przeglądu konkurencji | P3 | – |

Kod PLG-MEDIA-01, PLG-MEDIA-02, PLG-MEDIA-04, PLG-MEDIA-05, PLG-MEDIA-06 i PLG-MEDIA-07 jest gotowy. Do domknięcia zostają: test
na Macu z zalogowanym Spotify i prawdziwą biblioteką Music oraz niezależny przegląd architektury i
audyt kodu wymagane w #6, a dla YouTube Music i tekstów próba z prawdziwą przeglądarką i prawdziwym
LRCLIB.

**Ryzyko:** od macOS 15.4 prywatny MediaRemote jest ograniczony, więc nie może być fundamentem.

---

## E2. Codzienne narzędzia

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-CAL-01 | Kalendarz: odliczanie do spotkania, **Join** (Meet, Zoom, Teams, Webex, Whereby, Jitsi), widok dnia i tygodnia ([#5](https://github.com/p4cino/cmw-ai-apple/issues/5)). 🟡 Kod gotowy, zostaje test na Macu z prawdziwym kalendarzem | P1 | Calendars |
| PLG-TIME-01 | Timery: Focus, Pomodoro, stoper z okrążeniami ([#5](https://github.com/p4cino/cmw-ai-apple/issues/5)). 🟡 Logika, UI, komendy i aktywności gotowe | P0 | – |
| PLG-TIME-02 | Powiadomienie systemowe i dźwięk po zakończeniu timera, zachowanie timera po restarcie. 🟡 Kod i testy gotowe w `PluginTimers` (PR [#105](https://github.com/p4cino/cmw-ai-apple/pull/105)): opcjonalne powiadomienia `UNUserNotificationCenter` (domyślnie wyłączone, bramkowane na pakiet `.app`), lokalny dźwięk systemowy `Glass` (domyślnie włączony) oraz trwały zapis `activeSession` / `activeStopwatch` z progiem `staleCompletionThreshold = 3600 s`; zostaje weryfikacja prawdziwych powiadomień i dźwięku po restarcie `.app` | P1 | Notifications |
| PLG-FILE-01 | File Shelf: drag & drop, AirDrop, przypięte foldery, Zip/Unzip, czyszczenie ([#4](https://github.com/p4cino/cmw-ai-apple/issues/4)). 🟡 Logika, UI, komendy i aktywność gotowe | P1 | – |
| PLG-FILE-02 | Postęp pobierania plików w Downloads. ✅ Kod i testy gotowe jako `PluginDownloadsActivity` ([#31](https://github.com/p4cino/cmw-ai-apple/issues/31)): obserwacja folderu przez `DispatchSource`, prawdziwy pasek postępu dla Safari, sam rozmiar dla Chrome, Brave, Arc, Edge i Firefoksa, przeciąganie gotowego pliku z notcha. Folder jest dotykany dopiero po *Connect*. 🟡 Nie sprawdzono z prawdziwymi przeglądarkami | P2 | dostęp do folderu Downloads |
| PLG-CAM-01 | Lustro z kamery (`PluginCameraMirror`, [#22](https://github.com/p4cino/cmw-ai-apple/issues/22)). Kamera działa tylko, gdy podgląd jest widoczny. 🟡 Kod i testy gotowe, zostaje test z prawdziwą kamerą | P1 | Camera |
| PLG-CAM-02 | Globalne wyciszanie mikrofonu ze stanem w notchu (`PluginMicMute`, [#22](https://github.com/p4cino/cmw-ai-apple/issues/22), Core Audio) oraz konfigurowalny globalny skrót klawiszowy Carbon bez uprawnienia Accessibility (PR [#103](https://github.com/p4cino/cmw-ai-apple/pull/103), sygnatura `NHMM`, zalecany `⌥⇧M`, domyślnie nieustawiony). 🟡 Kod i testy gotowe; zostaje test na prawdziwych mikrofonach i weryfikacja konfliktu/wyzwolenia globalnego skrótu | P1 | – |
| PLG-HUD-01 | ⚠️ Spike: HUD głośności i jasności w notchu (`PluginSystemHUD`, [#20](https://github.com/p4cino/cmw-ai-apple/issues/20)). 🟡 Kod i testy gotowe (publiczne CoreAudio + IOKit, bez prywatnych API i uprawnień); zostaje weryfikacja na fizycznym MacBooku. Ukrycie systemowego HUD nadal nie ma publicznego API | P2 | – |
| PLG-PWR-01 | Keep Awake z limitem czasu (`PluginKeepAwake`, [#20](https://github.com/p4cino/cmw-ai-apple/issues/20)): asercje IOKit i `ProcessInfo`, zwalniane synchronicznie w `stop()`. 🟡 Kod i testy gotowe; zostaje weryfikacja na Macu | P1 | – |
| PLG-PWR-02 | Bateria (`PluginBattery`, [#20](https://github.com/p4cino/cmw-ai-apple/issues/20)): poziom, stan ładowania, tryb niskiego zużycia i moc w watach (IOKit). 🟡 Kod i testy gotowe; zostaje weryfikacja na Macu | P1 | – |

---

## E3. Dev Hub

Flagowy przepływ: **Jira → repozytorium → `git worktree` → OpenSpec → agent → PR**
([#3](https://github.com/p4cino/cmw-ai-apple/issues/3)).

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-DEV-00 | ⚠️ Spike: pełny przepływ z jednym agentem. Wynik: schemat Keychain, format mapowania repo, sprzątanie worktree | P1 | – |
| PLG-DEV-01 | `PluginJira`: REST API v3 (`/rest/api/3/search/jql`), własny JQL, token w Keychain | P1 | Keychain |
| PLG-DEV-02 | Mapowanie prefiksu projektu na repo, gałąź bazową i hook po utworzeniu worktree | P1 | – |
| PLG-DEV-03 | Izolowany `git worktree` na zadanie (`feat/<KEY>-<slug>`): tworzenie, wznawianie, bezpieczne usuwanie | P1 | – |
| PLG-DEV-04 | OpenSpec v2.4: inicjalizacja i tryby **Propose** oraz **Propose + Apply** | P1 | – |
| PLG-DEV-05 | `AgentRunner` i wspólny model zdarzeń, adaptery Claude Code, Cursor, Antigravity i Codex. 🟡 Kod i testy gotowe, w tym `CodexEventDecoder` dla `codex exec --json -- <prompt>` i `RunnerTemplate.codex` (PR [#102](https://github.com/p4cino/cmw-ai-apple/pull/102)); zostaje próba z prawdziwym uruchomieniem Codex CLI | P1 | – |
| PLG-DEV-06 | Zatwierdzanie akcji agenta w notchu (**Approve / Deny**), priorytet krytyczny | P1 | – |
| PLG-DEV-07 | Edytowalne szablony poleceń, by dodać agenta bez zmian w kodzie (PR [#116](https://github.com/p4cino/cmw-ai-apple/pull/116)). 🟡 Kod i testy gotowe: *Custom Agents* w `PluginAIAgents` (tablica argumentów z szablonami, placeholdery `{ticket.key}`, `{ticket.title}`, `{ticket.description}`, `{prompt}`, `{worktree}`, reguła `--` / `--opt={prompt}`, minimalne środowisko, zatwierdzenie dokładnego polecenia w notchu przy pierwszym uruchomieniu). Nie uruchomiono żadnego prawdziwego CLI; edytor i widok zatwierdzenia nie były oglądane w działającej aplikacji | P2 | – |
| PLG-DEV-08 | Monitor PR i CI: status checków, review, konflikty. 🟡 Kod i testy gotowe jako `PluginGitPRMonitor` (GitHub; issue [#23](https://github.com/p4cino/cmw-ai-apple/issues/23), tam oznaczone jako „PLG-DEV-04”) oraz dostawca GitLab REST API v4 (PR [#104](https://github.com/p4cino/cmw-ai-apple/pull/104): `GitLabProvider`, `GitLabParser`, nagłówek `PRIVATE-TOKEN`, Keychain `dev.notchhub.gitprmonitor.gitlab`, walidowany host HTTPS domyślnie `https://gitlab.com`). Zostaje próba z prawdziwymi kontami i tokenami GitHub oraz GitLab | P1 | Keychain |
| PLG-DEV-09 | ⚠️ Spike: limity i zużycie AI. ✅ Zamknięty jako `PluginAIQuota` ([#30](https://github.com/p4cino/cmw-ai-apple/issues/30)) z trzema dostawcami: GitHub Copilot (API billingowe, klucz użytkownika), Claude (tylko organizacje API, wydatki wobec budżetu) i Codex (lokalne logi `rollout-*.jsonl`). Cursor i Gemini nie mają legalnego źródła dla zwykłego użytkownika i są oznaczone jako nieobsługiwane. 🟡 Odpowiedzi dostawców sprawdzono tylko na fixture'ach, nie na prawdziwych kontach | P2 | Keychain |
| PLG-DEV-10 | Polecenia z notcha. ✅ Kod i testy gotowe jako `PluginNotchTerminal` ([#38](https://github.com/p4cino/cmw-ai-apple/issues/38)): uruchamianie dopiero po *Run Command…*, domyślnie bezpośrednio (argv, bez powłoki), powłoka `/bin/zsh -c` jako ustawienie z ostrzeżeniem, czyste środowisko, historia 50 pozycji w pliku 0600, wynik zapisywany tylko na życzenie. 🟡 Nie sprawdzono w prawdziwym panelu (fokus, IME) ani z prawdziwymi poleceniami | P2 | – |

**Stan:** 🟡 PLG-DEV-00 – PLG-DEV-07. Kod i testy są gotowe (w tym adapter Codex CLI z PR #102); otwarta jest próba na Macu z prawdziwym
kontem Jira i prawdziwymi uruchomieniami agentów (w tym Codex CLI). Opis: [`docs/DEV_HUB.md`](docs/DEV_HUB.md).

**Zasady bezpieczeństwa**

- Treść zgłoszenia jest niezaufana. Trafia do procesu jako osobny argument, nigdy przez powłokę.
- Push i zmiana statusu w Jirze tylko po wyraźnym włączeniu.
- Worktree z niezacommitowanymi zmianami nigdy nie jest usuwany bez potwierdzenia.

**Ustalenia (grudzień 2026)**

- Codex nie ma `--output-format stream-json`; odpowiednikiem jest `codex exec --json`. Format zdarzeń
  różni się też między pozostałymi agentami, stąd osobne adaptery.
- OpenSpec 2.x używa `/openspec-propose` i `/openspec-apply-change` zamiast `/opsx:*` z wersji 1.x
  i wymaga Node.js 22.20+. `/openspec-propose` zawsze kończy na planie, więc **Propose + Apply** to dwa
  uruchomienia agenta.
- Claude Code wymaga `--verbose` przy `stream-json`, a pyta o zgodę tylko wtedy, gdy polecenie dostaje
  przez standardowe wejście.
- Antigravity przyjmuje polecenie jako wartość `-p`, więc `agy -p --mode auto …` potraktowałoby
  `--mode` jako treść polecenia.

---

## E4. Produktywność i narzędzia

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-UTIL-01 | Historia schowka z pominięciem menedżerów haseł, wyszukiwaniem, przypinaniem i limitem czasu oraz lokalnym OCR obrazów (Vision) (`PluginClipboardOCR`, [#21](https://github.com/p4cino/cmw-ai-apple/issues/21)). 🟡 Kod i testy gotowe; zostaje próba na Macu z prawdziwym schowkiem | P1 | zgoda na odczyt schowka |
| PLG-UTIL-02 | Szybkie notatki. ✅ Gotowe jako część `PluginTasksPlanner` ([#27](https://github.com/p4cino/cmw-ai-apple/issues/27)): notatki lokalne w SwiftData | P2 | – |
| PLG-UTIL-03 | Przypomnienia i szybkie dodawanie zadań. 🟡 Zadania lokalne, szybkie dodawanie z notcha i z palety oraz planer tygodnia obok wydarzeń z kalendarza (tylko odczyt) gotowe jako `PluginTasksPlanner` ([#27](https://github.com/p4cino/cmw-ai-apple/issues/27)), wraz z integracją z Przypomnieniami Apple przez EventKit (PR [#106](https://github.com/p4cino/cmw-ai-apple/pull/106): odczyt, tworzenie, oznaczanie jako ukończone i nasłuch zmian po *Connect Reminders*). Zostaje interaktywna weryfikacja zgód TCC oraz prawdziwego kalendarza i list przypomnień | P1 | Calendars, Reminders |
| PLG-UTIL-10 | Zakładki z przeglądarki. ✅ Kod i testy gotowe jako `PluginBookmarks` ([#26](https://github.com/p4cino/cmw-ai-apple/issues/26)): zapis aktywnej karty Safari, Chrome, Arc i Brave statycznym AppleScriptem, foldery, tagi, notatki i szybkie wyszukiwanie. 🟡 Nie sprawdzono z prawdziwymi przeglądarkami | P2 | Automation |
| PLG-UTIL-11 | Konwerter plików offline. ✅ Kod i testy gotowe jako `PluginFileConverter` ([#28](https://github.com/p4cino/cmw-ai-apple/issues/28)): obrazy (PNG, JPG, HEIC, WebP), wideo i audio (MP4, M4A, GIF, MP3 przez `ffmpeg` wskazany przez użytkownika) i dokumenty (PDF → TXT; TXT, Markdown i RTF → PDF; RTF → TXT); wąska oferta przeciągania (19 rozszerzeń, do 10 plików), wyniki w prywatnym katalogu tymczasowym. 🟡 Nie sprawdzono z prawdziwym przeciąganiem z Findera, `ffmpeg` ani kodekami HEIC i WebP | P2 | – |
| PLG-UTIL-12 | Tłumaczenie i słownik offline. ✅ Kod i testy gotowe jako `PluginTranslate` ([#35](https://github.com/p4cino/cmw-ai-apple/issues/35)): framework Translation z zainstalowanymi pakietami językowymi (nigdy nie pobiera), Dictionary Services, historia tylko w pamięci. 🟡 Nie sprawdzono z prawdziwymi pakietami językowymi | P2 | – |
| PLG-UTIL-13 | Wysyłanie pliku do Google Drive lub Dropbox z linkiem do udostępnienia. ✅ Kod i testy gotowe jako `PluginCloudUpload` ([#45](https://github.com/p4cino/cmw-ai-apple/issues/45)): jeden plik do 100 MiB upuszczony na notch, token OAuth wklejony przez użytkownika i trzymany w Keychain, przypięte hosty HTTPS. 🟡 Przepływ OAuth PKCE z odświeżaniem tokenu (PR [#119](https://github.com/p4cino/cmw-ai-apple/pull/119)): *Connect Google Drive* i *Connect Dropbox* z własnym client ID użytkownika, tokeny w Keychain, ręcznie wklejony token nadal działa. 🟡 Nie sprawdzono z prawdziwym kontem Google ani Dropbox (klient „Desktop app” Google może wymagać sekretu, Dropbox: zakres `sharing.read`) | P2 | Keychain |
| PLG-UTIL-14 | Udostępnianie pliku w sieci lokalnej przez QR. ✅ Kod i testy gotowe jako `PluginLANShare` ([#40](https://github.com/p4cino/cmw-ai-apple/issues/40)): tymczasowy serwer HTTP wyłącznie na prywatnym adresie IPv4 RFC 1918 (bez przełączania na adresy nieprywatne), losowy token 256 bitów, koniec po pierwszym pobraniu (ustawienie, domyślnie włączone) lub po czasie 1 do 60 minut. **Domyślnie wyłączona**, bo wysyła plik poza Maca. 🟡 Nie sprawdzono w prawdziwej sieci ani z telefonem | P2 | Local Network |
| PLG-UTIL-04 | Uruchamianie Skrótów Apple z palety. ✅ Kod i testy gotowe jako `PluginShortcuts` ([#35](https://github.com/p4cino/cmw-ai-apple/issues/35)): lista skrótów, przypięte jako przyciski i komendy palety, uruchomienie przez `/usr/bin/shortcuts` bez powłoki. 🟡 Nie sprawdzono z prawdziwymi skrótami | P2 | – |
| PLG-UTIL-05 | Próbnik koloru (`NSColorSampler`). ✅ Kod i testy gotowe jako `PluginColorPickerQR` ([#35](https://github.com/p4cino/cmw-ai-apple/issues/35)): HEX, HEX8, RGB i HSL (OKLCH nie powstał), kontrast WCAG i historia próbek, a do tego skaner kodów QR z ekranu (ScreenCaptureKit + Vision, offline, link nigdy nie otwiera się sam). 🟡 Nie sprawdzono z prawdziwym próbnikiem ani zgodą na nagrywanie ekranu | P2 | Screen Recording (tylko skan QR) |
| PLG-UTIL-06 | Kalkulator i przeliczanie jednostek, bez sieci. ✅ Kod i testy gotowe jako `PluginQuickCalc` ([#38](https://github.com/p4cino/cmw-ai-apple/issues/38)): własny parser wyrażeń, osiem rodzin jednostek, waluty ze stałych kursów w pakiecie; opcjonalne ręczne odświeżenie z `api.frankfurter.dev` (`/v2/rates`, domyślnie wyłączone). 🟡 Nie wykonano prawdziwego zapytania | P2 | – |
| PLG-UTIL-07 | OCR zaznaczonego obszaru (Vision, lokalnie), jako *Recognize Text from Screen* w `PluginClipboardOCR` (PR [#114](https://github.com/p4cino/cmw-ai-apple/pull/114)). 🟡 Kod i testy gotowe: nakładka, jednorazowe przechwycenie ScreenCaptureKit, Vision z pamięci, kopiowanie tylko po *Copy*, obraz nigdy na dysk. Nie sprawdzono prawdziwego przechwytywania, nakładki, wielu ekranów ani monitu Screen Recording | P2 | Screen Recording |
| PLG-UTIL-08 | Snippety tekstowe wstawiane przez schowek. ✅ Kod i testy gotowe w `PluginLauncher` (`#68`): CRUD z walidacją, usuwaniem znaków kontrolnych/bidi, limitami długości i atomicznym zapisem JSON (`0700`/`0600`, odmowa symlinków). Wstawianie przez `NSPasteboard.general` bez uprawnienia Accessibility. 🟡 Nie sprawdzono interaktywnie na prawdziwym Macu | P3 | – |
| PLG-UTIL-09 | [#68](https://github.com/p4cino/cmw-ai-apple/issues/68). Launcher: wyszukiwanie aplikacji, plików i ustawień z jednego skrótu, razem ze snippetami (PLG-UTIL-08), jak „Thunderstorm” w Droppy. ✅ Kod i testy gotowe jako `PluginLauncher` (od PR [#126](https://github.com/p4cino/cmw-ai-apple/pull/126) pokazuje też aplikacje za dowiązaniami symbolicznymi do systemowych katalogów aplikacji, np. Safari): leniwy indeks aplikacji (po pierwszym wyszukiwaniu/odświeżeniu, nigdy przy `start()`), lokalne `NSMetadataQuery` bez własnego indeksowania treści (synchroniczne `stop()`), statyczny katalog `x-apple.systempreferences:`, ranking niewrażliwy na wielkość liter/diakrytyki/polskie `ł`, snippety przez schowek, paleta komend oraz opcjonalny skrót globalny Carbon (`⌥⇧L`, domyślnie OFF, sygnatura `NHLN`, zero Accessibility). 🟡 Nie sprawdzono interaktywnie na prawdziwym Macu | P2 | – |

---

## E5. Głos

Całość działa lokalnie. Nagranie jest usuwane po transkrypcji, chyba że użytkownik zdecyduje inaczej.
Wyjątek wybrany przez użytkownika: notatka wysłana przyciskiem *Send to Agent…* trafia jako polecenie do CLI agenta, który może rozmawiać ze swoim dostawcą w chmurze.

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-VOICE-01 | ⚠️ Spike: `whisper.cpp` czy WhisperKit. ✅ Rozstrzygnięty w [#33](https://github.com/p4cino/cmw-ai-apple/issues/33): domyślnie rozpoznawanie Apple wyłącznie na urządzeniu, opcjonalnie `whisper.cpp` zainstalowany i wskazany przez użytkownika. WhisperKit nie był sprawdzany, jakości PL i EN nie porównano | P1 | Microphone |
| PLG-VOICE-02 | Nagrywanie z notcha z poziomem sygnału i Live Activity. 🟡 Kod i testy gotowe jako `PluginVoiceCapture` ([#33](https://github.com/p4cino/cmw-ai-apple/issues/33)); nagranie trwa do 30 s, a wskaźnika poziomu sygnału nie ma. Nie sprawdzono z prawdziwym mikrofonem | P1 | Microphone |
| PLG-VOICE-03 | Transkrypcja PL i EN. 🟡 Kod i testy gotowe (`PluginVoiceCapture`); język auto, PL lub EN. Nie sprawdzono z prawdziwymi modelami | P1 | – |
| PLG-VOICE-04 | Pobieranie modeli na żądanie, z sumą kontrolną i usuwaniem. 🟡 Kod i testy gotowe w `PluginVoiceCapture` (PR [#108](https://github.com/p4cino/cmw-ai-apple/pull/108)): opcjonalny menedżer modeli GGML `whisper.cpp` (`tiny` ~78 MB, `base` ~148 MB, `small` ~488 MB) z przypiętymi sumami SHA-256 i dokładnym rozmiarem bajtów z Hugging Face, listą dozwolonych hostów HTTPS/CDN, katalogiem `0700` / plikami `0600`, zapisem `.part` i usuwaniem; zostaje próba prawdziwego pobrania z Hugging Face i dyktowania | P1 | – |
| PLG-VOICE-05 | Podsumowanie i lista zadań przez Foundation Models. 🟡 Kod i testy gotowe: Foundation Models rozpoznaje intencję polecenia (siedem rodzajów), z regułowym parserem, gdy modelu brak; *Record Note* + *Summarize* (PR [#122](https://github.com/p4cino/cmw-ai-apple/pull/122)): podsumowanie i punkty do wykonania na urządzeniu (`@Generable`) lub regułowe na życzenie, zadania do Tasks & Planner tylko po naciśnięciu. Nie uruchomiono prawdziwej sesji Foundation Models | P2 | – |
| PLG-VOICE-06 | Wstawianie tekstu w aktywnej aplikacji (PR [#121](https://github.com/p4cino/cmw-ai-apple/pull/121)). 🟡 Kod i testy gotowe: tryb *Dictate*, *Insert into Active App* przez Accessibility, opcjonalny schowek (domyślnie wyłączony), odmowa dla pól haseł i Secure Event Input, wtyczka deklaruje teraz `.accessibility`. Nie sprawdzono w Notatkach, przeglądarce, aplikacji Electron ani w Terminalu | P2 | Accessibility |
| PLG-VOICE-07 | Transkrypcja jako opis zadania dla `AgentRunner` (PR [#122](https://github.com/p4cino/cmw-ai-apple/pull/122)). 🟡 Kod i testy gotowe: *Send to Agent…* przez `VoiceAgentHandoff` / `DevHubVoiceAgentHandoff` (moduł `VoiceCaptureWiring`), notatka tylko jako `AgentTask.prompt`, stały tytuł „Voice note”, zatwierdzenia agentów bez zmian. Nie uruchomiono prawdziwego agenta | P2 | – |
| PLG-VOICE-08 | Globalny skrót ⌥ Space do nagrywania. 🟡 Kod gotowy (Carbon, domyślnie wyłączony); nie sprawdzono konfliktu ze Spotlightem i przełączaniem źródeł wprowadzania | P3 | – |

---

## E6. Live Activities i komunikacja

macOS nie daje publicznego API do cudzych powiadomień ani rozmów, więc większość epiku to spike'i.

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-COM-01 | Lokalne API (Unix socket i CLI) do publikowania aktywności ze skryptów. 🟡 Kod i testy gotowe jako `PluginLocalAPI` (`dev.notchhub.local-api`) i kompilowane również na Linuksie CLI `notchctl` (`Sources/NotchCTL/`, PR [#109](https://github.com/p4cino/cmw-ai-apple/pull/109)): gniazdo `AF_UNIX` NDJSON dla tego samego UID (`0700`/`0600`, `getpeereid`/`SO_PEERCRED`), zero sieci; zostaje interaktywna weryfikacja w spakowanym `.app` | P1 | – |
| PLG-COM-02 | Status spotkania na podstawie użycia kamery i mikrofonu, bez podsłuchu treści (PR [#120](https://github.com/p4cino/cmw-ai-apple/pull/120)). 🟡 Kod i testy gotowe jako `PluginMeetingStatus`: tylko zdarzenia (flagi CoreAudio, KVO kamery, sen i wybudzenie), debounce 3 s / luka 8 s, minuty z 7 dni w pamięci, bez uprawnień. Nie sprawdzono z prawdziwą rozmową, kamerą ani AirPods | P2 | – |
| PLG-COM-03 | Slack: wzmianki i status, token użytkownika (PR [#123](https://github.com/p4cino/cmw-ai-apple/pull/123)). 🟡 Kod i testy gotowe jako `PluginSlack`: wzmianki i DM przez `search.messages`, status i obecność z presetami, opcjonalnie status podczas rozmowy (z Meeting Status). Nie użyto prawdziwego workspace'u ani tokenu. Poza zakresem z założenia: status sterowany Focusem, wysyłanie wiadomości, przywracanie poprzedniego statusu | P2 | Keychain |
| PLG-COM-04 | Powiadomienia i spike inline reply. ✅ Kolejka `PluginNotifications` ([#39](https://github.com/p4cino/cmw-ai-apple/issues/39), PR [#93](https://github.com/p4cino/cmw-ai-apple/pull/93)): filtry per aplikacja, Focus Filters, opcjonalna Live Activity, sanityzacja Unicode `Cc`/`Cf`/bidi i `NoOpNotificationIngestor` bez prywatnych API i bez Accessibility. Spike [`docs/spikes/notifications-inline-reply.md`](docs/spikes/notifications-inline-reply.md): **NO-GO** dla bazy NC / FDA / domyślnego scrapingu Accessibility i inline reply (iMessage/WhatsApp/Slack); **GO** dla kolejki i osobnego `PLG-COM-03` | P2 | – |
| PLG-COM-05 | ⚠️ Spike, wysokie ryzyko: połączenia z iPhone'a. Brak publicznego API do odbierania (Uwaga: issue `#42` o tym samym legacy ID dotyczyło Lock Screen — patrz niżej) | P3 | Accessibility |
| PLG-COM-05b | Widgety na ekranie blokady ([#42](https://github.com/p4cino/cmw-ai-apple/issues/42), PR [#91](https://github.com/p4cino/cmw-ai-apple/pull/91)). ❌ **NO-GO** po spike'u [`docs/spikes/lock-screen-widgets.md`](docs/spikes/lock-screen-widgets.md): brak publicznego API na macOS 26/27 do rysowania nad `loginwindow` bez prywatnych API / osłabiania SIP; `WidgetKit` `accessory*` i `WidgetLocation` są niedostępne na macOS (nowe `@available(macOS 27.3)` dla `ActivityKit` do osobnej oceny w przyszłości) | P3 | – |
| PLG-COM-06 | ⚠️ Spike, wysokie ryzyko: podgląd iMessage. Wymaga czytania prywatnej bazy | P3 | Full Disk Access |
| PLG-COM-07 | ⚠️ Spike, wysokie ryzyko: Live Activities z iPhone'a. Mirroring jest zamknięty dla aplikacji | P3 | – |
| PLG-COM-08 | [#71](https://github.com/p4cino/cmw-ai-apple/issues/71). ⚠️ Spike: aplikacje towarzyszące na iPhone'a i Androida (synchronizacja schowka, plików i aktywności z Maciem), jak „Beam” w Droppy. Najpierw ustalić, ile da się zrobić bez własnego serwera, na bazie LAN Share (#40). Z przeglądu konkurencji | P3 | Local Network |
| PLG-COM-09 | Teleprompter pod kamerą. ✅ Kod i testy gotowe jako `PluginTeleprompter` ([#36](https://github.com/p4cino/cmw-ai-apple/issues/36), w issue „PLG-COMM-03”): przewijany skrypt w notchu, opcjonalne okno pod kamerą zawsze z `sharingType = .none`, skrypt lokalnie. Skrypt w notchu podlega ustawieniu „Hide from screen capture” (domyślnie wyłączone). 🟡 Nie sprawdzono na Macu z notchem ani przy udostępnianiu ekranu | P2 | – |

**Reguła decyzji:** funkcja wymagająca prywatnego API lub Full Disk Access nie wchodzi do zestawu
domyślnego. Może powstać najwyżej jako osobna, wyraźnie oznaczona wtyczka.

---

## E7. System, sprzęt, audio i wellbeing

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-SYS-01 | Monitor CPU, GPU, RAM, sieci i dysku. ✅ Kod i testy gotowe jako `PluginSystemMonitor` ([#44](https://github.com/p4cino/cmw-ai-apple/issues/44)): próbkowanie co 1 s tylko przy widocznym widoku, w tle co 5 s i tylko gdy włączona jest reguła alertu (domyślnie CPU 90% przez 60 s) | P2 | – |
| PLG-SYS-02 | ⚠️ Spike: temperatury i wentylatory. ✅ Zakończony (PR [#134](https://github.com/p4cino/cmw-ai-apple/pull/134), [`docs/spikes/apple-silicon-thermals-fans.md`](docs/spikes/apple-silicon-thermals-fans.md)): **NO-GO** dla nieudokumentowanych temperatur rdzenia i RPM wentylatorów (`AppleSMC`, `IOHIDEventSystemClient`, `sudo powermetrics`) w domyślnych wbudowanych wtyczkach; **Scoped GO** zaimplementowany w PR [#138](https://github.com/p4cino/cmw-ai-apple/pull/138) (`b5c70c8`): sterowany zdarzeniami `ProcessInfo.processInfo.thermalState` w `PluginSystemMonitor` (`0%` odpytywania w spoczynku, `thermalAlertEnabled` domyślnie `false`, `SamplingPolicy` bez zmian, `syncCommands()`, kompaktowa stopka termiczna z jawną informacją `"no °C or fan RPM"`). Sonda na `Mac17,8` (`Apple M5 Pro`, `macOS 27.3.1` / `26C91`): `AppleSmartBattery` nie udostępnia `Temperature`, `VirtualTemperature` ani `kIOPSTemperatureKey`, a `IOPMCopyCPUPowerStatus` i `IOPMGetThermalWarningLevel` zwróciły `-536870160` (`kIOReturnNotFound`) | P3 | – |
| PLG-SYS-03 | Bateria i połączenie urządzeń Bluetooth. ✅ Kod i testy gotowe jako `PluginBluetoothBattery` ([#37](https://github.com/p4cino/cmw-ai-apple/issues/37)): powiadomienie o połączeniu, poziomy baterii i jednorazowy alert niskiego poziomu. Poziom baterii tylko dla akcesoriów z publicznym wpisem HID, AirPods pokazują „Battery unavailable”. 🟡 Nie sprawdzono z prawdziwymi akcesoriami | P2 | Bluetooth |
| PLG-SYS-04 | Podłączenie dysków i bezpieczne wysuwanie (PR [#115](https://github.com/p4cino/cmw-ai-apple/pull/115)). 🟡 Kod i testy gotowe jako `PluginDisks`: powiadomienie o podłączeniu, lista wolumenów, *Eject* bez wymuszania, bez uprawnień i bez odpytywania. Nie zamontowano ani nie wysunięto żadnego prawdziwego dysku, karty, obrazu ani udziału sieciowego | P2 | – |
| PLG-SYS-05 | Ostrzeżenia sprzętowe. ✅ Kod i testy gotowe jako `PluginHardwareAlerts` ([#44](https://github.com/p4cino/cmw-ai-apple/issues/44)): ładowarka za słaba na obciążenie oraz łącze USB wolniejsze niż dotychczas najlepsze dla tego samego modelu. Nie wykrywa pierwszego wolnego połączenia ani degradacji Thunderbolt (brak wiarygodnego źródła w publicznym API). 🟡 Nie sprawdzono z prawdziwą ładowarką i USB | P2 | – |
| PLG-AUD-01 | ⚠️ Spike: głośność osobno dla aplikacji (Core Audio process taps). ✅ Zamknięty jako `PluginPerAppAudio` ([#46](https://github.com/p4cino/cmw-ai-apple/issues/46)): suwak i wyciszenie dla każdej aplikacji, tap tylko dla aplikacji, której głośność jest poniżej 100% lub jest wyciszona; odmawia pracy, gdy wyjście ma też wejście mikrofonowe. 🟡 Żaden prawdziwy tap nie został uruchomiony | P2 | System Audio Recording |
| PLG-AUD-02 | Korektor dźwięku. 🟡 Kod i testy gotowe jako `PluginEqualizer` ([#46](https://github.com/p4cino/cmw-ai-apple/issues/46)): pięć pasm, siedem presetów, preset zależny od odtwarzacza, obejście podczas rozmowy. Nie sprawdzono na prawdziwym głośniku, słuchawkach ani w rozmowie | P2 | System Audio Recording |
| PLG-WELL-01 | Przerwy dla oczu i przypomnienia o ruchu, wstrzymywane na spotkaniach. 🟡 Przerwy dla oczu (20-20-20) gotowe jako `PluginEyeBreak` ([#45](https://github.com/p4cino/cmw-ai-apple/issues/45)): wstrzymanie przy blokadzie, uśpieniu i rozmowie, czas przed ekranem tylko w pamięci. 🟡 Przypomnienia o ruchu (wstań, rozciągnij się, spacer, woda) w tej samej wtyczce, od teraz nazywanej *Breaks* (PR [#117](https://github.com/p4cino/cmw-ai-apple/pull/117)): godziny pracy, drzemka 5/10 min, jedno uśpione zadanie, bez uprawnień. Poza zakresem: powiadomienie systemowe i okna nocne. Nie sprawdzono z prawdziwą blokadą, snem, rozmową ani zmianą zegara | P2 | – |
| PLG-WELL-02 | Pogoda. ✅ Kod i testy gotowe jako `PluginWeather` ([#34](https://github.com/p4cino/cmw-ai-apple/issues/34)): Open-Meteo bez klucza, miasto z wyszukiwarki lub jednorazowa lokalizacja, odświeżanie najwyżej co 30 minut i tylko przy otwartej zakładce. 🟡 Nie wykonano zapytania do prawdziwego Open-Meteo ani do CoreLocation | P3 | Location lub ręczne miasto |
| PLG-SYS-06 | Blokada klawiatury i myszy na czas czyszczenia. 🟡 Kod i testy gotowe jako `PluginCleaningLock` ([#45](https://github.com/p4cino/cmw-ai-apple/issues/45)): 5× Esc w 5 s, limit czasu 30 do 300 s (domyślnie 60), koniec przy uśpieniu, blokadzie ekranu, zmianie wyświetlaczy i Secure Event Input. Nie sprawdzono z prawdziwym event tapem | P2 | Accessibility |
| PLG-SYS-07 | Przyciąganie okien do stref ekranu. 🟡 Kod i testy gotowe jako `PluginWindowSnapping` ([#45](https://github.com/p4cino/cmw-ai-apple/issues/45)): dziesięć stref, kilka wyświetlaczy, opcjonalne przeciągnięcie do górnej krawędzi (domyślnie wyłączone). Nie sprawdzono z prawdziwymi oknami | P2 | Accessibility |

---

## Fale 4 i 5: otwarte uwagi z przeglądów

Fale 4 i 5 są zamknięte (`#28`, `#33`, `#35`, `#36`, `#38`, `#40`, `#45`, `#46`; PR-y `#80` – `#87`).
Każdy PR przeszedł niezależny przegląd z werdyktem `VERDICT: PASS`, ale zostawił uwagi, które nie
blokowały scalenia. Żadna z wtyczek nie spotkała prawdziwego sprzętu (lista prób:
[`docs/ORCHESTRATION_PLAN.md`](docs/ORCHESTRATION_PLAN.md#hardware-verification-checklist)).

| Wtyczka | Otwarta uwaga | Źródło |
| --- | --- | --- |
| File Converter | ✅ Limity wymiarów i pikseli (obrazy 16 384 px na bok i 64 MP, klatki GIF 8 192 px i 16 MP, sprawdzane z nagłówka przed dekodowaniem; PR [#125](https://github.com/p4cino/cmw-ai-apple/pull/125)). Nadal otwarte: ImageIO i AVFoundation otwierają URL bez `O_NOFOLLOW` i `O_EXCL` (łagodzi to katalog 0700) | [#80](https://github.com/p4cino/cmw-ai-apple/pull/80) |
| File Converter | ✅ `-format_whitelist` obok `-protocol_whitelist file` (PR #125). Nie sprawdzono z prawdziwym `ffmpeg` | #80 |
| File Converter | ✅ RTF poza głównym aktorem, limit 500 stron TXT/MD/RTF → PDF i zapamiętane `capabilities` (PR #125). Nadal otwarte: pętla `Task.yield()` w GIF → MP4 (świadomie zostawiona: `requestMediaDataWhenReady` wymagałoby `nonisolated(unsafe)`); TXT → PDF buduje framesetter dla całego tekstu przed sprawdzeniem limitu | #80 |
| File Converter | ✅ `cancel()` ma `guard !isStopped`, wejścia z wynikiem są usuwane ze staging od razu, `FileDragSource` daje tylko `.copy` (PR #125) | #80 |
| File Converter | ✅ Test zabicia grupy procesów sprawdza czas i wnuka (PR #125). Nadal otwarte: gałęzie Glibc (`FFmpegRunner`, `LocalOutputWorkspace`) nie były kompilowane na Linuksie | #80 |
| Color Picker, Translate, Shortcuts | ✅ Pętla `waitid` ponawia tylko `EINTR` (własny runner ma tylko Shortcuts; Color Picker i Translate go nie mają; PR #125). Nadal otwarte: `pipe()` + `FD_CLOEXEC` nie jest atomowe (Darwin nie ma `pipe2`; łagodzi to `POSIX_SPAWN_CLOEXEC_DEFAULT`, z testem w każdym runnerze); ostrzeżenie o hostach IDN jest tylko informacją | [#81](https://github.com/p4cino/cmw-ai-apple/pull/81) |
| Per-App Audio, Equalizer | ✅ Zmiana wyjścia zatrzymuje tapy bez publikowania pustej listy i publikuje ostateczny zbiór raz, a nazwy powiadomienia o wykluczeniu są w jednym `AudioTapExclusionChannel` w `PluginMediaCore` z testem łączącym prawdziwego nadawcę i odbiorcę (PR [#126](https://github.com/p4cino/cmw-ai-apple/pull/126)). Nadal otwarte: nie uruchomiono prawdziwego Core Audio | [#82](https://github.com/p4cino/cmw-ai-apple/pull/82) |
| Per-App Audio, Equalizer | ✅ `NSAudioCaptureUsageDescription` w `Packaging/Info.plist.template` wymienia już Audio Waveform, Per-App Audio i Equalizer (nagrywanie dopiero po *Connect*, nic nie jest zapisywane ani wysyłane) | #82 |
| Notch Terminal | ✅ `drainAvailable` ma limit 256 KiB na cykl, `waitpid` ponawia `EINTR`, a nieudany `waitpid` daje kod -1 zamiast cichego 0 (PR #125). ✅ Gdy `outputText` jest puste i polecenie trwa, widok wyświetla `statusMessage`. Nadal otwarte: ocalały osierocony proces zalewający wyjście nie pozwala `poll` czytnika wygasnąć po śmierci lidera | [#83](https://github.com/p4cino/cmw-ai-apple/pull/83) |
| Voice Capture | ✅ Neutralizacja znaczników `<transcript>` nie rozróżnia wielkości liter. Nadal otwarte: timer startuje skonfigurowany czas skupienia, nie czas wypowiedziany; hardened runtime może wymagać uprawnień kalendarza i przypomnień (`DIST-02`) | [#84](https://github.com/p4cino/cmw-ai-apple/pull/84) |
| Voice Capture | ✅ Klucze komend należą do wtyczek docelowych (`TimersPlugin.CommandKey`, `KeepAwakePlugin.CommandKey`, `BookmarksPlugin.CommandKey`), a dispatcher mieszka w module `VoiceCaptureWiring` z wyczerpującą tabelą tras i testem każdego klucza na prawdziwej wtyczce (PR [#124](https://github.com/p4cino/cmw-ai-apple/pull/124)). Nadal otwarte: timer startuje skonfigurowany czas skupienia, nie wypowiedziany (wymaga komendy z parametrem) | #84 |
| Cloud Upload | ✅ Jest przepływ OAuth PKCE i odświeżanie (PR [#119](https://github.com/p4cino/cmw-ai-apple/pull/119)); ręczny token nadal działa i nie jest odświeżany. Nowe uwagi: patrz tabela P2 niżej | #85 |
| Cloud Upload, LAN Share | ✅ Dodano `FileDropOffer.requiresChooser` — upuszczenie na otwartej zakładce Cloud Upload lub LAN Share (oraz jako jedynego pasującego odbiorcy) nadal wymaga jawnego potwierdzenia na kafelku wyboru | [#86](https://github.com/p4cino/cmw-ai-apple/pull/86) |
| LAN Share | Klient w sieci może zająć cztery sloty połączeń na kilka sekund; wolny czytelnik z tokenem trzyma jeden slot do wygaśnięcia. ✅ Poprawiono zamykanie wysyłki `isComplete: true` w `Network.framework` dla pobrań na macOS 27.3.1 i dodano testy pętli zwrotnej `LANShareLoopbackTests` (`127.0.0.1`) | #86 |
| LAN Share | Link to zwykły HTTP: ktoś, kto podsłuchuje Wi-Fi, odczyta token i plik, a podgląd linku (GET) może zużyć jedyne pobranie; plik zmieniony po upuszczeniu jest serwowany w nowej wersji, a usunięty pozostaje do pobrania do wygaśnięcia; interfejs jest wybierany automatycznie (adres RFC 1918 na `en0`, potem inne prywatne), bez wyboru. ✅ Zablokowano fallback do adresów nieprywatnych — serwer przyjmuje wyłącznie prywatne adresy IPv4 (RFC 1918) | #86 |
| Teleprompter | Panel przewija się także po zwinięciu notcha (taki jest jego cel), a widok w notchu zatrzymuje się chwilę po starcie animacji zwijania; pauza przy najechaniu wstrzymuje też skrypt, gdy wskaźnik jest nad przyciskiem Play; ostatni commit poprawek nie przeszedł ponownego przeglądu | [#87](https://github.com/p4cino/cmw-ai-apple/pull/87) |
| Zrzuty ekranu | ✅ Widoki Notch Terminal, Quick Calc, File Converter i Color Picker & QR mają teraz `ScrollView(.vertical)` z przypiętym nagłówkiem/stopką i mieszczą się w `608 × 192 pt` (dodano testy `NotchLayoutBoundsTests`) | ten PR |
| Kod | Trzy wtyczki mają własny backend Process Tap (Waveform, Per-App Audio, Equalizer), a pięć własny `posix_spawn` z grupą procesów (konwerter, Skróty, Terminal, whisper, `ExternalPluginProcessRunner`). Wspólny moduł to otwarta decyzja (PR #125 poprawił wady w każdej kopii, nie tworzył modułu) | ten PR |

---

## P2: otwarte uwagi z przeglądów

Partia P2 jest zamknięta w kodzie (PR-y [#112](https://github.com/p4cino/cmw-ai-apple/pull/112) – [#126](https://github.com/p4cino/cmw-ai-apple/pull/126)). Każdy PR przeszedł niezależny
przegląd z werdyktem `VERDICT: PASS` (przeglądy OAuth i wstrzykiwania argumentów potrzebowały od trzech
do siedmiu rund), ale zostawił uwagi, które nie blokowały scalenia. Nic z tego nie spotkało prawdziwego
konta, urządzenia ani ekranu (lista prób:
[`docs/ORCHESTRATION_PLAN.md`](docs/ORCHESTRATION_PLAN.md#hardware-verification-checklist)).

| Wtyczka | Otwarta uwaga | Źródło |
| --- | --- | --- |
| Focus filter | Wybór wtyczek nie był próbowany w *System Settings › Focus*; kod intencji tylko skompilowano, a metadane wyodrębniono | [#112](https://github.com/p4cino/cmw-ai-apple/pull/112) |
| Onboarding | Okno wyrenderowano tylko w narzędziu do zrzutów na wtyczkach demo, nie przy prawdziwym pierwszym uruchomieniu (fokus okna, dłuższe wiersze); `BuiltInPlugins` (rejestracja grup) i `AppDelegate` nie mają testów; przy pierwszym uruchomieniu notch jest pusty do *Done*/*Skip*; użytkownik po aktualizacji bez żadnych zapisanych ustawień zobaczy okno raz, a nowy użytkownik, który zmieni ustawienie przed zakończeniem i wyjdzie, już go nie zobaczy | [#113](https://github.com/p4cino/cmw-ai-apple/pull/113) |
| Clipboard & OCR (ekran) | Nakładka jest budowana raz na przebieg (bez obsługi podłączenia ekranu w trakcie); anulowanie w trakcie długiego żądania Vision zwalnia piksele dopiero po jego zakończeniu; nie sprawdzono, że `sourceRect` ma początek w lewym górnym rogu w punktach ekranu, ani poziomu okna nakładki nad notchem | [#114](https://github.com/p4cino/cmw-ai-apple/pull/114) |
| Disks | Udział sieciowy zamontowany przy wyłączonym ustawieniu ma raz odczytaną pojemność; wykrywanie obrazów dysków uruchamia DiskArbitration dla każdego lokalnego wolumenu przy każdej migawce; trzecie jednoczesne powiadomienie jest pomijane; wysuwanie w toku przy `stop()` kończy się bez pokazania wyniku; komunikat o błędzie nie ma timera; zakładka nie odświeża wolnego miejsca, gdy jest otwarta | [#115](https://github.com/p4cino/cmw-ai-apple/pull/115) |
| Custom Agents | Nie uruchomiono prawdziwego CLI; zmienne środowiska można kopiować tylko z procesu Notch Hub (aplikacja uruchomiona z Findera ma środowisko launchd); `/bin/sh` jako program jest dozwolone z założenia | [#116](https://github.com/p4cino/cmw-ai-apple/pull/116) |
| Breaks | Brak powiadomień systemowych (wtyczka nie deklaruje `.notifications`) i godzin pracy przez północ; blokada rozpoczęta w trakcie długiej rozmowy liczy cały epizod pauzy jako nieobecność | [#117](https://github.com/p4cino/cmw-ai-apple/pull/117) |
| Spotify | Dokumentacja Spotify jest niespójna co do przekierowania `http://127.0.0.1/callback` bez portu (osobiste konto może wymagać portu; wtedy logowanie się nie powiedzie, dopóki nie dodamy ustawienia stałego portu); Disconnect przerwany wyłączeniem wtyczki lub błędem Keychain zostawia element Keychain do następnego Disconnect lub logowania; dwa widoki tego samego źródła współdzielą jedną flagę widoczności | [#118](https://github.com/p4cino/cmw-ai-apple/pull/118) |
| Cloud Upload | Odświeżenie zakończone w tej samej chwili co Disconnect może nadpisać element tokenu; upload zaczęty w trakcie Disconnect (czekającego na Keychain) pomija unieważnienie; unieważnienie Dropbox używa zwykle wygasłego tokenu dostępu, więc zgoda może zostać po stronie Dropbox (lokalne tokeny są zawsze usuwane); `stop()` w trakcie wiązania nasłuchu zamyka gniazdo o jeden skok aktora później; fallback `list_shared_links` wymaga zakresu `sharing.read`, którego nie żądamy; klient „Desktop app” Google może wymagać sekretu | [#119](https://github.com/p4cino/cmw-ai-apple/pull/119) |
| Meeting Status | Nie sprawdzono KVO kamery (pominięte „kamera wyłączona” zostawi *In a call* do następnego zdarzenia), prawdziwej rozmowy przez AirPods ani ignorowania własnych urządzeń agregujących Notch Hub (waveform, equalizer); każda aplikacja używająca mikrofonu się liczy (dyktowanie, Notatki głosowe). Drobne: nieaktualna nazwa aplikacji, gdy uśpienie przychodzi w trakcie 3 s debounce; wybór alfabetyczny zamiast pierwszoplanowej aplikacji; nowa `DiscoverySession` na każdy odczyt kamery; opcja wyłączenia zapisuje JSON `null`; zakładka nie była oglądana (szacunek 150 z 192 pt) | [#120](https://github.com/p4cino/cmw-ai-apple/pull/120) |
| Voice Capture (wstawianie) | Aplikacje, które zgłaszają sukces AX bez zastosowania tekstu; pierwsze naciśnięcie z palety komend może zakończyć się „target no longer available”; Cmd+V na Dvorak, Colemak i AZERTY; Universal Clipboard i znaczniki przejściowe; wolny cel czytający schowek po 1 s; AX z przekroczeniem czasu może zastosować tekst później i dublować wstawienie; `stop()` w oknie 1 s przywraca schowek zanim cel mógł go odczytać; bez inspekcji pola w aplikacjach bez AX schowek polega na Secure Event Input | [#121](https://github.com/p4cino/cmw-ai-apple/pull/121) |
| Voice Capture (podsumowanie, agent) | Jakość i język polski Foundation Models nie sprawdzone; `DevHubVoiceAgentHandoff` jest w module `VoiceCaptureWiring` i ma test na prawdziwym adapterze, ale nie na prawdziwym agencie; karta *Send to Agent…* jest ciasna w `608 × 192 pt`; wywołania bez push guard (zadanie głosowe nie ma worktree): agenci z `--force`, `--mode auto` lub `exec` działają bez zatwierdzeń w notchu | [#122](https://github.com/p4cino/cmw-ai-apple/pull/122) |
| Slack | Kształt zapytań `search.messages` (`<@ID>`, `to:me`) i wynik dla DM tylko z dokumentacji; prawdziwe 429 i polityki workspace'ów zabraniające tokenów użytkownika; `URLSessionSlackHTTPClient` nieużyty; zapisanie dwa razy tego samego tokenu może zgubić roszczenie do statusu rozmowy (status zostaje do wygaśnięcia presetu); status zmieniony w aplikacji Slack w trakcie rozmowy jest czyszczony na jej końcu (brak zakresu odczytu profilu) | [#123](https://github.com/p4cino/cmw-ai-apple/pull/123) |
| Zrzuty ekranu | ✅ Dodano zrzuty Disks, Meeting Status, Slack, Breaks (ruch), Spotify z „Playing Next”, Cloud Upload (bez połączenia), Voice Capture (dyktowanie), Recognize Text, Launcher i Reminders oraz okna onboardingu; pozostałe zrzuty zrobiono od nowa, bo pasek zakładek ma cztery nowe karty. Wszystko na atrapach. Cloud Upload pokazuje stan bez połączenia z kartą; przyciski *Connect* są tylko w *Settings › Plugins* i nie mają zrzutu. Nie ma zrzutu Local API | ten PR |

### Do decyzji (P2)

- **Wspólny moduł procesów.** ✅ Rozwiązane w PR [#145](https://github.com/p4cino/cmw-ai-apple/pull/145) (`0a8660c`): wspólny moduł `Sources/ProcessSpawn/ProcessGroupSpawn.swift` zmigrowany na wszystkie 5 runnerów `posix_spawn` (`ExternalPluginProcessRunner`, `FFmpegRunner`, `MacTerminalProcessRunner`, `ProcessShortcutsRunner`, `WhisperProcessRunner`).
- **Wspólny moduł Process Tap.** Trzy własne backendy (Waveform, Per-App Audio, Equalizer); żaden nie
  uruchomił prawdziwego tapu, więc **odłożone do czasu weryfikacji na prawdziwym sprzęcie**.
- **Wspólny detektor rozmowy.** `PluginEyeBreak`, `PluginEqualizer` i `PluginMeetingStatus` mają różnie
  działające detektory (flaga urządzenia na wejściu domyślnym; flaga zakresu wejścia ze strażnikiem
  duplex; flagi per proces z debounce) — **odłożone do czasu weryfikacji na prawdziwym sprzęcie**.
- **Spotify bez portu.** Czy panel Spotify przyjmie `http://127.0.0.1/callback`; jeśli nie, ustawienie
  stałego portu.
- **Sekret klienta Google „Desktop app”.** Czy PKCE kończy się bez pola sekretu.
- **Dropbox `sharing.read`.** Dodać zakres dla rzadkiego fallbacku `list_shared_links`, czy zostawić
  `forbidden`.
- **Zbieżność PKCE.** ✅ Rozwiązane w PR [#142](https://github.com/p4cino/cmw-ai-apple/pull/142) (`1ba2dae`): wspólne `OAuthPKCE`, FIPS 180-4 `OAuthSHA256` i `OAuthEncoding` w `Sources/OAuthLoopback/OAuthPKCE.swift`, używane przez `PluginCloudUpload` i `PluginSpotify`.
- **Czas trwania timera głosowego.** ✅ Rozwiązane w PR [#144](https://github.com/p4cino/cmw-ai-apple/pull/144) (`df933c8`): `PluginVoiceCapture` → `VoiceCaptureWiring` → `PluginTimers` (PL + EN, ograniczenie `1...180`, bez zmiany zapisanego `focusMinutes`).

---

## Post-P2: deterministyczne testy, UX/wyszukiwanie i Wave 1 (`#128`–`#136`)

- **PR [#128](https://github.com/p4cino/cmw-ai-apple/pull/128):** deterministyczne testy czasowe (`TestClock.wait`, `ChildProcessEvents` z `kqueue` i przemianowanym plikiem PID zamiast FIFO i odpytywania `kill(pid, 0)`).
- **PR [#129](https://github.com/p4cino/cmw-ai-apple/pull/129) i [#131](https://github.com/p4cino/cmw-ai-apple/pull/131):** zachowanie `selectedPlugin` w `collapse()` oraz ujednolicona zakładka `.music` (`PluginTabGroup` / `NotchTab`) dla Spotify, Apple Music i YouTube Music w `NotchHostView` i `PluginTabBar`.
- **PR [#130](https://github.com/p4cino/cmw-ai-apple/pull/130):** jednokonturowy `NotchShape`, asymetryczne sprężyny Dynamic Island oraz `ScrollPosition(id:anchor:)` w `PluginTabBar` eliminujący przewijanie przy otwarciu.
- **PR [#132](https://github.com/p4cino/cmw-ai-apple/pull/132) i [#133](https://github.com/p4cino/cmw-ai-apple/pull/133):** morph pigułki wyszukiwania iOS (`matchedGeometryEffect("searchPill")`, sprężyna `0.36/0.88`) z przyciętym `SpecularSheenBorder` i zawartością `CommandPaletteView` ściśle wewnątrz notcha.
- **PR [#134](https://github.com/p4cino/cmw-ai-apple/pull/134) (`PLG-SYS-02`):** spike RFC temperatur i wentylatorów Apple Silicon ([`docs/spikes/apple-silicon-thermals-fans.md`](docs/spikes/apple-silicon-thermals-fans.md)).
- **PR [#135](https://github.com/p4cino/cmw-ai-apple/pull/135) (`PLG-MEDIA-09`, `#70`):** opcjonalny kompaktowy wizualizator muzyki (`NotchPluginSDK 1.1.0`, `CALayer` `CompactVisualizerView`, `CompactVisualizerMode` domyślnie `.off`).
- **PR [#136](https://github.com/p4cino/cmw-ai-apple/pull/136) (`PLG-MEDIA-08`, `#69` — zamknięte):** kolejka „Playing Next” i kliknięcie, by przeskoczyć w Apple Music i YouTube Music (Spotify pozostaje tylko do odczytu).

---

## Wave 2 (`#138`–`#145`)

- **PR [#138](https://github.com/p4cino/cmw-ai-apple/pull/138) (`b5c70c8`, `PLG-SYS-02` Scoped GO):** sterowany zdarzeniami `ProcessInfo.processInfo.thermalState` w `PluginSystemMonitor` (`0%` odpytywania w spoczynku, `thermalAlertEnabled` domyślnie `false`, `SamplingPolicy` bez zmian, `syncCommands()`, kompaktowa stopka termiczna z jawną informacją `"no °C or fan RPM"`).
- **PR [#139](https://github.com/p4cino/cmw-ai-apple/pull/139) (`210ff6c`):** miniatury okładek utworów (`LiveActivity.thumbnailData`, `LiveActivityIcon` `16 × 16 pt` dekoder poza głównym aktorem + cache LRU, `MediaCoordinator.loadActiveArtworkIfNeeded()` bez pętli ponowień i bez monitów Automation).
- **PR [#140](https://github.com/p4cino/cmw-ai-apple/pull/140) (`2ed6aec`):** zanikanie krawędzi paska zakładek w klatce 0 (`ScrollOverflow.estimatedTabBar`, usunięto `.animation(..., value: overflow)`) oraz przeskok `ScrollViewReader` do aktywnej zakładki przy otwarciu.
- **PR [#141](https://github.com/p4cino/cmw-ai-apple/pull/141) (`7dd948f`):** zwijane *Settings › Plugins* (`PluginSettingsExpansionState`, zwijane karty `Section` dla kategorii, jednopoziomowe `DisclosureGroup` per wtyczka, *Expand All / Collapse All*, `"No matching plugins."`, ciągi EN/PL).
- **PR [#142](https://github.com/p4cino/cmw-ai-apple/pull/142) (`1ba2dae`):** wspólne `OAuthPKCE`, FIPS 180-4 `OAuthSHA256` i `OAuthEncoding` w `Sources/OAuthLoopback/OAuthPKCE.swift`, używane przez `PluginCloudUpload` i `PluginSpotify`.
- **PR [#143](https://github.com/p4cino/cmw-ai-apple/pull/143) (`45df4fa`, `SDK-03`):** bezserwerowy katalog wtyczek społeczności w Git (`Catalog/plugins.json`, [`docs/COMMUNITY_CATALOG.md`](docs/COMMUNITY_CATALOG.md), `ExternalPluginCatalogLoader`, ręczny `ExternalPluginCatalogStore` + `URLSessionExternalPluginCatalogFetcher`, domyślnie zwinięty *Community Catalog* w *Settings › Plugins › External Plugins*).
- **PR [#144](https://github.com/p4cino/cmw-ai-apple/pull/144) (`df933c8`):** wypowiadany czas trwania timera skupienia (`PluginVoiceCapture` → `VoiceCaptureWiring` → `PluginTimers`, PL + EN, ograniczenie `1...180`, nigdy nie zmienia zapisanego `focusMinutes`).
- **PR [#145](https://github.com/p4cino/cmw-ai-apple/pull/145) (`0a8660c`):** wspólny moduł `Sources/ProcessSpawn/ProcessGroupSpawn.swift` zmigrowany na wszystkie 5 runnerów `posix_spawn` (`ExternalPluginProcessRunner`, `FFmpegRunner`, `MacTerminalProcessRunner`, `ProcessShortcutsRunner`, `WhisperProcessRunner`).

---

## E8. Zewnętrzne wtyczki i dystrybucja

| ID | Zadanie | Prio |
| --- | --- | --- |
| DIST-01 | Budowa pakietu `.app` (`arm64`) z `Info.plist`, opisami uprawnień i metadanymi App Intents (`Scripts/build-app.sh`, [#47](https://github.com/p4cino/cmw-ai-apple/issues/47)). 🟡 Gotowe, zostaje próba na Macu | P0 |
| DIST-02 | **Przed pierwszym wydaniem** (przegląd konkurencji: Vorssaint i Atoll reklamują się podpisem i notaryzacją, Boring Notch jest karany za brak). Podpis Developer ID, hardened runtime i notaryzacja w CI ([#43](https://github.com/p4cino/cmw-ai-apple/issues/43), PR [#92](https://github.com/p4cino/cmw-ai-apple/pull/92)). 🟡 Warunkowy pipeline (`Scripts/check-release-signing-config.sh`, `Scripts/notarize-dmg.sh`, `release.yml`, instrukcja Gatekeeper w `README.md`) gotowy; czeka na 6 opcjonalnych sekretów i pierwszy tag | P1 |
| DIST-03 | Obraz `.dmg` publikowany w GitHub Releases (`Scripts/build-dmg.sh`, `release.yml`, [#47](https://github.com/p4cino/cmw-ai-apple/issues/47)). 🟡 Pipeline gotowy | P1 |
| DIST-04 | Homebrew Cask. 🟡 Szablon w repo i wersja generowana przez pipeline; tap trzeba założyć ręcznie (`Packaging/Homebrew/README.md`) | P1 |
| DIST-05 | Aktualizacje przez Sparkle 2 z podpisem EdDSA, kanały Stable i Beta, bez profilowania systemu. 🟡 Zakładka *Updates* w ustawieniach; przed pierwszym wydaniem potrzebny sekret `SPARKLE_EDDSA_PRIVATE_KEY` | P1 |
| SDK-01 | Stabilne, wersjonowane API `NotchPluginSDK 1.0.0` (od PR [#135](https://github.com/p4cino/cmw-ai-apple/pull/135): `1.1.0`, wstecznie zgodne z `1.0.0`) z dokumentacją DocC, `NotchPluginSDKVersion` i szablonem `Examples/SampleExternalPlugin/` ([#41](https://github.com/p4cino/cmw-ai-apple/issues/41), PR [#94](https://github.com/p4cino/cmw-ai-apple/pull/94)). ✅ Gotowe (`docs/EXTERNAL_PLUGINS.md`) | P1 |
| SDK-02 | Ładowanie zewnętrznych wtyczek `.notchplugin` w osobnym procesie ([#41](https://github.com/p4cino/cmw-ai-apple/issues/41), PR [#94](https://github.com/p4cino/cmw-ai-apple/pull/94)). 🟡 Gotowe (`ExternalPluginDiscovery`, `TrustStore` z SHA-256, `WireProtocol`, `Supervisor`, `ExternalPluginProcessRunner` i UI *Trust & Enable…* w *Settings › Plugins*); zostaje ręczna próba GUI | P2 |
| SDK-03 | Katalog wtyczek społeczności jako repozytorium Git, bez serwera (PR [#143](https://github.com/p4cino/cmw-ai-apple/pull/143), `45df4fa`). 🟡 Kod i testy gotowe (`Catalog/plugins.json`, [`docs/COMMUNITY_CATALOG.md`](docs/COMMUNITY_CATALOG.md), `ExternalPluginCatalogLoader`, ręczny `ExternalPluginCatalogStore` + `URLSessionExternalPluginCatalogFetcher`, zwinięty domyślnie *Community Catalog* w *Settings › Plugins › External Plugins*); pobieranie HTTPS z GitHuba niezweryfikowane na żywo | P3 |

Pipeline wydania (tag `v*`) jest gotowy, ale nie ma jeszcze żadnego wydania ani tagu, więc `brew
install --cask` i pobranie `.dmg` nie działają. Bez 6 sekretów Developer ID buildy są podpisane ad-hoc
i niezanotaryzowane.

**Do decyzji**

- **Licencja.** ✅ Dodano plik `LICENSE` (MIT).
- **Koszt notaryzacji.** Wymaga płatnego członkostwa w Apple Developer Program. Aplikacja pozostaje
  darmowa, ale projekt ponosi ten koszt. Bez notaryzacji Gatekeeper blokuje pierwsze uruchomienie (instrukcja obejścia dla wydań ad-hoc jest w `README.md`).
- **Izolacja.** ✅ Zewnętrzne wtyczki `.notchplugin` działają już w osobnym procesie (`posix_spawn` + NDJSON), są domyślnie niezaufane i wyłączone oraz wymagają jawnego zatwierdzenia SHA-256 w *Settings › Plugins*.

---

## Sprint 1 (historia)

Prace idą dziś falami, według [`docs/ORCHESTRATION_PLAN.md`](docs/ORCHESTRATION_PLAN.md). Poniższe
tabele zostają jako zapis pierwszego etapu i jego statusów.

Cel: działający rdzeń i pierwsze wtyczki, które dowodzą, że nową funkcję dodaje się bez zmian w Core.

| Krok | Zakres | Zależy od | Status |
| --- | --- | --- | --- |
| 1 | CORE-03: SDK i `PluginRegistry` | – | 🟡 |
| 2 | CORE-04 i CORE-05: aktywności, paleta, ustawienia, filtr skupienia | 1 | 🟡 |
| 3 | CORE-01 i CORE-02: okno i wygląd | 2 | 🟡 |
| 4 | PLG-TIME-01: timery jako wtyczka referencyjna | 1, 2 | 🟡 |
| 5 | Weryfikacja na MacBooku z notchem i audyt kodu | 3, 4 | ⬜ |
| 6 | DIST-01: pakiet `.app`. Bez niego macOS nie pokaże filtra skupienia i nie wyświetli próśb o uprawnienia z opisem | 3 | 🟡 |
| 7 | PLG-MEDIA-01, potem PLG-MEDIA-02 | 5, 6 | 🟡 |
| 8 | PLG-CAL-01 | 6 | 🟡 |
| 9 | PLG-FILE-01 | 5 | 🟡 |
| 10 | PLG-DEV-00: spike Dev Hub, wejście do Sprintu 2 | 1 | 🟡 |

**Sprint 2:** PLG-DEV-01 – PLG-DEV-06 (Dev Hub) są gotowe i czekają na próbę z prawdziwym kontem Jira.
`CORE-06` jest gotowe (✅), a `CORE-07` i `CORE-09` mają gotowy kod i czekają na weryfikację (🟡).
