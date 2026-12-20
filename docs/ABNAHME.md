# Abnahme: manuelle Prüfliste

Alles hier lässt sich im Worktree nicht prüfen (keine Zugangsdaten, keine Installation unter `/Applications`, keine echte Hardware). Die Liste ist nach Wichtigkeit geordnet.

## 1. Wartungsfreiheit (das zentrale Versprechen)

- [ ] Autostart über das ⋯-Menü einschalten, aus macOS abmelden, wieder anmelden: Die App startet **und fragt nicht erneut nach dem Spotify-Login.**
- [ ] Variante: neu bauen und erneut `make install`: Wieder **keine** neue Login-Aufforderung. (Dafür existiert die stabile Signaturidentität in `Config/Local.xcconfig`.)

## 2. Menüleistenelement

- [ ] Erscheint das Element überhaupt? Zeigt es Cover plus Titel, während auf dem Handy Musik läuft? (Ob ein `HStack` aus `Image` und `Text` im `MenuBarExtra`-Label rendert und ob `.task(id:)` dort läuft, war hier nicht prüfbar.)
- [ ] Ein pausierter Titel dimmt das Cover (das Element verschwindet nicht).
- [ ] Die Breite bleibt stabil: kein Zappeln durch Fortschritt oder Polling, nur beim Titelwechsel.

## 3. Popover

- [ ] Erkennt die App das offene Popover? (Erkennung über `viewDidMoveToWindow` plus Sichtbarkeit und Verdeckung.) Beim Öffnen müssen sofort frische Daten erscheinen. Falls die Erkennung scheitert, ist das Symptom definiert: langsameres Polling und veraltete Daten beim Öffnen, kein Absturz.
- [ ] Wiedergabe auf ein anderes Gerät umschalten funktioniert.
- [ ] „Zuletzt: …" setzt die Wiedergabe fort. (Ob Spotify ohne Kontext-URI fortsetzt, ist unbekannt. Passiert nichts, muss der Fehler jetzt in der Fehlerzeile der Steuerung sichtbar sein.)
- [ ] Ein Bluetooth-Lautsprecher ohne Lautstärkeregelung graut den Regler aus.
- [ ] Eine Podcast-Episode zeigt den Namen der Sendung statt Interpret/Album, und das Herz ist deaktiviert.

## 4. Laufzeitverhalten

- [ ] Der Energieverbrauch in der Aktivitätsanzeige ist über einige Stunden unauffällig.
- [ ] Nur eine Instanz pollt. (`@State private var model = AppModel.production()` könnte im Prinzip mehrfach ausgewertet werden.)
