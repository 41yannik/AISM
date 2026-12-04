# Visuelles Abnahmeprotokoll — 2026-07-28

Die übergreifenden Build- und Suitewerte stehen in der
[aktuellen technischen Baseline](current-technical-baseline.md).

## Automatisierter Renderlauf

- Harness: `VisualRenderHarnessTests` mit gesetztem `AISM_RENDER_DIR`
- Ergebnis: 11/11 Tests bestanden, 0 Fehler, 0 Übersprünge
- Artefakte: 24/24 PNG-Dateien erzeugt
- Reproduzierbarkeit: zwei unmittelbar aufeinanderfolgende Renderläufe
  erzeugten für alle 24 Dateien identische SHA-256-Werte.
- Einzelprüfung: alle 24 Dateien in Originalauflösung visuell geöffnet.

Geprüfte Gruppen:

| Gruppe | Artefakte | Ergebnis |
|---|---:|---|
| Signale und Konfidenz | 7 | lesbar; Formkodierung bei „ohne Farbe unterscheiden“ vorhanden |
| Leerzustände | 5 | Texte und Aktionen vollständig sichtbar |
| Headerhinweise | 3 | Normal- und Minimalbreite ohne Überlauf |
| Detail-/Hoverfenster | 3 | aktueller Status steht oben; Langtexte werden kontrolliert mit Ellipse gekürzt |
| Menüleiste, Hell/Dunkel | 2 | festes neutrales Session-Monitor-Symbol, keine Session-Signale |
| Panel und Größenränder | 4 | alle Signale bleiben bei Minimalgröße sichtbar; entrahmte Ebenenwahl passt |

Es wurde in diesen Artefakten kein abgeschnittener Bedientext, kein
unkontrollierter Überlauf und keine ausschließlich farbliche
Statusunterscheidung gefunden.

## Noch offene reale Prüfung

Der Render-Harness ersetzt keine Bedienprüfung. Für das eingefrorene Bundle
bleiben in einem separaten Testkonto offen:

- Livezustände mit einer, mehreren und acht Sessions an Bildschirmkanten;
- Bewegung reduzieren, Transparenz reduzieren, Kontrast erhöhen,
  „ohne Farbe unterscheiden“ sowie Hell/Dunkel jeweils als Systemzustand;
- vollständige VoiceOver-Reihenfolge und Beschriftungen für Statusitem,
  Header, Ebenenwahl, Signale, Quittierung und Leerzustände;
- Tastaturfokus, Aktivierung und Rückkehr über reale Fenster/Spaces.

Deshalb ist der automatisierte Darstellungsnachweis bestanden, das vollständige
visuelle und VoiceOver-Gate aber weiterhin **offen**.
