# SpotiMenu Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Eine macOS-Menüleisten-App, die über die Spotify Web API anzeigt, welcher Song gerade auf einem beliebigen Gerät des Kontos läuft, und beim Klick eine kompakte Steuerung aufklappt.

**Architecture:** Natives Xcode-Projekt, SwiftUI `MenuBarExtra` im `.window`-Stil. Ein `SpotifyClient` hinter einem Protokoll kapselt alle HTTP-Aufrufe; ein `@Observable PlayerStore` ist die einzige Quelle der Wahrheit; ein `PollScheduler` bestimmt das Abfrageintervall aus Popover-Zustand und Energiesignalen. Authentifizierung über Authorization Code mit PKCE, Refresh-Token in der Keychain.

**Tech Stack:** Swift 6.4, SwiftUI, Swift Testing, `ASWebAuthenticationSession`, `SMAppService`, Security.framework. Keine Fremdbibliotheken.

**Spec:** `docs/superpowers/specs/2026-12-10-spotify-menubar-design.md`

## Global Constraints

Gelten implizit für jede Aufgabe.

- Deployment Target **macOS 14.0**; Swift 6.4, Swift Testing.
- **Keine Fremdbibliotheken**, keine Paketabhängigkeiten.
- Bundle-ID `de.brickmakers.spotimenu`, Produktname `SpotiMenu`.
- `LSUIElement = true` — kein Dock-Icon, kein Fenster, kein Menüleistenmenü der App selbst.
- Redirect URI exakt `http://127.0.0.1:38402/callback` — **fester Port**, die App muss auf genau diesem lauschen. (Spotifys Doku erlaubt portlose Loopback-Registrierung, das Dashboard lehnt sie ab; siehe Spec.)
- Scopes exakt: `user-read-playback-state`, `user-modify-playback-state`, `user-read-currently-playing`, `user-library-read`, `user-library-modify`.
- Jeder Abruf des Wiedergabezustands sendet `additional_types=episode`.
- Keychain: `kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlock`, Zugriff über die Team-ID-Zugriffsgruppe.
- Access-Token wird erneuert, sobald die Restlaufzeit **unter 60 Sekunden** fällt.
- Titel in der Leiste: Deckel bei **25 Zeichen**, danach `…`.
- Maße: Popover 320 pt, Popover-Cover 88 pt, Leisten-Cover 16 pt mit 3 pt Eckenradius, pausiert 55 % Deckkraft.
- **Alle Testbefehle werden mit `bmtest` vorangestellt** (Projektvorgabe).
- Keine Tests gegen die echte API im normalen Lauf.

## Review Focus

Fünf Eingabeklassen, die die Spec voraussetzt, ohne sie auszuformulieren. Für jede ist unten in der zuständigen Aufgabe ein Test ergänzt.

1. **`is_playing: true`, aber `item` ist `null`** — Spotify liefert das bei Werbung und in Übergängen. Erwartung: Zustand „nichts aktiv“, kein Absturz, keine leere Leistenzeile. → Aufgabe 3.
2. **Titel mit Emoji oder kombinierenden Zeichen** — die Kürzung auf 25 darf keine Graphem-Cluster zerschneiden, sonst stehen zerbrochene Zeichen in der Leiste. → Aufgabe 9.
3. **Gerät ohne Lautstärkeregelung (`volume_percent: null`)** — viele Bluetooth-Boxen. Erwartung: Regler ausgegraut statt Absturz oder Sprung auf 0. → Aufgabe 10.
4. **`progress_ms` läuft über `duration_ms` hinaus** — entsteht zwangsläufig, wenn die lokale Hochzählung über das Songende hinausläuft, bevor die nächste Antwort kommt. Erwartung: Balken bleibt am Ende stehen, Zeiten bleiben plausibel. → Aufgabe 7.
5. **Zwei Steueraktionen in schneller Folge** — zweimal „Vor“ innerhalb der 400-ms-Abgleichsfrist. Erwartung: der spätere Abgleich überschreibt nicht den neueren optimistischen Zustand. → Aufgabe 7.

---

## Aufgabe 0: Spike (Wegwerfcode)

**Blockiert alles Weitere.** Nicht TDD, keine Tests, nichts davon wandert in die App. Braucht die Client-ID von Tim.

**Files:**
- Create: `spike/probe.swift` (wird am Ende gelöscht oder bleibt ungenutzt liegen)
- Create: `Tests/Fixtures/*.json` — **das einzige Artefakt, das bleibt**

- [ ] **Schritt 1:** PKCE-Login einmal vollständig durchlaufen, Access-Token erhalten.
- [ ] **Schritt 2:** `GET /v1/me/player` abrufen, einmal mit und einmal ohne `additional_types=episode`. Rohantworten speichern.
- [ ] **Schritt 3:** `PUT /v1/me/player/pause` absetzen, Statuscode protokollieren.
- [ ] **Schritt 4:** `PUT /v1/me/library` mit einer Track-URI prüfen.
- [ ] **Schritt 5:** Lese-Pfad für den Gespeichert-Zustand suchen (`GET /me/tracks/contains` und generische Entsprechung).
- [ ] **Schritt 6:** Ratenbudget messen — mehrere Minuten im Sekundentakt abfragen, bis `429` kommt, `Retry-After` protokollieren.
- [ ] **Schritt 7:** Rohantworten als Fixtures nach `Tests/Fixtures/` legen: `playing-track.json`, `playing-episode.json`, `paused.json`, `no-device.json`, `local-file.json`, `devices.json`. Felder mit persönlichem Bezug (Nutzer-ID, Gerätenamen) dabei durch Platzhalter ersetzen.
- [ ] **Schritt 8:** Bericht an Tim: Was funktioniert, was nicht, welches Ratenbudget gilt. **Stopp — Tim entscheidet, ob weitergebaut wird.**

**Ergebnis beeinflusst:** Aufgabe 8 (Herz: zustandsbehaftet oder zustandslos) und Aufgabe 8/7 (`PollScheduler`: feste Intervalle oder adaptives Zurückfahren als Grundmechanik).

---

## Dateistruktur

| Datei | Verantwortung |
|---|---|
| `Sources/App/SpotiMenuApp.swift` | `@main`, `MenuBarExtra`, Verdrahtung der Objekte |
| `Sources/App/MenuBarLabel.swift` | Leistenelement: Cover, gekürzter Titel, Zustände |
| `Sources/App/PopoverView.swift` | Popover-Rahmen und Zustandsweichen |
| `Sources/App/NowPlayingHeader.swift` | Cover, Titel, Interpret/Show, Herz |
| `Sources/App/TransportControls.swift` | Fortschritt, Shuffle/Prev/Play/Next/Repeat, Lautstärke |
| `Sources/App/DeviceList.swift` | Gerätezeile und Geräteauswahl |
| `Sources/App/OverflowMenu.swift` | Autostart, In Spotify öffnen, Abmelden, Beenden |
| `Sources/Auth/AuthService.swift` | PKCE, Loopback-Empfang, Token-Tausch und -Erneuerung |
| `Sources/Auth/TokenStore.swift` | Keychain |
| `Sources/Spotify/Models.swift` | `PlaybackState`, `NowPlaying`, `Device`, `RepeatMode` |
| `Sources/Spotify/Endpoints.swift` | URL- und Request-Bau je Endpoint |
| `Sources/Spotify/SpotifyClient.swift` | Protokoll, Umsetzung, Fehlerabbildung, 401-Wiederholung |
| `Sources/Player/PlayerStore.swift` | Zustand, optimistische Aktualisierung, Fortschritts-Hochzählung |
| `Sources/Player/PollScheduler.swift` | Intervall-Zustandsautomat, Energiesignale, 429-Rückfahrt |
| `Sources/Player/ArtworkCache.swift` | Cover-Zwischenspeicher |
| `Makefile` | `make install` |

---

## Aufgabe 1: Projektgerüst und Installationsweg

**Files:**
- Create: `SpotiMenu.xcodeproj`, `Sources/App/SpotiMenuApp.swift`, `Sources/App/Info.plist`, `Makefile`
- Test: `Tests/SpotiMenuTests/BundleConfigurationTests.swift`

**Interfaces:**
- Produces: App-Target `SpotiMenu`, Test-Target `SpotiMenuTests`, lauffähige Leisten-App mit Platzhaltersymbol.

- [ ] **Schritt 1: Failing Test schreiben**

```swift
@Test func appLaeuftOhneDockIcon() {
    let plist = Bundle(for: BundleMarker.self).infoDictionary!
    #expect(plist["LSUIElement"] as? Bool == true)
    #expect(plist["CFBundleIdentifier"] as? String == "de.brickmakers.spotimenu")
}
```

- [ ] **Schritt 2: Test laufen lassen, er muss fehlschlagen**

Run: `bmtest xcodebuild test -scheme SpotiMenu -destination 'platform=macOS'`
Erwartet: FAIL — Target existiert noch nicht.

- [ ] **Schritt 3: Xcode-Projekt anlegen.** App-Target `SpotiMenu`, Deployment Target 14.0, automatische Signierung mit stabiler „Apple Development“-Identität, `LSUIElement = true`, Bundle-ID wie oben. Test-Target `SpotiMenuTests` mit Swift Testing.
- [ ] **Schritt 4: `SpotiMenuApp.swift` implementieren** — `@main struct SpotiMenuApp: App` mit `MenuBarExtra("SpotiMenu", systemImage: "music.note") { Text("Platzhalter") }.menuBarExtraStyle(.window)`.
- [ ] **Schritt 5: `Makefile` mit Ziel `install`** — baut die Release-Konfiguration, beendet eine laufende Instanz, kopiert das Bundle nach `/Applications`, startet es neu.
- [ ] **Schritt 6: Tests laufen lassen**

Run: `bmtest xcodebuild test -scheme SpotiMenu -destination 'platform=macOS'`
Erwartet: PASS

- [ ] **Schritt 7: `make install` ausführen und prüfen**, dass das Notensymbol in der Menüleiste erscheint und kein Dock-Icon auftaucht.
- [ ] **Schritt 8: Commit**

---

## Aufgabe 2: Datenmodell

**Files:**
- Create: `Sources/Spotify/Models.swift`
- Test: `Tests/SpotiMenuTests/ModelsTests.swift`
- Nutzt: `Tests/Fixtures/*.json` aus Aufgabe 0

**Interfaces:**
- Produces:
  - `enum NowPlaying: Equatable { case track(Track), episode(Episode), localFile(LocalFile) }`
  - `struct Track { let id: String; let uri: String; let title: String; let artist: String; let album: String; let durationMs: Int; let artworkURL: URL? }`
  - `struct Episode { let id: String; let uri: String; let title: String; let showName: String; let durationMs: Int; let artworkURL: URL? }`
  - `struct LocalFile { let title: String; let artist: String?; let durationMs: Int }`
  - `struct Device: Identifiable, Equatable { let id: String; let name: String; let type: String; let isActive: Bool; let supportsVolume: Bool; let volumePercent: Int? }`
    — **`supports_volume` liefert Spotify ausdrücklich mit** (im Spike bestätigt). Das ist das verlässliche Signal für Review Focus 3; `volume_percent == nil` ist nur ein Nebeneffekt.
  - `enum RepeatMode: String { case off, context, track }`
  - `struct PlaybackState: Equatable { let item: NowPlaying?; let isPlaying: Bool; let progressMs: Int; let device: Device?; let shuffle: Bool; let repeatMode: RepeatMode }`
- `NowPlaying` hat berechnete Eigenschaften `title`, `subtitle`, `tertiary: String?`, `artworkURL: URL?`, `saveableURI: String?` (bei Episode und lokaler Datei `nil`).
- Produces: `init(json: Data) throws` auf `PlaybackState`.
- Produces: Testhilfe `func fixture(_ name: String) -> Data` in `Tests/SpotiMenuTests/Fixtures.swift`, die aus `Tests/Fixtures/` lädt. Alle späteren Aufgaben nutzen sie.

- [ ] **Schritt 1: Failing Tests schreiben** — je ein Test pro Fixture.

```swift
@Test func dekodiertSong() throws {
    let s = try PlaybackState(json: fixture("playing-track.json"))
    #expect(s.isPlaying == true)
    #expect(s.item?.title == "Bohemian Rhapsody")
    #expect(s.item?.subtitle == "Queen")
    #expect(s.item?.tertiary == "A Night at the Opera")
    #expect(s.item?.saveableURI != nil)
}

@Test func dekodiertEpisodeMitShowStattInterpret() throws {
    let s = try PlaybackState(json: fixture("playing-episode.json"))
    #expect(s.item?.tertiary == nil)
    #expect(s.item?.saveableURI == nil)   // Episoden sind nicht speicherbar
}

@Test func dekodiertLokaleDateiOhneCover() throws {
    let s = try PlaybackState(json: fixture("local-file.json"))
    #expect(s.item?.artworkURL == nil)
    #expect(s.item?.saveableURI == nil)
}

@Test func dekodiertZustandOhneAktivesGeraet() throws {
    let s = try PlaybackState(json: fixture("no-device.json"))
    #expect(s.device == nil)
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL, Typen fehlen.
- [ ] **Schritt 3: `Models.swift` implementieren.** Die Weiche zwischen `track` und `episode` läuft über `item.type` (`currently_playing_type` stimmt damit überein); eine lokale Datei erkennt man an `item.is_local == true`.

  **Im Spike gegen echte Daten bestätigt — hier weichen die beiden Formen ab:**

  | | Track | Episode |
  |---|---|---|
  | Cover | `item.album.images` | **`item.images`** (kein `album`!) |
  | Zeile 2 | `item.artists[0].name` | `item.show.name` |
  | Zeile 3 | `item.album.name` | leer |
  | `album` / `artists` | vorhanden | **fehlen ganz** |

  Ein gemeinsamer Dekodierpfad, der blind `item.album.images` liest, stürzt bei Episoden ab oder liefert kein Cover. Deshalb der Aufzählungstyp mit getrennter Dekodierung je Fall.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 3: Fehlerabbildung und Zustandsweiche

**Files:**
- Create: `Sources/Spotify/SpotifyError.swift`
- Test: `Tests/SpotiMenuTests/SpotifyErrorTests.swift`

**Interfaces:**
- Produces: `enum SpotifyError: Error, Equatable { case nothingPlaying, notAuthenticated, premiumRequired, noActiveDevice, rateLimited(retryAfter: TimeInterval), transport(String) }`
- Produces: `static func map(status: Int, headers: [String: String]) -> SpotifyError?` — `nil` bedeutet Erfolg.

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func bildetStatuscodesAb() {
    #expect(SpotifyError.map(status: 200, headers: [:]) == nil)
    #expect(SpotifyError.map(status: 204, headers: [:]) == .nothingPlaying)
    #expect(SpotifyError.map(status: 403, headers: [:]) == .premiumRequired)
    #expect(SpotifyError.map(status: 404, headers: [:]) == .noActiveDevice)
    #expect(SpotifyError.map(status: 429, headers: ["Retry-After": "7"]) == .rateLimited(retryAfter: 7))
}

// Review Focus 1
@Test func spielendOhneItemGiltAlsNichtsAktiv() throws {
    let s = try PlaybackState(json: fixture("playing-no-item.json"))  // is_playing: true, item: null
    #expect(s.item == nil)
    #expect(PlayerPhase(from: s) == .idle)
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: `SpotifyError` und `enum PlayerPhase { case idle, playing, paused, noDevice, loggedOut }` samt `init(from:)` implementieren.** Fixture `playing-no-item.json` von Hand anlegen, falls der Spike sie nicht erwischt hat.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 4: Keychain

**Files:**
- Create: `Sources/Auth/TokenStore.swift`
- Test: `Tests/SpotiMenuTests/TokenStoreTests.swift`

**Interfaces:**
- Produces: `protocol TokenStoring { func save(refreshToken: String) throws; func loadRefreshToken() throws -> String?; func clear() throws }`
- Produces: `struct KeychainTokenStore: TokenStoring` mit `init(service: String = "de.brickmakers.spotimenu")`

- [ ] **Schritt 1: Failing Tests schreiben** — Speichern, Lesen, Überschreiben, Löschen, Lesen nach Löschen ergibt `nil`. Die Tests nutzen einen eigenen `service`-Namen mit Zufallssuffix und räumen ihn wieder ab.
- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: `KeychainTokenStore` implementieren** mit `kSecClassGenericPassword` und `kSecAttrAccessibleAfterFirstUnlock`. Speichern ist ein `SecItemUpdate` mit `SecItemAdd` als Rückfall.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 5: PKCE und Token-Lebenszyklus

**Files:**
- Create: `Sources/Auth/AuthService.swift`
- Test: `Tests/SpotiMenuTests/AuthServiceTests.swift`

**Interfaces:**
- Consumes: `TokenStoring` (Aufgabe 4)
- Produces:
  - `struct PKCEPair { let verifier: String; let challenge: String }`, `static func generate() -> PKCEPair`
  - `static func authorizationURL(clientID: String, redirectURI: String, challenge: String, state: String) -> URL`
  - `actor AuthService` mit `func validAccessToken() async throws -> String`, `func login() async throws`, `func logout() throws`, `func startCallbackListener() async throws`
  - `static let redirectURI = "http://127.0.0.1:38402/callback"`, `static let callbackPort: UInt16 = 38402`
  - `enum AuthError: Error, Equatable { case callbackPortUnavailable(UInt16), stateMismatch, userCancelled }`
  - `struct TokenSet { let accessToken: String; let refreshToken: String?; let expiresAt: Date }`

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func challengeIstBase64URLOhnePaddingVomSHA256DesVerifiers() {
    let p = PKCEPair.generate()
    let erwartet = Data(SHA256.hash(data: Data(p.verifier.utf8)))
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    #expect(p.challenge == erwartet)
    #expect(p.verifier.count >= 43 && p.verifier.count <= 128)
}

@Test func authURLTraegtAlleScopesUndS256() {
    let url = AuthService.authorizationURL(clientID: "abc", redirectURI: AuthService.redirectURI,
                                           challenge: "ch", state: "st")
    #expect(AuthService.redirectURI == "http://127.0.0.1:38402/callback")
    let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
    #expect(q.first { $0.name == "code_challenge_method" }?.value == "S256")
    #expect(q.first { $0.name == "scope" }?.value ==
            "user-read-playback-state user-modify-playback-state user-read-currently-playing user-library-read user-library-modify")
}

@Test func erneuertVorausschauendUnterEinerMinute() async throws {
    let fake = FakeTokenEndpoint()
    let a = AuthService(store: InMemoryStore(refreshToken: "r"), endpoint: fake,
                        current: TokenSet(accessToken: "alt", refreshToken: "r",
                                          expiresAt: Date().addingTimeInterval(59)))
    _ = try await a.validAccessToken()
    #expect(fake.refreshCalls == 1)
}

@Test func gibtBestehendesTokenZurueckWennNochLangeGueltig() async throws { /* expiresAt +600 → refreshCalls == 0 */ }

@Test func fehlgeschlageneErneuerungVerwirftToken() async throws {
    // endpoint wirft → validAccessToken wirft .notAuthenticated, store.loadRefreshToken() == nil
}

@Test func belegterPortMeldetSichImKlartext() async {
    let blocker = try! NWListener(using: .tcp, on: 38402)   // Port vorab belegen
    blocker.start(queue: .main)
    defer { blocker.cancel() }
    await #expect(throws: AuthError.callbackPortUnavailable(38402)) {
        try await AuthService(...).startCallbackListener()
    }
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: `AuthService` implementieren.** Der Token-Endpunkt sitzt hinter `protocol TokenEndpoint`, damit die Tests ohne Netz laufen. Der Rückruf wird über `ASWebAuthenticationSession` plus einen `NWListener` auf dem **festen Port 38402** empfangen; ist der Port belegt, wirft `startCallbackListener()` sofort `.callbackPortUnavailable` und das Popover zeigt den Grund im Klartext statt zu hängen. Der `state`-Parameter wird beim Rückruf geprüft (`.stateMismatch`). `login()` selbst wird nicht per Test abgedeckt (interaktiv).
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 6: SpotifyClient

**Files:**
- Create: `Sources/Spotify/Endpoints.swift`, `Sources/Spotify/SpotifyClient.swift`
- Test: `Tests/SpotiMenuTests/SpotifyClientTests.swift`

**Interfaces:**
- Consumes: `AuthService.validAccessToken()`, `SpotifyError.map`, Modelle aus Aufgabe 2
- Produces: `protocol SpotifyControlling` mit `playbackState() async throws -> PlaybackState`, `devices() async throws -> [Device]`, `play()`, `pause()`, `next()`, `previous()`, `seek(toMs:)`, `setVolume(percent:)`, `setShuffle(_:)`, `setRepeat(_:)`, `transfer(toDeviceID:)`, `save(uri:)`, `unsave(uri:)` — alle `async throws`.
- Produces: `struct SpotifyClient: SpotifyControlling` mit `init(auth: AuthService, transport: HTTPTransport)`

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func zustandsabrufSendetAdditionalTypes() async throws {
    let t = FakeTransport(responding: .ok(fixture("playing-track.json")))
    _ = try await SpotifyClient(auth: stubAuth, transport: t).playbackState()
    #expect(t.lastRequest!.url!.query!.contains("additional_types=episode"))
}

@Test func wiederholtEinmalNach401() async throws {
    let t = FakeTransport(responding: .status(401), then: .ok(fixture("playing-track.json")))
    _ = try await SpotifyClient(auth: stubAuth, transport: t).playbackState()
    #expect(t.requestCount == 2)
    #expect(stubAuth.forcedRefreshes == 1)
}

@Test func wiederholtNichtZweimal() async throws {
    // zweimal 401 → wirft .notAuthenticated, requestCount == 2
}

@Test func geraetewechselSendetDeviceIDs() async throws {
    // transfer(toDeviceID: "dev1") → PUT /v1/me/player, Body enthält {"device_ids":["dev1"]}
}

@Test func lautstaerkeWirdAufNullBisHundertBegrenzt() async throws {
    // setVolume(percent: 140) → volume_percent=100 ; -5 → 0
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: `Endpoints.swift` und `SpotifyClient` implementieren.** `Endpoints` ist eine reine Funktionssammlung, die `URLRequest`-Objekte baut; `SpotifyClient` hängt den Bearer-Token an, führt aus, bildet Fehler ab und wiederholt bei `401` genau einmal nach erzwungener Token-Erneuerung. `protocol HTTPTransport { func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) }`.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 7: PlayerStore

**Files:**
- Create: `Sources/Player/PlayerStore.swift`
- Test: `Tests/SpotiMenuTests/PlayerStoreTests.swift`

**Interfaces:**
- Consumes: `SpotifyControlling`, `PlaybackState`, `PlayerPhase`
- Produces: `@Observable @MainActor final class PlayerStore` mit `var state: PlaybackState?`, `var phase: PlayerPhase`, `var displayedProgressMs: Int`, `var lastPlayed: NowPlaying?`, `func refresh() async`, `func togglePlayPause() async`, `func next() async`, `func previous() async`, `func seek(toMs:) async`, `func tick(now: Date)`
- `tick(now:)` ist die testbare Hochzählung; der Zeitgeber ruft sie auf.

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func optimistischerWechselIstSofortSichtbar() async {
    let store = PlayerStore(client: FakeClient(delayMs: 500, state: spielend))
    await store.togglePlayPause()
    #expect(store.phase == .paused)        // ohne auf die Antwort zu warten
}

@Test func serverantwortGewinntBeiAbweichung() async {
    // Client meldet weiterhin isPlaying == true → nach dem Abgleich ist phase == .playing
}

// Review Focus 5
@Test func spaeterAbgleichUeberschreibtNeuerenOptimismusNicht() async {
    // zweimal next() innerhalb der 400-ms-Frist; der Abgleich der ersten Aktion
    // darf den Zustand der zweiten nicht zurücksetzen (Generationszähler)
}

// Review Focus 4
@Test func fortschrittBleibtAmSongendeStehen() {
    let store = PlayerStore(client: FakeClient(state: spielendBeiMs: 295_000, dauer: 300_000))
    store.tick(now: Date().addingTimeInterval(30))     // würde auf 325_000 laufen
    #expect(store.displayedProgressMs == 300_000)
}

@Test func merktSichZuletztGespieltes() async {
    // erst spielend, dann .nothingPlaying → lastPlayed bleibt der vorige Titel
}

@Test func netzfehlerLaesstDenLetztenZustandStehen() async {
    let store = PlayerStore(client: FakeClient(state: spielend))
    await store.refresh()
    store.client.nextResult = .failure(SpotifyError.transport("offline"))
    await store.refresh()
    #expect(store.phase == .playing)          // kein Sprung auf .idle oder .loggedOut
    #expect(store.state?.item?.title == "Bohemian Rhapsody")
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: `PlayerStore` implementieren.** Jede Steueraktion erhöht einen Generationszähler, aktualisiert den Zustand sofort und plant nach 400 ms einen Abgleich; trifft ein Abgleich mit veralteter Generation ein, wird er verworfen. `tick` begrenzt auf `durationMs`.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 8: PollScheduler

**Files:**
- Create: `Sources/Player/PollScheduler.swift`
- Test: `Tests/SpotiMenuTests/PollSchedulerTests.swift`

**Interfaces:**
- Produces: `struct PollContext { var popoverOpen = false; var isPlaying = false; var displayAsleep = false; var screenLocked = false; var systemAsleep = false; var backoffUntil: Date? = nil }` — **alle Felder mit Standardwert**, damit die Tests nur das Relevante nennen müssen.
- Produces: `enum PollInterval: Equatable { case seconds(TimeInterval), suspended }`, `static func interval(for ctx: PollContext, now: Date) -> PollInterval`
- Produces: `@MainActor final class PollScheduler` mit `init(onPoll: @escaping () async -> Void)`, `func start()`, `func stop()`, `func update(_ ctx: PollContext)`, `func noteRateLimit(retryAfter: TimeInterval)`

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func intervalleFolgenDerTabelle() {
    #expect(PollScheduler.interval(for: .init(popoverOpen: true,  isPlaying: true),  now: .now) == .seconds(2))
    #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: true),  now: .now) == .seconds(8))
    #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: false), now: .now) == .seconds(30))
    #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: true, displayAsleep: true), now: .now) == .seconds(60))
    #expect(PollScheduler.interval(for: .init(popoverOpen: false, isPlaying: true, screenLocked: true),  now: .now) == .seconds(60))
    #expect(PollScheduler.interval(for: .init(systemAsleep: true), now: .now) == .suspended)
}

@Test func offenesPopoverSchlaegtBildschirmruhe() {
    // popoverOpen: true + displayAsleep: true → .seconds(2); das Popover ist sichtbar, sonst wäre es nicht offen
}

@Test func rateLimitVerdoppeltVoruebergehend() {
    // noteRateLimit(retryAfter: 5) → innerhalb des Fensters doppeltes Intervall, danach wieder normal
}

@Test func fragtNachDemAufwachenSofortAb() async {
    var abfragen = 0
    let s = PollScheduler(onPoll: { abfragen += 1 })
    s.update(.init(systemAsleep: true));  s.start()
    s.update(.init(systemAsleep: false))          // Aufwachen
    #expect(abfragen == 1)                        // ohne das Intervall abzuwarten
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: `PollScheduler` implementieren.** `interval(for:now:)` ist eine reine Funktion. Der Beobachter hängt an `NSWorkspace.shared.notificationCenter` (`willSleep`, `didWake`, `screensDidSleep`, `screensDidWake`) und am Distributed Notification Center (`com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`). Nach `didWake` wird sofort einmal abgefragt.
- [ ] **Schritt 4:** ~~Falls der Spike ein enges Ratenbudget ergeben hat, exponentielles Zurückfahren einbauen.~~ **Entfällt.** Der Spike hat 250 Aufrufe in 300 Sekunden ohne ein einziges `429` abgesetzt — rund 50 Aufrufe je 30-Sekunden-Fenster. Das engste geplante Intervall (2 s, nur bei offenem Popover) liegt bei 15 je Fenster, also unter einem Drittel. Die feste Verdopplung als Reaktion auf `429` genügt; adaptives Zurückfahren wäre Vorratsbau.
- [ ] **Schritt 5: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 6: Commit**

---

## Aufgabe 9: Leistenelement

**Files:**
- Create: `Sources/App/MenuBarLabel.swift`, `Sources/Player/ArtworkCache.swift`
- Modify: `Sources/App/SpotiMenuApp.swift`
- Test: `Tests/SpotiMenuTests/MenuBarLabelTests.swift`

**Interfaces:**
- Consumes: `PlayerStore`, `PlayerPhase`
- Produces: `enum MenuBarPresentation: Equatable { case artwork(URL?, title: String, dimmed: Bool), symbol(opacity: Double) }` mit `var titleForWidth: String?` (bei `.symbol` gleich `nil`), sowie `static func presentation(for phase: PlayerPhase, item: NowPlaying?) -> MenuBarPresentation`
- Produces: `static func truncate(_ title: String, limit: Int = 25) -> String`
- Produces: `actor ArtworkCache` mit `func image(for url: URL) async -> NSImage?`

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func kuerztAufFuenfundzwanzigZeichen() {
    #expect(MenuBarLabel.truncate("Kurz") == "Kurz")
    #expect(MenuBarLabel.truncate(String(repeating: "a", count: 40)).count == 25)
    #expect(MenuBarLabel.truncate(String(repeating: "a", count: 40)).hasSuffix("…"))
}

// Review Focus 2
@Test func zerschneidetKeineGraphemCluster() {
    let titel = "👨‍👩‍👧‍👦 Familienlied mit sehr langem Namen"
    let gekuerzt = MenuBarLabel.truncate(titel)
    #expect(gekuerzt.unicodeScalars.last != "\u{200D}")        // kein offener Zero-Width Joiner
    #expect(gekuerzt.count <= 25)
    #expect(titel.hasPrefix(String(gekuerzt.dropLast())))      // Präfix bleibt intakt
}

@Test func zustaendeWaehlenDieRichtigeDarstellung() {
    #expect(MenuBarLabel.presentation(for: .paused,    item: song) == .artwork(coverURL, title: "Bohemian Rhapsody", dimmed: true))
    #expect(MenuBarLabel.presentation(for: .idle,      item: nil)  == .symbol(opacity: 1.0))
    #expect(MenuBarLabel.presentation(for: .loggedOut, item: nil)  == .symbol(opacity: 0.5))
}

@Test func breiteHaengtNurAmTitel() {
    let a = MenuBarLabel.presentation(for: .playing, item: song)
    let b = MenuBarLabel.presentation(for: .paused,  item: song)   // nur pausiert
    #expect(a.titleForWidth == b.titleForWidth)                    // Pausieren ändert die Breite nicht
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: Implementieren.** `truncate` arbeitet über `Character`, nicht über `unicodeScalars` oder `utf8`, damit Graphem-Cluster ganz bleiben. `ArtworkCache` hält die letzten 20 Bilder und lädt die kleinste von Spotify angebotene Größe. Die Ansicht selbst besteht aus `Image` (16 pt, 3 pt Radius, Deckkraft 0,55 wenn pausiert) und `Text`.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5:** `SpotiMenuApp` auf `MenuBarLabel` umstellen, `make install`, mit laufender Musik auf dem Handy prüfen, dass Titel und Cover erscheinen.
- [ ] **Schritt 6: Commit**

---

## Aufgabe 10: Popover — Kopf, Transport, Lautstärke

**Files:**
- Create: `Sources/App/PopoverView.swift`, `Sources/App/NowPlayingHeader.swift`, `Sources/App/TransportControls.swift`
- Test: `Tests/SpotiMenuTests/PopoverLogicTests.swift`

**Interfaces:**
- Consumes: `PlayerStore`, `PlayerPhase`, `NowPlaying`
- Produces: `struct PopoverView: View` (320 pt breit), `static func zeitText(_ ms: Int) -> String`
- Produces: `enum VolumeAvailability: Equatable { case adjustable(Int), unavailable }`, `static func volumeAvailability(for device: Device?) -> VolumeAvailability`

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func formatiertZeiten() {
    #expect(PopoverView.zeitText(134_000) == "2:14")
    #expect(PopoverView.zeitText(0) == "0:00")
    #expect(PopoverView.zeitText(3_600_000) == "60:00")   // lange Podcast-Episoden
}

// Review Focus 3
@Test func geraetOhneLautstaerkeregelungIstNichtRegelbar() {
    let box = Device(id: "d", name: "Box", type: "Speaker", isActive: true,
                     supportsVolume: false, volumePercent: nil)
    let mac = Device(id: "m", name: "Mac", type: "Computer", isActive: true,
                     supportsVolume: true, volumePercent: 65)
    #expect(PopoverView.volumeAvailability(for: box) == .unavailable)
    #expect(PopoverView.volumeAvailability(for: nil) == .unavailable)
    #expect(PopoverView.volumeAvailability(for: mac) == .adjustable(65))
    // supportsVolume schlaegt einen vorhandenen Wert: Spotify liefert gelegentlich beides
    #expect(PopoverView.volumeAvailability(for: Device(id: "x", name: "Box2", type: "Speaker",
            isActive: true, supportsVolume: false, volumePercent: 40)) == .unavailable)
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: Implementieren.** `NowPlayingHeader`: Cover 88 pt, Titel, `item.subtitle`, `item.tertiary`. `TransportControls`: Fortschrittsbalken (Senden erst beim Loslassen), Zeiten, Shuffle/Prev/Play/Next/Repeat mit vergrößertem Play/Pause, Lautstärkeregler — bei `.unavailable` ausgegraut und nicht bedienbar. `PopoverView` schaltet nach `phase` zwischen Inhalt, „Gerade läuft nichts“ mit `lastPlayed`, „kein aktives Gerät“ und dem Anmeldeschirm.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5:** `make install`, alle vier Zustände von Hand durchgehen.
- [ ] **Schritt 6: Commit**

---

## Aufgabe 11: Gerätezeile

**Files:**
- Create: `Sources/App/DeviceList.swift`
- Modify: `Sources/App/PopoverView.swift`, `Sources/Player/PlayerStore.swift`
- Test: `Tests/SpotiMenuTests/DeviceListTests.swift`

**Interfaces:**
- Consumes: `SpotifyControlling.devices()`, `.transfer(toDeviceID:)`
- Produces: `PlayerStore.var devices: [Device]`, `func loadDevices() async`, `func transfer(to device: Device) async`
- Produces: `struct DeviceList: View`

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func geraeteWerdenNurBeiOffenemPopoverGeladen() async {
    // Popover zu → loadDevices wird nicht aufgerufen; beim Öffnen genau einmal
}

@Test func wechselSetztAktivesGeraetSofortUndGleichtAb() async {
    // transfer(to: handy) → state.device?.id == handy.id vor der Serverantwort
}

@Test func leereGeraetelisteFuehrtZuNoDevice() async {
    // devices() liefert [] → phase == .noDevice
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: Implementieren.** Die Geräteliste wird beim Öffnen des Popovers geladen, nicht dauerhaft mitgepollt. `DeviceList` ist eine ausklappbare Zeile mit grünem Punkt und Gerätenamen.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 12: ⋯-Menü, Autostart, Abmelden

**Files:**
- Create: `Sources/App/OverflowMenu.swift`
- Modify: `Sources/App/PopoverView.swift`
- Test: `Tests/SpotiMenuTests/LaunchAtLoginTests.swift`

**Interfaces:**
- Consumes: `AuthService.logout()`
- Produces: `struct OverflowMenu: View`, `enum LaunchAtLogin { static var isEnabled: Bool { get }; static func set(_ on: Bool) throws }`

- [ ] **Schritt 1: Failing Test schreiben**

```swift
@Test func autostartLaesstSichUmschalten() throws {
    let vorher = LaunchAtLogin.isEnabled
    try LaunchAtLogin.set(!vorher)
    #expect(LaunchAtLogin.isEnabled == !vorher)
    try LaunchAtLogin.set(vorher)        // Ausgangszustand wiederherstellen
}
```

- [ ] **Schritt 2: Test laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: Implementieren.** `LaunchAtLogin` über `SMAppService.mainApp`. Das Menü enthält „Bei der Anmeldung starten“ (Haken), „In Spotify öffnen“ (`spotify:` URL), „Abmelden“ (Token verwerfen, Zustand `loggedOut`) und „Beenden“.
- [ ] **Schritt 4: Test laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5:** `make install`, Autostart einschalten, Mac neu anmelden, prüfen dass die App startet und **nicht** erneut nach dem Login fragt.
- [ ] **Schritt 6: Commit**

---

## Aufgabe 13: Herz / Bibliothek

**Hängt vom Spike-Ergebnis ab.** Gibt es einen Lese-Pfad, wird das Herz zustandsbehaftet; gibt es keinen, wird es ein zustandsloser Speichern-Knopf.

**Files:**
- Modify: `Sources/App/NowPlayingHeader.swift`, `Sources/Spotify/SpotifyClient.swift`, `Sources/Player/PlayerStore.swift`
- Test: `Tests/SpotiMenuTests/LibraryTests.swift`

**Interfaces:**
- Produces: `PlayerStore.var isSaved: Bool?` (`nil` = unbekannt, zustandsloser Modus), `func toggleSaved() async`

- [ ] **Schritt 1: Failing Tests schreiben**

```swift
@Test func herzIstBeiEpisodenUndLokalenDateienDeaktiviert() {
    #expect(NowPlayingHeader.heartEnabled(for: episode) == false)
    #expect(NowPlayingHeader.heartEnabled(for: lokaleDatei) == false)
    #expect(NowPlayingHeader.heartEnabled(for: song) == true)
}

@Test func speichernSendetDieURINichtDieID() async {
    // toggleSaved() → Body enthält "spotify:track:…", nicht die nackte ID
}

@Test func ohneLesePfadBleibtDerZustandUnbekannt() async {
    // isSaved == nil, das Herz wird nie gefüllt dargestellt
}
```

- [ ] **Schritt 2: Tests laufen lassen** — Erwartet: FAIL
- [ ] **Schritt 3: Implementieren** gemäß Spike-Ergebnis.
- [ ] **Schritt 4: Tests laufen lassen** — Erwartet: PASS
- [ ] **Schritt 5: Commit**

---

## Aufgabe 14: Abnahme

- [ ] **Schritt 1:** Gesamten Testlauf: `bmtest xcodebuild test -scheme SpotiMenu -destination 'platform=macOS'` — alles grün.
- [ ] **Schritt 2:** `make install`, App über mehrere Stunden laufen lassen, dabei prüfen: Titelwechsel vom Handy erscheinen, Breite zappelt nicht, kein erneuter Login, Energieverbrauch in der Aktivitätsanzeige unauffällig.
- [ ] **Schritt 3:** Spike-Reste entfernen (`spike/`), Fixtures behalten.
- [ ] **Schritt 4:** README mit Einrichtungsschritten (Dashboard-App, Client-ID in die Info.plist, `make install`).
- [ ] **Schritt 5: Commit**
