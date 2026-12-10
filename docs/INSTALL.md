# Installation

Von null auf laufende App in etwa zehn Minuten. Die meiste Zeit geht für die Spotify-App im Dashboard drauf.

## Voraussetzungen

- macOS 14 oder neuer
- **Spotify Premium** — ohne Premium lehnt Spotify die Steuerbefehle ab
- Xcode 15+ (für `xcodebuild`)
- Eine Apple-Entwickler-Identität. Eine kostenlose Apple-ID genügt; ein bezahltes Programm wird nicht gebraucht, weil nichts verteilt wird.
- Optional: [xcodegen](https://github.com/yonaskolb/XcodeGen), nur zum Ändern der Projektstruktur. Zum Bauen reicht das mitgelieferte `SpotiMenu.xcodeproj`.

---

## Schritt 1: Spotify-App anlegen

1. [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard) öffnen, mit dem Premium-Konto anmelden.
2. **Create app**.
3. Ausfüllen:
   - **App name:** `SpotiMenu`
   - **App description:** beliebig
   - **Redirect URI:** `http://127.0.0.1:38402/callback` — eintippen und auf **Add** klicken, sonst wird der Wert nicht übernommen.
   - **Which API/SDKs:** nur **Web API** ankreuzen.
4. Bedingungen bestätigen, **Save**.
5. Auf der App-Seite **Settings** öffnen. Oben steht die **Client ID**.

> **Warum ein fester Port?**
> Spotifys Dokumentation sagt, eine Loopback-Adresse dürfe *ohne* Port registriert werden, damit die App zur Laufzeit einen freien Port wählen kann. **Das Dashboard lehnt diese Form ab** („This redirect URI is not secure"). Mit festem Port wird sie angenommen — deshalb lauscht die App auf genau `38402`. Ist der Port belegt, sagt die App das im Klartext, statt stumm zu hängen.

Das **Client Secret** wird nicht gebraucht. Die App nutzt Authorization Code mit PKCE; dort gibt es keines. Ein Secret in einer App auf dem eigenen Rechner wäre ohnehin keins.

---

## Schritt 2: Client ID hinterlegen

```bash
cd <Projektverzeichnis>
cp .env.example .env
```

Dann in `.env` die ID eintragen:

```
SPOTIFY_CLIENT_ID=deine_client_id_hier
SPOTIFY_REDIRECT_URI=http://127.0.0.1:38402/callback
```

`.env` ist von Git ausgenommen.

---

## Schritt 3: Signatur-Team hinterlegen

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Die eigene **Team-ID** herausfinden:

```bash
security find-certificate -a -c "Apple Development" -p \
  | openssl x509 -noout -subject
```

Ausgabe lesen:

```
CN=Apple Development: du@example.com (Z55AVKHZH2), OU=N435RXTV6V, O=Dein Name, C=US
                                      ^^^^^^^^^^        ^^^^^^^^^^
                                      NICHT die Team-ID  ← das ist sie
```

> **Achtung, häufiger Irrtum:** Die Zahl in Klammern hinter dem Namen ist **nicht** die Team-ID — sie gehört zum Zertifikatsnamen. Die Team-ID steht im Feld **`OU`**. Wer mehrere Zertifikate hat (Arbeitgeber, Kunden, privat), wählt hier leicht das falsche Team. Die Spalte `O=` verrät, zu wem es gehört.

Für ein privates Werkzeug nimmt man ein Zertifikat, bei dem unter `O=` der eigene Name steht, nicht eine Firma. Firmenzertifikate laufen ab oder werden widerrufen — dann bricht die Signatur, und mit ihr der Keychain-Zugriff auf die gespeicherte Anmeldung.

Die gefundene ID eintragen:

```
DEVELOPMENT_TEAM = N435RXTV6V
```

`Config/Local.xcconfig` ist ebenfalls von Git ausgenommen.

---

## Schritt 4: Bauen und installieren

```bash
make install
```

Das baut die Release-Konfiguration, beendet eine laufende Instanz, kopiert die App nach `/Applications` und startet sie.

Fehlt `.env` oder `Config/Local.xcconfig`, bricht der Befehl mit einer Klartextmeldung ab, statt eine kaputte App zu bauen.

---

## Schritt 5: Einmal anmelden

1. Auf das Notensymbol in der Menüleiste klicken.
2. **Anmelden** drücken — der Browser öffnet sich mit der Spotify-Zustimmungsseite.
3. Zustimmen. Der Browser zeigt „Geschafft", das Fenster kann zu.
4. Musik starten, egal auf welchem Gerät. Innerhalb weniger Sekunden erscheinen Titel und Cover oben.

Das Refresh-Token liegt danach in der Keychain. Beim nächsten Start ist die App bereits angemeldet.

---

## Schritt 6: Autostart (empfohlen)

Im Popover unten rechts auf **⋯** → **Bei der Anmeldung starten**.

Fragt macOS nach einer Bestätigung, führt derselbe Menüpunkt in die Systemeinstellungen.

---

## Wenn etwas klemmt

**Kein Symbol in der Menüleiste.**
Läuft die App? `pgrep -x SpotiMenu`. Ist die Leiste voll, blendet macOS Elemente aus — mit gedrückter Cmd-Taste lassen sich Symbole verschieben.

**„Port 38402 ist belegt."**
Ein anderer Prozess hält den Port. `lsof -nP -iTCP:38402` zeigt welcher. Beenden und erneut anmelden.

**Der Browser öffnet sich nicht.**
Die App meldet das inzwischen selbst. Notfalls im Popover auf **Abbrechen** und erneut versuchen.

**„Premium erforderlich."**
Die Wiedergabesteuerung (Play/Pause, Titelwechsel, Lautstärke, Gerätewechsel) über die Web API setzt Premium voraus; ohne bleiben diese Knöpfe ausgegraut. Die Anzeige funktioniert weiter, und das Herz (Speichern unter „Lieblingssongs“) braucht kein Premium.

**„Kein Gerät erreichbar."**
Spotify kennt gerade kein aktives Gerät. Auf irgendeinem Gerät kurz etwas abspielen, dann erscheint es in der Geräteliste.

**Nach jedem Neubau erneute Anmeldung.**
Dann ist die Signatur nicht stabil. Prüfen, ob `Config/Local.xcconfig` existiert und eine echte Team-ID enthält — bei wechselnder Identität verliert die Keychain ihre Berechtigung.

**Tests schlagen fehl oder hängen.**

```bash
bmtest xcodebuild test -scheme SpotiMenu -destination 'platform=macOS'
```

Die Tests laufen gegen einen eigenen Keychain-Eintrag (`…​.testhost`), fassen also die echte Anmeldung nicht an.

---

## Deinstallieren

```bash
pkill -x SpotiMenu
rm -rf /Applications/SpotiMenu.app
security delete-generic-password -s de.brickmakers.spotimenu   # gespeicherte Anmeldung
```

Autostart vorher über **⋯ → Bei der Anmeldung starten** ausschalten, sonst bleibt ein toter Eintrag in den Systemeinstellungen zurück.
