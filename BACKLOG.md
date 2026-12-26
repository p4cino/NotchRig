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
| CORE-06 | Własna kolejność priorytetów ustawiana przez użytkownika | P1 | ⬜ |
| CORE-07 | Konfigurowalny globalny skrót palety, bez uprawnienia Accessibility | P1 | ⬜ |
| CORE-08 | Uruchamianie przy logowaniu (`SMAppService`, [#24](https://github.com/p4cino/cmw-ai-apple/issues/24)) | P1 | 🟡 |
| CORE-09 | Lokalizacja PL i EN (String Catalogs) | P1 | ⬜ |
| CORE-10 | Ukrywanie wybranych wtyczek w filtrze skupienia | P2 | ⬜ |
| CORE-11 | Onboarding: pierwsze uruchomienie i wybór wtyczek, bez próśb o uprawnienia | P2 | ⬜ |
| CORE-12 | ⚠️ Spike: ekran z „kamerą-wyspą” Apple (MacBook Pro z PROLED, według źródła konkurenta od listopada 2026). Sprawdzić na prawdziwym sprzęcie geometrię z `NSScreen`, obwiednię wokół kamery i skrzydła z aktywnościami; najpierw potwierdzić, że ten model i jego API istnieją ([#66](https://github.com/p4cino/cmw-ai-apple/issues/66), z przeglądu konkurencji) | P2 | ⬜ |
| CORE-13 | Ustawienia osobno dla każdego ekranu (tryb, wygląd, wtyczki), nie tylko podążanie za aktywnym ekranem ([#67](https://github.com/p4cino/cmw-ai-apple/issues/67), z przeglądu konkurencji) | P3 | ⬜ |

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
| PLG-MEDIA-03 | Kolejka Spotify przez OAuth PKCE z Client ID użytkownika. Gotowe są tylko interfejsy i pole Client ID; brakuje logowania, zapisu w Keychain i samej kolejki | P2 | Keychain |
| PLG-MEDIA-04 | `PluginYouTubeMusic` ([#32](https://github.com/p4cino/cmw-ai-apple/issues/32)): utwór z YouTube Music w Safari lub Chrome przez Automation, z miniodtwarzaczem. Opcjonalny fallback to `mediaremote-adapter`, który użytkownik instaluje sam | P2 | Automation |
| PLG-MEDIA-05 | `PluginLyrics` ([#29](https://github.com/p4cino/cmw-ai-apple/issues/29)): zsynchronizowane teksty z LRCLIB po HTTPS, z lokalnym cache; klik w linię przewija utwór. Wysyła tytuł i wykonawcę, więc wymaga jasnej informacji | P2 | – |
| PLG-MEDIA-06 | Waveform z Core Audio process tap. ✅ Kod i testy gotowe jako `PluginAudioWaveform` ([#25](https://github.com/p4cino/cmw-ai-apple/issues/25)): tap tylko gdy widok jest na ekranie i coś gra, prośba o zgodę dopiero po *Connect*, bez animacji zastępczej (bez dźwięku pokazuje podpowiedź). 🟡 Nie sprawdzono na prawdziwym tapie i prawdziwym wyjściu audio | P2 | System Audio Recording |
| PLG-MEDIA-07 | Przełączanie wyjścia audio (Core Audio). ✅ Kod i testy gotowe jako `PluginAudioOutput` ([#25](https://github.com/p4cino/cmw-ai-apple/issues/25)): lista urządzeń z rodzajem połączenia, przełączenie jednym kliknięciem lub z palety, śledzi zmiany z zewnątrz bez odpytywania. 🟡 Nie sprawdzono z prawdziwymi AirPods, USB i HDMI | P1 | – |
| PLG-MEDIA-08 | [#69](https://github.com/p4cino/cmw-ai-apple/issues/69). Kolejka „Playing Next” w odtwarzaczu, dla każdego źródła, które ją udostępnia (rozszerza PLG-MEDIA-03). Z przeglądu konkurencji | P3 | zależnie od źródła |
| PLG-MEDIA-09 | [#70](https://github.com/p4cino/cmw-ai-apple/issues/70). ⚠️ Spike: wizualizacja muzyki w kompaktowym notchu (Boring Notch). SDK nie rysuje słupków w Live Activity, więc wymaga decyzji o rozszerzeniu SDK i budżetu CPU. Z przeglądu konkurencji | P3 | – |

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
| PLG-TIME-02 | Powiadomienie systemowe i dźwięk po zakończeniu timera, zachowanie timera po restarcie | P1 | Notifications |
| PLG-FILE-01 | File Shelf: drag & drop, AirDrop, przypięte foldery, Zip/Unzip, czyszczenie ([#4](https://github.com/p4cino/cmw-ai-apple/issues/4)). 🟡 Logika, UI, komendy i aktywność gotowe | P1 | – |
| PLG-FILE-02 | Postęp pobierania plików w Downloads. ✅ Kod i testy gotowe jako `PluginDownloadsActivity` ([#31](https://github.com/p4cino/cmw-ai-apple/issues/31)): obserwacja folderu przez `DispatchSource`, prawdziwy pasek postępu dla Safari, sam rozmiar dla Chrome, Brave, Arc, Edge i Firefoksa, przeciąganie gotowego pliku z notcha. Folder jest dotykany dopiero po *Connect*. 🟡 Nie sprawdzono z prawdziwymi przeglądarkami | P2 | dostęp do folderu Downloads |
| PLG-CAM-01 | Lustro z kamery (`PluginCameraMirror`, [#22](https://github.com/p4cino/cmw-ai-apple/issues/22)). Kamera działa tylko, gdy podgląd jest widoczny. 🟡 Kod i testy gotowe, zostaje test z prawdziwą kamerą | P1 | Camera |
| PLG-CAM-02 | Globalne wyciszanie mikrofonu ze stanem w notchu (`PluginMicMute`, [#22](https://github.com/p4cino/cmw-ai-apple/issues/22), Core Audio). 🟡 Kod i testy gotowe, zostaje test na prawdziwych mikrofonach i skrót globalny (CORE-07) | P1 | – |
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
| PLG-DEV-05 | `AgentRunner` i wspólny model zdarzeń, adaptery Claude Code, Cursor, Antigravity i Codex | P1 | – |
| PLG-DEV-06 | Zatwierdzanie akcji agenta w notchu (**Approve / Deny**), priorytet krytyczny | P1 | – |
| PLG-DEV-07 | Edytowalne szablony poleceń, by dodać agenta bez zmian w kodzie | P2 | – |
| PLG-DEV-08 | Monitor PR i CI: status checków, review, konflikty. 🟡 Kod i testy gotowe jako `PluginGitPRMonitor` (GitHub; issue [#23](https://github.com/p4cino/cmw-ai-apple/issues/23), tam oznaczone jako „PLG-DEV-04”). Zostaje próba z prawdziwym kontem i dostawca GitLab | P1 | Keychain |
| PLG-DEV-09 | ⚠️ Spike: limity i zużycie AI. ✅ Zamknięty jako `PluginAIQuota` ([#30](https://github.com/p4cino/cmw-ai-apple/issues/30)) z trzema dostawcami: GitHub Copilot (API billingowe, klucz użytkownika), Claude (tylko organizacje API, wydatki wobec budżetu) i Codex (lokalne logi `rollout-*.jsonl`). Cursor i Gemini nie mają legalnego źródła dla zwykłego użytkownika i są oznaczone jako nieobsługiwane. 🟡 Odpowiedzi dostawców sprawdzono tylko na fixture'ach, nie na prawdziwych kontach | P2 | Keychain |

**Stan:** 🟡 PLG-DEV-00 – PLG-DEV-07. Kod i testy są gotowe; otwarta jest próba na Macu z prawdziwym
kontem Jira i płatnym modelem oraz adapter Codex z PLG-DEV-05. Opis: [`docs/DEV_HUB.md`](docs/DEV_HUB.md).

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
| PLG-UTIL-03 | Przypomnienia i szybkie dodawanie zadań. ✅ Zadania lokalne, szybkie dodawanie z notcha i z palety oraz planer tygodnia obok wydarzeń z kalendarza (tylko odczyt) gotowe jako `PluginTasksPlanner` ([#27](https://github.com/p4cino/cmw-ai-apple/issues/27)). ⬜ Integracji z Przypomnieniami Apple (EventKit Reminders) nie ma. 🟡 Nie sprawdzono z prawdziwym kalendarzem | P1 | Calendars |
| PLG-UTIL-10 | Zakładki z przeglądarki. ✅ Kod i testy gotowe jako `PluginBookmarks` ([#26](https://github.com/p4cino/cmw-ai-apple/issues/26)): zapis aktywnej karty Safari, Chrome, Arc i Brave statycznym AppleScriptem, foldery, tagi, notatki i szybkie wyszukiwanie. 🟡 Nie sprawdzono z prawdziwymi przeglądarkami | P2 | Automation |
| PLG-UTIL-04 | Uruchamianie Skrótów Apple z palety | P2 | – |
| PLG-UTIL-05 | Próbnik koloru (`NSColorSampler`), format HEX, RGB i OKLCH | P2 | – |
| PLG-UTIL-06 | Kalkulator i przeliczanie jednostek w palecie, bez sieci | P2 | – |
| PLG-UTIL-07 | OCR zaznaczonego obszaru (Vision, lokalnie) | P2 | Screen Recording |
| PLG-UTIL-08 | Snippety tekstowe wstawiane przez schowek | P3 | – |
| PLG-UTIL-09 | [#68](https://github.com/p4cino/cmw-ai-apple/issues/68). Launcher: wyszukiwanie aplikacji, plików i ustawień z jednego skrótu, razem ze snippetami (PLG-UTIL-08), jak „Thunderstorm” w Droppy. Dziś paleta komend zna tylko akcje wtyczek. Zależy od CORE-07. Z przeglądu konkurencji | P2 | – |

---

## E5. Głos

Całość działa lokalnie. Nagranie jest usuwane po transkrypcji, chyba że użytkownik zdecyduje inaczej.

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-VOICE-01 | ⚠️ Spike: `whisper.cpp` czy WhisperKit. Porównać jakość PL i EN, opóźnienie, pamięć i rozmiar modelu | P1 | Microphone |
| PLG-VOICE-02 | Nagrywanie z notcha z poziomem sygnału i Live Activity | P1 | Microphone |
| PLG-VOICE-03 | Transkrypcja PL i EN z wykrywaniem języka | P1 | – |
| PLG-VOICE-04 | Pobieranie modeli na żądanie, z sumą kontrolną i usuwaniem | P1 | – |
| PLG-VOICE-05 | Podsumowanie i lista zadań przez Foundation Models. Bez Apple Intelligence zostaje sama transkrypcja | P2 | – |
| PLG-VOICE-06 | Wstawianie tekstu w aktywnej aplikacji | P2 | Accessibility |
| PLG-VOICE-07 | Transkrypcja jako opis zadania dla `AgentRunner` | P2 | – |

---

## E6. Live Activities i komunikacja

macOS nie daje publicznego API do cudzych powiadomień ani rozmów, więc większość epiku to spike'i.

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-COM-01 | Lokalne API (Unix socket i CLI) do publikowania aktywności ze skryptów | P1 | – |
| PLG-COM-02 | Status spotkania na podstawie użycia kamery i mikrofonu, bez podsłuchu treści | P2 | – |
| PLG-COM-03 | Slack: wzmianki i status, token użytkownika | P2 | Keychain |
| PLG-COM-04 | ⚠️ Spike, wysokie ryzyko: odczyt powiadomień innych aplikacji. Tylko przez Accessibility, kruche | P3 | Accessibility |
| PLG-COM-05 | ⚠️ Spike, wysokie ryzyko: połączenia z iPhone'a. Brak publicznego API do odbierania | P3 | Accessibility |
| PLG-COM-06 | ⚠️ Spike, wysokie ryzyko: podgląd iMessage. Wymaga czytania prywatnej bazy | P3 | Full Disk Access |
| PLG-COM-07 | ⚠️ Spike, wysokie ryzyko: Live Activities z iPhone'a. Mirroring jest zamknięty dla aplikacji | P3 | – |
| PLG-COM-08 | [#71](https://github.com/p4cino/cmw-ai-apple/issues/71). ⚠️ Spike: aplikacje towarzyszące na iPhone'a i Androida (synchronizacja schowka, plików i aktywności z Maciem), jak „Beam” w Droppy. Najpierw ustalić, ile da się zrobić bez własnego serwera, na bazie LAN Share (#40). Z przeglądu konkurencji | P3 | Local Network |

**Reguła decyzji:** funkcja wymagająca prywatnego API lub Full Disk Access nie wchodzi do zestawu
domyślnego. Może powstać najwyżej jako osobna, wyraźnie oznaczona wtyczka.

---

## E7. System, sprzęt, audio i wellbeing

| ID | Zadanie | Prio | Uprawnienia |
| --- | --- | --- | --- |
| PLG-SYS-01 | Monitor CPU, GPU, RAM, sieci i dysku. ✅ Kod i testy gotowe jako `PluginSystemMonitor` ([#44](https://github.com/p4cino/cmw-ai-apple/issues/44)): próbkowanie co 1 s tylko przy widocznym widoku, w tle co 5 s i tylko gdy włączona jest reguła alertu (domyślnie CPU 90% przez 60 s) | P2 | – |
| PLG-SYS-02 | ⚠️ Spike: temperatury i wentylatory. Czujniki Apple Silicon są nieudokumentowane | P3 | – |
| PLG-SYS-03 | Bateria i połączenie urządzeń Bluetooth. ✅ Kod i testy gotowe jako `PluginBluetoothBattery` ([#37](https://github.com/p4cino/cmw-ai-apple/issues/37)): powiadomienie o połączeniu, poziomy baterii i jednorazowy alert niskiego poziomu. Poziom baterii tylko dla akcesoriów z publicznym wpisem HID, AirPods pokazują „Battery unavailable”. 🟡 Nie sprawdzono z prawdziwymi akcesoriami | P2 | Bluetooth |
| PLG-SYS-04 | Podłączenie dysków i bezpieczne wysuwanie | P2 | – |
| PLG-SYS-05 | Ostrzeżenia sprzętowe. ✅ Kod i testy gotowe jako `PluginHardwareAlerts` ([#44](https://github.com/p4cino/cmw-ai-apple/issues/44)): ładowarka za słaba na obciążenie oraz łącze USB wolniejsze niż dotychczas najlepsze dla tego samego modelu. Nie wykrywa pierwszego wolnego połączenia ani degradacji Thunderbolt (brak wiarygodnego źródła w publicznym API). 🟡 Nie sprawdzono z prawdziwą ładowarką i USB | P2 | – |
| PLG-AUD-01 | ⚠️ Spike: głośność osobno dla aplikacji (Core Audio process taps) | P2 | System Audio Recording |
| PLG-WELL-01 | Przerwy dla oczu i przypomnienia o ruchu, wstrzymywane na spotkaniach | P2 | – |
| PLG-WELL-02 | Pogoda. ✅ Kod i testy gotowe jako `PluginWeather` ([#34](https://github.com/p4cino/cmw-ai-apple/issues/34)): Open-Meteo bez klucza, miasto z wyszukiwarki lub jednorazowa lokalizacja, odświeżanie najwyżej co 30 minut i tylko przy otwartej zakładce. 🟡 Nie wykonano zapytania do prawdziwego Open-Meteo ani do CoreLocation | P3 | Location lub ręczne miasto |

---

## E8. Zewnętrzne wtyczki i dystrybucja

| ID | Zadanie | Prio |
| --- | --- | --- |
| DIST-01 | Budowa pakietu `.app` (`arm64`) z `Info.plist`, opisami uprawnień i metadanymi App Intents (`Scripts/build-app.sh`, [#47](https://github.com/p4cino/cmw-ai-apple/issues/47)). 🟡 Gotowe, zostaje próba na Macu | P0 |
| DIST-02 | **Przed pierwszym wydaniem** (przegląd konkurencji: Vorssaint i Atoll reklamują się podpisem i notaryzacją, Boring Notch jest karany za brak). Podpis Developer ID, hardened runtime i notaryzacja w CI ([#43](https://github.com/p4cino/cmw-ai-apple/issues/43)). ⬜ Dziś podpis ad-hoc | P1 |
| DIST-03 | Obraz `.dmg` publikowany w GitHub Releases (`Scripts/build-dmg.sh`, `release.yml`, [#47](https://github.com/p4cino/cmw-ai-apple/issues/47)). 🟡 Pipeline gotowy | P1 |
| DIST-04 | Homebrew Cask. 🟡 Szablon w repo i wersja generowana przez pipeline; tap trzeba założyć ręcznie (`Packaging/Homebrew/README.md`) | P1 |
| DIST-05 | Aktualizacje przez Sparkle 2 z podpisem EdDSA, kanały Stable i Beta, bez profilowania systemu. 🟡 Zakładka *Updates* w ustawieniach; przed pierwszym wydaniem potrzebny sekret `SPARKLE_EDDSA_PRIVATE_KEY` | P1 |
| SDK-01 | Stabilne, wersjonowane API `NotchPluginSDK` z dokumentacją DocC i szablonem wtyczki | P1 |
| SDK-02 | ⚠️ Spike: ładowanie zewnętrznych wtyczek. Osobny proces (ExtensionKit) czy bundle w procesie aplikacji | P2 |
| SDK-03 | Katalog wtyczek społeczności jako repozytorium Git, bez serwera | P3 |

Pipeline wydania (tag `v*`) jest gotowy, ale nie ma jeszcze żadnego wydania ani tagu, więc `brew
install --cask` i pobranie `.dmg` nie działają. Buildy są podpisane ad-hoc i niezanotaryzowane.

**Do decyzji**

- **Licencja.** Bez pliku `LICENSE` projekt formalnie nie jest open source.
- **Koszt notaryzacji.** Wymaga płatnego członkostwa w Apple Developer Program. Aplikacja pozostaje
  darmowa, ale projekt ponosi ten koszt. Bez notaryzacji Gatekeeper blokuje pierwsze uruchomienie.
- **Izolacja.** Wtyczka w procesie aplikacji dziedziczy jej uprawnienia, więc niezaufany kod wymaga
  osobnego procesu.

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
Otwarte zostają CORE-06 i CORE-07.
