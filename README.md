# SpotiMenu

Eine kleine macOS-Menüleisten-App, die zeigt, welcher Song gerade läuft — auch wenn er auf dem Handy, den Kopfhörern oder der Box im Büro spielt. Ein Klick öffnet eine kompakte Steuerung.

<!-- VIDEO -->
https://github.com/user-attachments/assets/4fe5a558-32f7-4446-809f-570e14ad42b9

*20 Sekunden. Falls der Player nicht lädt: [Datei im Repo](docs/media/spotimenu-demo.mp4).*
<!-- /VIDEO -->

```
 … ▦ Nein                        ◉ ☁ 100%  Mi. 10. Dez. 13:52
```

```
┌──────────────────────────────────────┐
│ ┌────────┐  Nein                  ♥  │
│ │        │  Bonez MC, RAF Camora     │
│ │ Cover  │  Palmen aus Plastik 2     │
│ └────────┘                           │
│ ━━━━━━━●──────────────────────────── │
│ 0:24                            3:14 │
│                                      │
│    🔀    ⏮    ⏸    ⏭    🔁          │
│                                      │
│ 🔊 ━━━━━━━━━●──────────────  65      │
│ ──────────────────────────────────── │
│ ● Läuft auf  Tims iPhone        ▾  ⋯ │
└──────────────────────────────────────┘
```

## Warum

Die Musik läuft meist auf dem Handy, während am Mac gearbeitet wird — und der Mac zeigt davon nichts. SpotiMenu schließt diese Lücke. Die Anzeige ist der Kern, die Steuerung die Zugabe.

Das ist auch der Grund für die Spotify Web API statt der lokalen Spotify-App: Nur so sieht und steuert man Geräte, die *nicht* dieser Mac sind.

## Was die App kann

**In der Menüleiste**
- Albumcover (16 px) und Songtitel, auf 25 Zeichen begrenzt — die Breite springt nur beim Titelwechsel, nie durch Fortschritt oder Pausieren
- Pausiert wird das Cover abgeblendet statt die Anzeige zu verändern
- Läuft nichts, schrumpft das Element auf ein schlichtes Notensymbol

**Im Popover**
- Cover, Titel, Interpret und Album; bei Podcasts der Name der Show
- Fortschrittsbalken zum Springen — gesendet wird erst beim Loslassen
- Shuffle, Zurück, Play/Pause, Vor, Repeat
- Lautstärke für das aktive Gerät; bei Geräten ohne Lautstärkeregelung ausgegraut statt wirkungslos
- Herz zum Speichern in „Lieblingssongs"; bei Podcasts und lokalen Dateien deaktiviert
- Gerätezeile: wo gerade gespielt wird, aufklappbar zum Umschalten
- ⋯-Menü: Autostart, In Spotify öffnen, Abmelden, Beenden

**Unsichtbar, aber entscheidend**
- Einmal anmelden, dann angemeldet bleiben — über Neustarts und Neubauten hinweg
- Abfragetakt richtet sich danach, ob jemand hinsieht: 2 s bei offenem Popover, 8 s bei laufender Musik, 30 s im Leerlauf, 60 s bei dunklem oder gesperrtem Bildschirm, ausgesetzt im Ruhezustand
- Fortschritt wird zwischen den Abfragen lokal hochgezählt, damit der Balken flüssig läuft
- Steueraktionen wirken sofort, werden aber gegen die Serverantwort abgeglichen — bei Widerspruch gewinnt der Server
- Ein Netzfehler lässt den letzten bekannten Zustand stehen, statt auf „nichts läuft" zu springen

## Voraussetzungen

- macOS 14 oder neuer
- **Spotify Premium** — die Steuerung über die Web API setzt es voraus (Anzeige allein ginge auch ohne)
- Eine eigene App im Spotify Developer Dashboard (kostenlos, zwei Minuten)
- Xcode 15+ und eine Apple-Entwickler-Identität zum Signieren (eine kostenlose Apple-ID genügt)

## Loslegen

Siehe **[Installationsanleitung](docs/INSTALL.md)**. Kurzfassung:

```bash
cp .env.example .env                              # Client ID eintragen
cp Config/Local.xcconfig.example Config/Local.xcconfig   # Team-ID eintragen
make install
```

Danach auf das Notensymbol in der Menüleiste klicken und einmal bei Spotify anmelden.

## Wie es gebaut ist

Nativ, ohne Fremdbibliotheken — nur Apple-Frameworks.

```
Sources/
  App/      SpotiMenuApp · AppModel · MenuBarLabel · PopoverView
            NowPlayingHeader · TransportControls · DeviceList · OverflowMenu
            LoginFlow · LaunchAtLogin
  Auth/     AuthService (PKCE) · TokenStore (Keychain)
  Spotify/  SpotifyClient · Endpoints · Models · SpotifyError
  Player/   PlayerStore · PollScheduler · ArtworkCache
```

- **`PlayerStore`** ist die einzige Quelle der Wahrheit, die die Oberfläche beobachtet.
- **`PollScheduler`** entscheidet allein, *wann* gefragt wird — als reine Funktion über Popover-Zustand und Energiesignale, deshalb ohne Zeitgeber testbar.
- **`SpotifyClient`** sitzt hinter einem Protokoll, **`AuthService`** ebenfalls. Alle Tests laufen ohne Netz.
- Die Anmeldung läuft über Authorization Code mit PKCE. Es gibt kein Client Secret; die Client ID ist kein Geheimnis und liegt im Klartext in der Info.plist.

## Entwicklung

Das Xcode-Projekt wird aus `project.yml` erzeugt:

```bash
xcodegen generate          # nach dem Hinzufügen von Dateien
bmtest xcodebuild test -scheme SpotiMenu -destination 'platform=macOS'
```

`bmtest` meldet den Lauf an die Statusanzeige. Ohne diesen Wrapper geht es auch, dann fehlt nur die Meldung.

Entwurf und Umsetzungsplan liegen unter `docs/superpowers/`.

## Bekannte Grenzen

- Spotifys **Development Mode** erlaubt maximal 5 autorisierte Nutzer pro Client-ID und setzt Premium voraus.
- Die Redirect-URI muss einen **festen Port** haben (`http://127.0.0.1:38402/callback`). Spotifys Doku behauptet, eine portlose Loopback-Adresse sei erlaubt — das Dashboard lehnt sie ab.
- Kein Suchen, keine Playlist-Verwaltung, keine Warteschlange. Dafür gibt es Spotify.
