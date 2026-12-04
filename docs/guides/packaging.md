# Packaging: AISessionMonitor.app

## Bauen

    ./scripts/package-app.sh

Ergebnis: `dist/AISessionMonitor.app`, `dist/AISessionMonitor.zip`,
`dist/AISessionMonitor.zip.sha256`, `dist/AISessionMonitor.build.json` und
`dist/verify-installed-build.sh`. Ohne Release-Credentials ist das Bundle
lokal oder ad hoc signiert und ausschließlich ein CI-/Entwicklungsartefakt.
Bundle-ID, Version, Build und Kanal kommen aus `Resources/Info.plist` plus der
einzigen Releasequelle `config/release.env`.

Gebaut wird mit genau einem Aufruf für alle Zielarchitekturen,
`swift build -c release --arch arm64 --arch x86_64` (Standard; mit
`AISM_BUILD_ARCHES="arm64"` nur für den Host). Executables und
Resource-Bundle kommen aus dem Verzeichnis, das derselbe Aufruf mit
`--show-bin-path` meldet. Das Skript verdrahtet kein `.build`-Layout, denn
swiftbuild (Standard ab Swift 6.4) und das native Buildsystem legen die
Produkte unterschiedlich ab. `lipo -info` prüft danach jede verlangte
Architektur in beiden Executables.

Das Manifest enthält Version, Build, Kanal, Git-Revision, Quellzustand,
Inhalts-Fingerprint, Signaturmodus, Designated Requirement, Architekturen sowie
SHA-256 von ZIP, App- und Relay-Executable. `sourceState` berücksichtigt
uncommitted Dateien unter `Sources`, `Resources`, `scripts`, `config` sowie die
Swift-Manifeste; `.vscode/` bleibt absichtlich lokal. Es gibt genau drei Werte:
`clean`, `dirty` und `unknown`. `unknown` bedeutet, dass Git die Herkunft nicht
belegen konnte, und ist schwächer als `dirty`. Developer-ID- und
Notarisierungsbuilds verlangen deshalb `clean`; lokale Testpakete dürfen
`dirty` oder `unknown` sein und werden entsprechend gewarnt.

`sourceFingerprint` ist der SHA-256 über den Inhalt aller von Git erfassten
Dateien in den paket-relevanten Pfaden, berechnet durch
`scripts/package-fingerprint.sh`. Er unterscheidet insbesondere verschiedene
Änderungen an getrackten Dateien desselben Commits. Kann ein als `clean`
klassifizierter Baum keinen solchen Fingerprint liefern, bricht die Paketierung
ab. Der Fingerprint ist eine quellseitige Herkunftsangabe; der ausgelieferte
Standalone-Verifier kann ihn ohne Checkout nicht neu berechnen.

Für CI und Testläufe setzt `AISM_VERIFICATION_RUN=1` den Paketierweg explizit
auf Ad-hoc-Signatur. Eine Signaturidentität oder ein Notarisierungsprofil aus
der Umgebung wird verworfen, bevor der Releasepfad ausgewählt wird. Der
Schalter entzieht nur Rechte; der normale Releasepfad läuft ohne ihn.

Die Herkunftsgates und ihre Fehlermodi sind ausführbar belegt:

    ./scripts/test-source-state.sh
    ./scripts/test-package-app-dirty-guard.sh

### Artefakt gegen das Manifest prüfen

Vor jedem Abnahmelauf muss die installierte oder kopierte App gegen das
Manifest geprüft werden:

    ./scripts/verify-installed-build.sh \
      /Applications/AISessionMonitor.app \
      dist/AISessionMonitor.build.json

Der Verifier liest und prüft genau elf Manifestfelder: `version`, `build`,
`releaseChannel`, `sourceRevision`, `sourceState`, `executableSHA256`,
`relayExecutableSHA256`, das bei vorhandenem ZIP erforderliche `zipSHA256`,
`signingMode`, `designatedRequirement` und das strukturierte Array
`architectures`. Daraus werden Signaturgültigkeit, Bundle-Metadaten, beide
Executable-Hashes, reale Architekturen, tatsächlicher Signaturmodus und das
Designated Requirement geprüft. Fehlt eines der in diesem Lauf gelesenen
Felder, endet die Prüfung mit dem Feldnamen. `sourceFingerprint` gehört nicht
zu diesen elf Feldern: Ohne Quellcheckout ist seine Behauptung nicht unabhängig
prüfbar.

Liegt `AISessionMonitor.zip` neben dem Manifest, wird auch dessen Hash geprüft
und der Lauf endet mit der uneingeschränkten `OK:`-Zeile. Fehlt das ZIP, kann
die Prüfung weiterhin erfolgreich sein, kennzeichnet das Ergebnis aber als
teilweise geprüft und nennt die ausgelassene ZIP-Prüfung.

### Standalone-Prüfung ohne Checkout

Der mitgelieferte `dist/verify-installed-build.sh` löst ohne Argumente genau
`AISessionMonitor.app` und `AISessionMonitor.build.json` aus seinem eigenen
Verzeichnis auf:

    cd dist
    ./verify-installed-build.sh

Ist dort nur App oder Manifest vorhanden, bricht er ab und weicht nicht auf
`/Applications` oder ein anderes `dist/` aus. Die explizite Zwei-Argument-Form
bleibt für installierte oder kopierte Bundles verfügbar. Die Manipulations-,
Standalone- und echtes-ZIP-Fälle deckt dieser Harness ab:

    ./scripts/test-verify-installed-build.sh

## Aktuelle Entwicklungs-App neu bauen und eindeutig starten

Der normale Entwicklungsablauf ist:

    ./scripts/rebuild-and-relaunch-app.sh

Das Skript akzeptiert nur einen eingecheckten paket-relevanten Quellstand. Es
baut und verifiziert das Universal-Bundle zuerst vollständig unter
`dist/.staging`, beendet erst danach laufende AISessionMonitor-App-Instanzen
geordnet per `SIGTERM`, wartet auf Flush und Lockfreigabe und übernimmt App,
ZIP, Prüfsumme, Manifest und Standalone-Verifier gemeinsam nach `dist/`. Ein
Paketierfehler lässt die laufende App dadurch unangetastet. Vor dem Beenden
prüft das gestagte Executable mit `state-compatibility` rein lesend, ob es die
live `state.json` sicher öffnen kann. Ein neueres Schema sowie ein nicht
beweisbar lesbarer State blockieren den Wechsel vor jedem Prozessstopp und
vor jedem Rename. Danach startet
exakt `dist/AISessionMonitor.app`; genau eine GUI-Instanz und ein erfolgreicher
Socket-Selbsttest müssen nachweisbar sein.

Der isolierte Swap-Test arbeitet ausschließlich mit Wegwerf-Fixtures und prüft
auch unvollständiges Staging sowie relative `--swap-only`-Pfade:

    ./scripts/test-rebuild-relaunch-swap.sh

Ein `aism serve`, das ausdrücklich den produktiven Socket hält, wird ebenfalls
geordnet beendet. Fremde Socket-Eigentümer werden nie geraten oder beendet;
das Skript bricht dann mit PID und einer konkreten Diagnose ab. Es verwendet
kein `SIGKILL`.

`package-app.sh` verweigert das Überschreiben seines Ausgabebundles, solange
dessen Executable läuft. Dadurch kann kein alter Prozess unter einem neu
erzeugten Bundle-Pfad weiterlaufen. Ein einfacher zweiter App-Start bleibt
zusätzlich durch den State-/Socket-Lock geschützt, ersetzt aber absichtlich
keine Version; für einen Versionswechsel ist deshalb das Relaunch-Skript
maßgeblich.

### Bedienungshilfen bei Entwicklungs-Builds

macOS speichert die Bedienungshilfen-Freigabe gegen das Designated Requirement
des Bundles. Eine Ad-hoc-Signatur besitzt keine stabile Identität, ihr
Requirement ist deshalb der konkrete CodeDirectory-Hash: Nach jedem Neubau
sieht der Schalter in den Systemeinstellungen noch aktiv aus, während
`AXIsProcessTrusted()` für das neue Bundle korrekt `false` liefert. Wer den
Fenstersprung entwickelt, verliert die Freigabe damit bei jedem Build.

Einmalig eine lokale Signaturidentität anlegen:

    ./scripts/create-local-signing-identity.sh

Das Skript erzeugt ein selbstsigniertes Codesigning-Zertifikat
(„AISM Local Signing"), legt es in den Anmeldeschlüsselbund und fragt dabei
einmal nach dem Anmeldepasswort. Schlüsselmaterial liegt nur in einem
temporären Verzeichnis und wird beim Beenden gelöscht. Das Skript ist
idempotent.

`./scripts/package-app.sh` findet die Identität danach von selbst. Der
entscheidende Beleg steht in seiner Ausgabe:

    ==> designated requirement
    designated => identifier "de.yannik.AISessionMonitor" and certificate leaf = H"…"

`certificate leaf` bleibt über Neubauten gleich, die Freigabe überlebt sie
also. Steht dort stattdessen `cdhash`, wurde ad-hoc signiert und die Freigabe
gilt nur für genau diesen Build.

Nach dem Wechsel der Signatur einmal aufräumen und neu erteilen:

    tccutil reset Accessibility de.yannik.AISessionMonitor

Danach in den Systemeinstellungen alle verbliebenen AISessionMonitor-Zeilen
entfernen (pfadgebundene Altlasten überleben `tccutil`), das Bundle nach
`/Applications` kopieren, starten und die Freigabe einmal erteilen.

Grenzen der lokalen Identität:

- Nur für die Entwicklung. Ein selbstsigniertes Bundle lässt sich nicht
  notarisieren und darf nicht verteilt werden; dafür bleibt Developer ID.
- Wird das Zertifikat gelöscht oder neu erzeugt, ändert sich das Requirement
  und die Freigabe muss einmal neu erteilt werden.
- `AISM_SIGNING_IDENTITY="-"` erzwingt weiterhin Ad-hoc; CI baut so.

Ein manueller AX-Override in der App ist absichtlich ausgeschlossen; die
macOS-Systemprüfung bleibt maßgeblich. Die Diagnose der App zeigt unter
„Signatur", welcher Fall gerade vorliegt.

Das App-Icon (`AppIcon.icns`) wird beim Packen von `scripts/generate-icon.sh`
aus `Stilbook/AISM-App-Icon.png` gebaut; das `.icns` ist nicht eingecheckt,
die Quellgrafik schon. Sie ist eine vom Betreiber selbst erstellte
Rastergrafik (betreibereigenes Markenasset, bestätigt 2026-10-05; siehe
[Abhängigkeits- und Markeninventar](../release/dependency-and-brand-inventory.md)).
Das Menüleisten-Glyph ist keine Bilddatei: `SessionMonitorIconRenderer.swift`
zeichnet den Monitor mit drei Punkten im Code als Template-Vektor (20 x 15 pt,
Kontur 1,5 pt), damit er bei 2x und 3x so scharf ist wie die SF Symbols
daneben. Es gibt dafür keine Bilddatei und kein Generator-Skript.
Das Statusleisten-Element hat variable Länge und
nimmt das Glyph in voller Breite auf; der Button skaliert es höchstens
proportional herunter (`StatusItemController.swift`).

## Hooks auf das Bundle zeigen lassen

    dist/AISessionMonitor.app/Contents/MacOS/AISessionMonitor install-hooks

Der Relay-Command leitet sich aus dem Aufrufpfad ab; nach der Installation
zeigen die Hooks also auf das Bundle. Zieht das Bundle später um, meldet die
App "Integration zeigt auf anderen Pfad" mit Reparatur-Button.

## Smoke-Checkliste (pro Release)

1. `./scripts/rebuild-and-relaunch-app.sh`: genau eine Instanz startet,
   Status-Item erscheint, kein Dock-Icon.
2. `install-hooks` (Befehl oben): `~/.claude/settings.json` enthält den
   Bundle-Pfad.
3. Eine Claude-Code-Session starten: Session erscheint im Panel; Stop ohne
   Fokus -> Zeile unseen; Klick auf die Zeile -> gesehen.
4. Einstellungen: Login-Start aktivieren (einmalig; Status "aktiv" oder
   "wartet auf Genehmigung" + Deep-Link), Hotkey rebinden, wirkt sofort.
5. Diagnose: "Aktualisieren" füllt die Gesundheit-Sektion.
6. Einstellungen und Diagnose zeigen dieselbe Revision und denselben
   Quellzustand wie das Manifest.
7. App beenden, erneut starten: recovery-stale Zustand sichtbar, kein
   Doppel-Start (zweite Instanz beendet sich mit Hinweis).

## Developer ID / Notarisierung

Credentials bleiben außerhalb des Repositories. Einmalig ein Keychainprofil
mit `xcrun notarytool store-credentials` anlegen, dann im geschützten
Releasekontext ausführen:

    AISM_SIGNING_IDENTITY="Developer ID Application: …" \
    AISM_NOTARY_PROFILE="aism" \
    ./scripts/package-app.sh

Der Pfad signiert von innen nach außen (Relay und weitere Executables,
Resource-Bundle, dann die App) mit Hardened Runtime und Timestamp, speichert
das Notary-JSON, stapelt/validiert das Ticket, führt Gatekeeper aus, baut das
ZIP neu und schreibt dessen SHA-256. `--developer-id "…"` und `--adhoc` sind
die Argumentform derselben Umschaltung. Ohne beide erfolgreichen externen
Gates darf das Artefakt nicht veröffentlicht werden.

Das herunterladbare Disk-Image für v0.1 baut `scripts/make-dmg.sh` auf diesem
Pfad auf; Signaturmodi, Notarisierung des Images und das Gatekeeper-Verhalten
ad-hoc signierter Images stehen in
[docs/release/distribution.md](../release/distribution.md).
