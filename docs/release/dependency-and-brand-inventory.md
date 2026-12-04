# Abhängigkeits-, Lizenz- und Markeninventar

**Stand:** 2026-08-11, App-Icon aktualisiert 2026-10-05, Lizenz aktualisiert 2026-12-04

## Codeabhängigkeiten

`Package.swift` enthält keine externen Swift-Pakete. Verwendet werden ausschließlich Apple-Systemframeworks bzw. Standardbibliotheken, darunter Foundation, AppKit, SwiftUI, ApplicationServices, Combine, Carbon, CoreGraphics und Darwin/libproc-Schnittstellen.

## App-Icon und Menüleisten-Glyph

Quelle des App-Icons und des Monitor-Motivs ist `Stilbook/AISM-App-Icon.png`, eine Rastergrafik,
die der Betreiber selbst erstellt hat (betreibereigenes Markenasset, vom
Betreiber am 2026-10-05 bestätigt). Sie liegt seit Commit `33778a4`
(2026-10-03) im Repository.

- `scripts/generate-icon.sh` baut daraus beim Packen `AppIcon.icns`
  (`scripts/package-app.sh` ruft es auf); das `.icns` selbst ist nicht
  eingecheckt.
- Das Menüleisten-Glyph zeichnet `SessionMonitorIconRenderer.swift` im Code
  nach dem Monitor-Motiv derselben Grafik. Es gibt dafür keine Bilddatei
  und kein Generator-Skript.

Außer diesen betreibereigenen Bildern werden derzeit keine fremden Fonts,
Bilder, Audio-/Videodateien oder gebündelten Binärbibliotheken ausgeliefert.

## Markenschriften

Athelas + Vanguard ist die verbindliche Markenschriftkombination. Die Entscheidung
und Rollenverteilung stehen im Brand Bookmark und in
`docs/design/typography.md`. Derzeit wird keine der beiden Familien mit der App
ausgeliefert:

- Athelas ist auf dem Entwicklungs-Mac als Apple-Zusatzschrift vorhanden, aber
  nicht als Repository- oder App-Ressource lizenziert.
- Vanguard liegt weder als freigegebene Fontdatei noch mit dokumentierten
  Einbettungsrechten vor.

Damit ist die native Font-Umstellung ein offenes Lizenz- und Packaging-Gate.
Keine ähnliche Schrift darf als stiller Ersatz unter dem Namen Vanguard
ausgeliefert werden. Vor einer Einbettung müssen Rechteumfang, Originaldateien,
PostScript-Namen, Bundle-Registrierung und visuelle UI-Regressionen geprüft und
dieses Inventar aktualisiert werden.

Das vorhandene PDF `Stilbook/AI Session Monitor — Every AI session. One view..pdf`
ist ein historischer Export und bettet unter anderem Space Grotesk, IBM Plex
Sans und JetBrains Mono ein. Es ist ab Brand Bookmark 4.0 keine gültige
Typografiereferenz. Eine Neuausgabe benötigt die editierbare Quelle sowie beide
lizenzierten Markenfamilien; das eingebettete Bestands-PDF wird nicht
nachträglich manipuliert.

## Produktnamen im Funktionskontext

- Claude Code: Quelle des lokalen Hookvertrags
- Cursor: optional unterstützter Fensterhost
- Terminal/macOS/Apple: Plattform und Systemhost

Diese Namen werden beschreibend für Kompatibilität verwendet. Eine formelle Marken-/Nutzungsprüfung und freigegebene Attributionsformulierung sind vor öffentlichem Release offen.

## Lizenzstatus

Das Repository steht seit dem 2026-12-04 unter der MIT-Lizenz (`LICENSE`, siehe [oss-release-decision-2026-12-04.md](oss-release-decision-2026-12-04.md)). Fremdcode gibt es nicht; die PR-Prüfung `Dependencies` lehnt jede Swift-Abhängigkeit ab.
