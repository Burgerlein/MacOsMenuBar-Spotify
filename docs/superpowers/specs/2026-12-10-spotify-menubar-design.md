# Spotify-Menüleisten-App für macOS — Design

Datum: 2026-12-10
Status: Entwurf, wartet auf Freigabe

## Worum es geht

Eine kleine macOS-Menüleisten-App, die dauerhaft anzeigt, welcher Song gerade
läuft, und beim Klick ein Popover mit Cover, Fortschritt und einer kompakten
Steuerung aufklappt. Die Daten kommen über die **Spotify Web API**, nicht über
die lokale Spotify-App.

Diese Entscheidung trägt das ganze Design: Die Web API sieht und steuert das
*aktive Spotify-Gerät des Kontos* — Handy, Kopfhörer, Box im Büro — nicht nur
das, was auf diesem Mac läuft. Genau das war der ausschlaggebende Punkt in der
Vorbesprechung.

### Warum

Tims Worte: *„meist auf meinem Handy, deswegen wäre cool wenn ich oben sehe."*

Die Musik läuft überwiegend auf dem Handy, während am Mac gearbeitet wird. Der
Mac zeigt davon heute nichts. **Der Kern des Vorhabens ist also die Anzeige:
in der Menüleiste sehen, was gerade auf einem anderen Gerät spielt.** Die
Steuerung ist willkommene Zugabe, nicht der Auslöser.

Daraus folgt dreierlei:

1. **Die lokale AppleScript-Variante scheidet endgültig aus.** Sie kann genau
   den Fall nicht, um den es geht.
2. **Die Leisten-Anzeige ist das wichtigste Bauteil.** Ist sie träge, falsch
   oder unruhig, ist das Produkt kaputt — unabhängig davon, wie gut die
   Steuerung funktioniert.
3. **Bei einem Teilausfall des Spikes** (Lesen geht, Steuern gibt `403`)
   bliebe eine reine Anzeige-App vermutlich trotzdem wertvoll. Die
   Entscheidung fällt dennoch Tim (siehe Spike).

Die Gerätezeile im Popover beantwortet damit eine echte Frage — „läuft das
gerade auf dem Handy oder auf den Kopfhörern?“ — und ist keine Zierde.

## Ziele

- Auf einen Blick, ohne Klick: Welcher Song läuft gerade?
- Mit einem Klick: Pause/Play, vor, zurück, Position, Lautstärke.
- Sichtbar machen, *wo* gerade gespielt wird, und das Gerät wechseln können.
- Nach einmaliger Anmeldung dauerhaft stumm im Hintergrund — kein erneuter
  Login, kein Dock-Icon, kein Fenster.

## Nicht-Ziele

- Keine Suche, keine Playlist-Verwaltung, kein Browsen. Dafür gibt es Spotify.
- Keine Warteschlangen-Ansicht.
- Kein eigener Abspieler (kein Web Playback SDK) — die App steuert fremde
  Geräte, sie wird nie selbst eins.
- Keine Verteilung an andere Nutzer, kein App Store, keine Notarisierung.
  Die App läuft auf Tims Mac.
- Kein Songtext, keine Visualisierung, keine Statistiken.

## Anti-Ziele

Woran das Projekt scheitert, auch wenn es technisch funktioniert:

- **Die Leiste wird unruhig.** Flackernde, springende oder ständig in der
  Breite wechselnde Elemente in der Menüleiste sind schlimmer als gar kein
  Element. Breite muss stabil und begrenzt bleiben.
- **Die App braucht Pflege.** Wenn der Login alle paar Tage wegläuft oder man
  die App regelmäßig neu starten muss, ist sie wertlos.
- **Sie verbrennt Akku.** Ein Menüleistenhelfer, der dauerhaft CPU oder Netz
  beschäftigt, fliegt wieder runter.
- **Sie lügt.** Angezeigter Zustand, der nicht dem echten entspricht (Play-Icon
  obwohl pausiert), ist schlimmer als ein kurz verzögerter Zustand.

## Rahmenbedingungen

### Spotify Development Mode (Stand Februar/März 2026)

Spotify hat den Development Mode 2026 deutlich beschnitten. Für dieses Projekt
relevant:

- **Premium ist Pflicht.** Vorhanden.
- **Eine Client-ID**, maximal **5 autorisierte Nutzer**. Für den Eigengebrauch
  irrelevant.
- **Der Endpoint-Satz im Dev Mode ist eingeschränkt.** Gestrichen wurden
  Batch-Abrufe, Browse-Endpoints und `GET /users/{id}`. Die Player-Endpoints
  standen in keiner Streichliste, **aber ihre Verfügbarkeit im Dev Mode ist
  nicht dokumentarisch bestätigt.**
- Bibliotheks-Aufrufe wurden auf ein generisches `PUT /me/library` mit Spotify-
  URIs umgestellt (statt `PUT /me/tracks` mit IDs).

> **Das ist das einzige echte Projektrisiko.** Es wird vor dem Bau durch einen
> Wegwerf-Spike ausgeräumt (siehe unten). Sollten die Player-Endpoints im Dev
> Mode nicht erreichbar sein, fällt der gewählte Ansatz komplett — dann wäre
> die lokale AppleScript-Variante der Rückfallplan, allerdings ohne
> Geräteübergreifung und damit ein anderes Produkt.

### Authentifizierung

- **Authorization Code mit PKCE.** Kein Client Secret, nichts Geheimes im
  Binary.
- **Redirect URI:** `http://127.0.0.1:38402/callback` — **fester Port.**
  `localhost` ist seit November 2025 nicht mehr erlaubt, ebenso wenig HTTP auf
  Nicht-Loopback-Adressen.

  Spotifys Dokumentation sagt, eine Loopback-Adresse dürfe *ohne* Port
  registriert werden, damit der Port zur Laufzeit frei wählbar ist. **Das
  Dashboard lehnt diese Form jedoch ab** („This redirect URI is not secure“) —
  am 2026-12-10 selbst gesehen und durch mehrere Fremdberichte bestätigt. Mit
  festem Port wird sie angenommen.

  Daraus folgt: **Die App muss auf genau diesem Port lauschen.** Ist er beim
  Anmelden belegt, schlägt der Login fehl und das muss im Klartext gesagt
  werden statt stillschweigend zu hängen. Der Port ist bewusst hoch und
  ungewöhnlich gewählt, um Kollisionen unwahrscheinlich zu machen.
- **Scopes:** `user-read-playback-state`, `user-modify-playback-state`,
  `user-read-currently-playing`, `user-library-read`, `user-library-modify`.

### Technisch

- macOS 26.6, Xcode 27.2, Swift 6.4 — alles vorhanden.
- Mindest-Zielversion: **macOS 14**. `MenuBarExtra` gibt es seit 13, aber 14
  erlaubt `@Observable` und modernes SwiftUI ohne Rückwärtskompromisse.
- Signierung: lokale Entwicklersignatur. Keine Notarisierung, keine
  Verteilung.

## Betrachtete Ansätze

### A — Natives Xcode-Projekt, SwiftUI `MenuBarExtra` ✅ gewählt

`MenuBarExtra` im `.window`-Stil ist exakt das Muster aus den Mockups:
Leistenelement plus angedocktes Popover. Andockverhalten, Dark Mode, Schließen
bei Klick daneben, Verhalten bei Notch und vollen Leisten — alles
Systemverhalten, das nicht gebaut wird. Dazu der Login über den Standardbrowser
(`NSWorkspace.shared.open`, Rückruf über einen `NWListener` auf festem Port;
`ASWebAuthenticationSession` entfiel, siehe unten), Keychain für das Refresh-Token, `SMAppService` für den Autostart.
Keine Fremdbibliotheken.

*Kosten:* Ein `.xcodeproj` im Repo, dessen Diffs unschön sind.

### B — SPM-Executable mit AppKit `NSStatusItem`

Kein Xcode-Projekt, alles über `swift build`, saubere Git-Historie. Aber
dauerhafte Keychain-Berechtigung und
`SMAppService` setzen beide ein echtes, signiertes App-Bundle voraus. Ein
Build-Skript müsste das Bundle selbst zusammensetzen und signieren — Aufwand,
der nichts zum Ergebnis beiträgt. **Verworfen.**

### C — Tauri oder Electron

Eine Web-View für ein 170 Pixel breites Leistenelement. Electron rund 150 MB
mit trägem Popover; Tauri schlanker, bringt aber eine zweite Sprache ins
Projekt, ohne dafür irgendetwas zu liefern. **Verworfen.**

### Ebenfalls erwogen und verworfen: lokale Spotify-App per AppleScript

Sofortige, verzögerungsfreie Daten ohne jeden Login und ohne Premium-Zwang —
aber nur für Musik, die auf *diesem* Mac läuft. Das widerspricht dem
eigentlichen Zweck. Bleibt als Rückfallplan, falls der Spike die
Player-Endpoints als gesperrt entlarvt.

## Was entschieden wurde

### Menüleiste

Mini-Cover plus Songtitel, kein Interpret.

```
 … ▦ Bohemian Rhapsody    ◉ ☁ 100%  Mi. 10. Dez. 10:42
```

- **Cover:** 16 × 16 px, 3 px Eckenradius, kleinste von Spotify gelieferte
  Bildgröße, im Speicher zwischengespeichert (die letzten ~20 Cover).
- **Titel:** maximal 25 Zeichen, danach `…`. *(Meine Festlegung; der genaue
  Wert ist nach dem ersten Sehen leicht zu justieren.)*
- **Breite:** natürliche Breite mit Deckel, keine feste Breite. *(Meine
  Festlegung.)* Ein fest gepolstertes Element wäre zwar vollkommen ruhig,
  belegt aber dauerhaft den vollen Platz — bei einer gut gefüllten Menüleiste
  der schlechtere Handel. Das Anti-Ziel „Die Leiste wird unruhig“ zielt auf
  Zappeln *während* eines Songs, nicht auf eine einmalige Anpassung beim
  Songwechsel. **Prüfkriterium für den Test:** Die Breite ändert sich
  ausschließlich beim Wechsel des Titels, nie durch Fortschritt, Abfragen
  oder Pausieren, und überschreitet den Deckel nie.
- **Pausiert:** Cover auf 55 % Deckkraft. Sonst keine Änderung.
- **Nichts aktiv:** statt Cover ein monochromes `music.note`-Symbol, kein
  Text. Das Element wird schmal und unauffällig.
- **Nicht angemeldet:** dasselbe Symbol, aber in halber Deckkraft.

### Popover (320 px breit)

```
┌──────────────────────────────────────┐
│ ┌────────┐  Bohemian Rhapsody     ♡  │
│ │        │  Queen                    │
│ │ Cover  │  A Night at the Opera     │
│ └────────┘                           │
│ ━━━━━━━●──────────────────────────── │
│ 2:14                            5:55 │
│                                      │
│    🔀    ⏮    ⏸    ⏭    🔁          │
│                                      │
│ 🔊 ━━━━━━━━━●──────────────  65      │
│ ──────────────────────────────────── │
│ ● Läuft auf  Tims iPhone        ▾  ⋯ │
└──────────────────────────────────────┘
```

- **Kopf:** Cover 88 × 88 px, Titel, Interpret, Album. Rechts ein Herz zum
  Speichern in „Lieblingssongs“ (gefüllt, wenn bereits gespeichert).
- **Fortschritt:** anklick- und ziehbar zum Springen. Zeiten links/rechts.
- **Steuerung:** Shuffle, Zurück, Play/Pause, Vor, Repeat. Play/Pause deutlich
  größer als der Rest.
- **Lautstärke:** Schieberegler für das aktive Gerät, mit Zahlenwert.
- **Gerätezeile:** grüner Punkt und Gerätename, aufklappbar zu einer Liste
  aller verfügbaren Geräte. Auswahl überträgt die Wiedergabe dorthin.
- **⋯-Menü** rechts unten *(meine Ergänzung — ohne das gäbe es keinen Weg,
  die App zu beenden oder sich abzumelden)*: „Bei der Anmeldung starten“
  (Haken), „In Spotify öffnen“, „Abmelden“, „Beenden“.

### Sonderzustände

- **Nichts läuft:** zentriertes Notensymbol, „Gerade läuft nichts“, darunter
  „Zuletzt: *Titel · Interpret*“. Ein Klick darauf setzt die Wiedergabe fort.
- **Kein aktives Gerät** (Spotify nirgends offen): wie oben, zusätzlich der
  Hinweis, dass kein Gerät erreichbar ist. Steuerelemente ausgegraut.
- **Nicht angemeldet:** Schlosssymbol, „Mit Spotify verbinden“, ein grüner
  Knopf „Anmelden“, darunter der Hinweis auf die einmalige Browser-Anmeldung.

### Podcasts und lokale Dateien

*Meine Festlegung.* Beides wird richtig angezeigt, nicht nur abstürzfrei
dekodiert — Podcast-Episoden sind kein Randfall, sondern ein gewöhnlicher
Inhalt eines Spotify-Kontos.

- **Episode:** Leiste zeigt Cover und Episodentitel wie bei einem Song. Im
  Popover steht an Stelle von Interpret und Album der **Name der Show**; die
  dritte Zeile bleibt leer. Das Herz ist deaktiviert und ausgegraut, da
  Episoden nicht in „Lieblingssongs“ wandern.
- **Lokale Datei:** kein Cover (Platzhaltersymbol), keine Spotify-URI, Herz
  deaktiviert. Steuerung funktioniert normal.

Das Datenmodell bildet das als Aufzählungstyp mit zwei Fällen ab, nicht als
Song mit lauter optionalen Feldern.

### Signierung, Installationsort, Autostart

*Meine Festlegung.* Ad-hoc-Signierung scheidet aus: Wechselt die Identität bei
jedem Neubau, verliert die Keychain-Berechtigung ihre Gültigkeit und der Login
wird immer wieder erfragt — direkt gegen das Anti-Ziel „Die App braucht
Pflege“.

- **Signierung:** Xcodes automatische Verwaltung mit einer *stabilen*
  „Apple Development“-Identität. Eine kostenlose Apple-ID genügt; ein
  bezahltes Programm wird nicht gebraucht, weil nichts verteilt wird.
- **Installationsort:** `/Applications`. Aus DerivedData heraus funktioniert
  `SMAppService` nicht verlässlich.
- **Bauen und Installieren:** ein kleines `make install`-Skript (bauen,
  signieren, nach `/Applications` legen, laufende Instanz neu starten).
  Gehört zum Umfang.
- **Keychain:** Zugriff über die Team-ID-Zugriffsgruppe, damit das Token
  einen Neubau überlebt.

## Wie es funktioniert

### Zustand und Abfrage

Eine einzige Quelle der Wahrheit (`PlayerStore`, `@Observable`) hält den
zuletzt bekannten Wiedergabezustand. Gespeist wird sie von `GET /v1/me/player`.

**Abfrageintervalle** *(meine Festlegung, basierend auf Spotifys gleitendem
30-Sekunden-Ratenfenster — selbst das engste Intervall liegt weit darunter)*:

| Situation | Intervall |
|---|---|
| Popover offen | 2 s |
| Popover zu, Wiedergabe läuft | 8 s |
| Popover zu, nichts läuft | 30 s |
| Bildschirm aus oder Mac gesperrt | 60 s |
| Mac im Ruhezustand | ausgesetzt |

Ausgesetzt wird über `NSWorkspace`-Benachrichtigungen zu Sleep und Wake; nach
dem Aufwachen wird sofort einmal abgefragt.

**Bildschirmruhe und Sperrbildschirm zählen mit** *(meine Festlegung)*: Der
häufigere Fall im Akkubetrieb ist nicht der Ruhezustand, sondern ein wacher
Mac mit dunklem oder gesperrtem Bildschirm. Dort alle 8 Sekunden eine Anzeige
zu aktualisieren, die niemand sieht, widerspricht dem Anti-Ziel „Sie verbrennt
Akku“. Der `PollScheduler` verarbeitet deshalb drei Signale: System-Sleep,
Display-Sleep und Bildschirmsperre.

**Der Fortschrittsbalken wird zwischen den Abfragen lokal hochgezählt**, damit
er flüssig läuft und nicht im Takt der Abfragen springt. Jede Antwort
korrigiert ihn.

**Nach jeder Steueraktion** wird die Oberfläche sofort optimistisch
aktualisiert und nach ~400 ms einmal nachgefragt, weil Spotify den neuen
Zustand erst mit kurzer Verzögerung zurückmeldet. Weicht die Antwort ab,
gewinnt die Antwort — siehe Anti-Ziel „Sie lügt“.

### Verwendete Endpoints

| Zweck | Aufruf |
|---|---|
| Zustand lesen | `GET /v1/me/player` |
| Abspielen / Pause | `PUT /v1/me/player/play`, `/pause` |
| Vor / Zurück | `POST /v1/me/player/next`, `/previous` |
| Springen | `PUT /v1/me/player/seek?position_ms=` |
| Lautstärke | `PUT /v1/me/player/volume?volume_percent=` |
| Shuffle / Repeat | `PUT /v1/me/player/shuffle`, `/repeat` |
| Geräte auflisten | `GET /v1/me/player/devices` |
| Gerät wechseln | `PUT /v1/me/player` mit `device_ids` |
| Song speichern | `PUT` / `DELETE /v1/me/library` mit Spotify-URI |

Der Bibliotheks-Aufruf folgt der neuen generischen Form. **Der Spike prüft
auch diesen**, da die Umstellung jung ist.

Alle Abrufe des Wiedergabezustands senden `additional_types=episode` mit,
sonst liefert Spotify für Podcasts nichts Brauchbares.

#### Offene Stelle beim Herz-Symbol

Das Popover zeigt das Herz gefüllt, wenn der Song bereits gespeichert ist —
dafür braucht es einen **Lese**-Pfad. Der klassische Weg,
`GET /me/tracks/contains`, ist ein Batch-Abruf, und Batch-Abrufe stehen auf
der Streichliste des Dev Mode. Ob es einen Ersatz gibt, ist offen.

*Meine Festlegung:* Der Spike prüft das als fünften Schritt. Gibt es keinen
Lese-Pfad, wird aus dem Herz ein **zustandsloser Speichern-Knopf** — einmal
drücken speichert, das Symbol quittiert kurz und kehrt zurück. Ein Herz, das
den Zustand errät, verstößt gegen das Anti-Ziel „Sie lügt“, und ein einzelner
`GET` pro Songwechsel wäre der Preis dafür nicht wert, wenn er überhaupt
möglich ist.

### Fehlerfälle

| Antwort | Reaktion |
|---|---|
| `204 No Content` | Nichts läuft → Zustand „nichts aktiv“ |
| `401` | Token erneuern, Aufruf einmal wiederholen |
| Erneuern scheitert | Zustand „nicht angemeldet“, Token verwerfen |
| `403 Premium required` | Klartexthinweis im Popover, Steuerung aus |
| `404 No active device` | Zustand „kein aktives Gerät“ |
| `429` | `Retry-After` abwarten, Intervall vorübergehend verdoppeln |
| Netzfehler | Letzten Zustand stehen lassen, still weiter abfragen |

Ein Token wird **vorausschauend** erneuert, sobald es in weniger als 60
Sekunden abläuft — nicht erst nach einem `401`.

### Speicherung

Das Refresh-Token liegt in der Keychain (`kSecClassGenericPassword`,
`kSecAttrAccessibleAfterFirstUnlock`). Das kurzlebige Access-Token bleibt im
Arbeitsspeicher. Die Client-ID landet als Klartext in der Info.plist — sie ist
bei PKCE kein Geheimnis.

## Aufbau

```
SpotiMenu.xcodeproj
Sources/
  App/        SpotiMenuApp.swift · MenuBarLabel.swift · PopoverView.swift
              DeviceList.swift · OverflowMenu.swift
  Auth/       AuthService.swift (PKCE) · TokenStore.swift (Keychain)
  Spotify/    SpotifyClient.swift · Endpoints.swift · Models.swift
  Player/     PlayerStore.swift · PollScheduler.swift · ArtworkCache.swift
Tests/
  SpotiMenuTests/   (Swift Testing)
```

`SpotifyClient` sitzt hinter einem Protokoll, damit Tests ohne Netz laufen.

**Arbeitstitel:** SpotiMenu, Bundle-ID `de.brickmakers.spotimenu`. *Meine
Festlegung, trivial änderbar.*

## Tests

Swift Testing. Getestet wird, was Logik ist, nicht was Darstellung ist:

- Dekodierung echter, aufgezeichneter Spotify-Antworten (inklusive Podcast-
  Episoden, lokalen Dateien und fehlenden Covern — alles Fälle, in denen
  Felder fehlen dürfen)
- Token-Erneuerung: vorausschauend, nach `401`, bei Fehlschlag
- Zustandsautomat der Abfrageintervalle
- Titelkürzung und Breitenstabilität
- Optimistische Aktualisierung und Korrektur durch die Serverantwort

Keine Tests gegen die echte API im normalen Lauf.

Testbefehle werden mit `bmtest` vorangestellt, wie in den Projektvorgaben
festgelegt.

## Vorgeschaltet: der Spike

**Vor dem ersten Produktivcode**, ein Wegwerf-Skript (~45 Minuten), das nur
eins beantwortet: *Funktionieren die Player-Endpoints mit einer frischen
Development-Mode-App?*

1. PKCE-Login einmal vollständig durchlaufen.
2. `GET /v1/me/player` abrufen — einmal mit, einmal ohne
   `additional_types=episode`.
3. Ein `PUT /v1/me/player/pause` absetzen.
4. `PUT /v1/me/library` mit einer Track-URI prüfen.
5. Einen **Lese**-Pfad für den Gespeichert-Zustand suchen
   (`GET /me/tracks/contains` und die generische Entsprechung).
6. **Ratenbudget messen:** einige Minuten im Sekundentakt abfragen, bis ein
   `429` kommt, und `Retry-After` protokollieren. *(Meine Ergänzung, ~15
   Minuten.)* Die Intervalle oben sind gegen Spotifys allgemeines
   30-Sekunden-Fenster gerechnet; ob der Dev Mode enger gefasst ist, steht
   nirgends. Fällt das Budget knapp aus, braucht der `PollScheduler`
   adaptives Zurückfahren als Grundmechanik statt nur als Reaktion auf
   `429` — das ist Architektur, nicht Feinschliff, und muss vor der Planung
   geklärt sein.

Der Spike ist Wegwerfcode: keine Tests, keine Fehlerbehandlung, nichts davon
wandert in die App. Sein Ergebnis entscheidet, ob geplant oder umgeplant wird.

**Bei Teilausfall wird nicht eigenmächtig umgeplant.** *(Von Tim entschieden.)*
Der wahrscheinlichste Fall ist, dass Lesen funktioniert und Steuern mit `403`
antwortet. Dann endet der Spike mit einem Bericht, und Tim entscheidet neu —
reine Anzeige-App, Wechsel auf AppleScript, oder etwas Drittes. Kein
Weiterbauen auf halber Erkenntnis.

**Arbeitsteilung:** Tim legt die App im Spotify Developer Dashboard an
(Redirect URI `http://127.0.0.1`, ohne Port) und gibt die Client-ID weiter.
Claude schreibt und startet das Skript; die einmalige Browser-Anmeldung muss
Tim selbst bestätigen. Die Planung beginnt also mit einer kurzen Wartezeit auf
Tim.

## Was offen bleibt

Dem Umsetzenden überlassen:

- Konkrete SF Symbols und Pixelabstände im Popover
- Verhalten beim Ziehen des Fortschrittsbalkens (laufend senden oder erst
  beim Loslassen — Letzteres ist schonender)
- Größe und Verdrängungsstrategie des Cover-Zwischenspeichers
- Wie die Gerätezeile aufklappt (eingebettete Liste oder Menü)
- Ob die Lautstärke bei Geräten ohne Lautstärkeregelung (z. B. manche
  Bluetooth-Boxen) ausgeblendet oder ausgegraut wird

## Korrektur: Login ohne `ASWebAuthenticationSession`

Diese Spezifikation sah ursprünglich `ASWebAuthenticationSession` für den Login vor. Das wurde in Task 5 verworfen: `http://127.0.0.1` hat kein zulässiges `callbackURLScheme`, die Sitzung fing keinen Rückruf ab, bot keine Sitzungsisolation und verlangt einen Presentation Anchor, den eine reine Menüleisten-App nicht hat. Stattdessen öffnet die App den Browser mit `NSWorkspace.shared.open(url)`, und ein `NWListener` auf dem festen Port nimmt den Rückruf entgegen.
