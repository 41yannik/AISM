# Last, Indexierung, Queries und Caching

Was hier steht, stammt aus dem Load-Lab (`aism-load-lab`), nicht aus einer
Schätzung. Jede Zahl ist reproduzierbar:

```bash
swift run -c release aism-load-lab --disk --output .build/aism-load-lab
swift run -c release aism-load-lab --cache-ab      # Cache-A/B
swift run -c release aism-load-lab --encode-ab     # Encoder-A/B
```

Referenzmaschine: Apple M2, 8 GB, macOS 26.5, Release-Build.

## Der größte Fund war nicht im Datenpfad

Alles unten Gemessene betrifft Store, Reducer und Projektion. Die laufende App
hat davon fast nichts gemerkt, denn ihre Zeit ging woanders hin: **47 Minuten
CPU in 110 Minuten Laufzeit**, also knapp ein halber Kern, dauerhaft, ohne
jede Aktivität. Ein `sample` des Prozesses zeigte reines SwiftUI-Layout und
keine einzige Domänenfunktion.

Reproduziert und zweimal einzeln behoben (CPU je 20 s, Panel offen):

| Zustand | Anteil Kern |
|---|---:|
| vorher, Panel offen oder versteckt | **48 %** |
| ohne Größenableitung im Hosting-View | 7 % |
| zusätzlich Halo als komponierter Kreis, Panel offen | 6,6–9,0 % |
| zusätzlich ohne Datei-I/O im Sekundentakt, **Panel zu** | **0,4–0,6 %** |

Der Normalzustand einer Menübalken-App ist „Panel zu": dort sind es jetzt
0,4 bis 0,6 % statt 48 %. Bei geöffnetem Panel bleiben 7 bis 9 %, und das ist
tatsächliche Arbeit: SwiftUI zeichnet eine animierte Ansicht mit der
Bildwiederholrate. Die Pulsperioden liegen zwischen 0,7 und 2,2 Sekunden, eine
begrenzte Bildrate wäre optisch nicht unterscheidbar; SwiftUI bietet dafür auf
macOS keine Schnittstelle, deshalb steht das offen.

**Ursache 1.** Der `NSHostingView` des Panels leitete Auto-Layout-Constraints
aus dem SwiftUI-Inhalt ab. Jeder Layout-Durchlauf fragte damit den gesamten
View-Graph erneut nach seiner Mindestgröße. Die Panelgröße stammt aber aus
`HorizontalPanelLayout` und dem gespeicherten Rahmen, nie aus dem Inhalt: die
Arbeit war vollständig überflüssig. `sizingOptions = []`.

**Ursache 2a.** `recomputeProviderIntegrations` las bei **jedem**
Sekundentakt vier Provider-Konfigurationsdateien vom Dateisystem, 76 % der
Kosten des Timers, für Werte, die sich nur ändern, wenn der Nutzer etwas
installiert oder repariert. Jetzt 30 Sekunden zwischengespeichert, mit
sofortiger Neulesung an genau diesen Stellen. Die Sessionzähler daneben
bleiben bei jedem Aufruf frisch, das Panel zeigt also nie eine veraltete Zahl.
Bemerkenswert daran: `HealthInputs` verbietet genau das im eigenen
Kommentar („must never run on the 1 s panel timer"), und dieselbe Art Zugriff
saß unbemerkt in `DiagnosticsInputs`.

**Ursache 2b.** Der weite Schein der Signale war ein Schatten, dessen **Radius**
atmete. Ein Schattenradius kann nicht vom Compositor animiert werden, jedes
Bild rastert den Weichzeichner neu. Als weichgezeichneter Kreis gezeichnet,
dessen Skalierung und Deckkraft atmen, wird einmal gerastert und der Rest
läuft im Compositor. Ruhezustand unverändert (gegen das Bild-Harness geprüft),
Rhythmus erhalten.

**Nachtrag.** Das gerasterte Bitmap hatte eine sichtbare Folge: die
Puls-Animation vergrößerte es, und seine rechteckige Kante erschien als
viereckiges Schimmern um jedes pulsierende Signal. Der Schein ist jetzt ein
komponierter Radialgradient (`CAGradientLayer`), dessen **Deckkraft** atmet;
kein Schatten auf der animierten Ebene, keine Rasterung, keine
Skalierungsanimation. Die hier geforderte Eigenschaft bleibt damit erhalten:
die Animation läuft vollständig im Compositor, und die Quadratkante
verschwindet zusammen mit dem Bitmap.

Dauerlauf danach, Panel zu: 18 Minuten bei konstant 0,5 % eines Kerns, kein
Anstieg über die Zeit. Der Speicher fällt nach dem Start von 50 MB auf 29 MB
und bleibt dort, wächst also nicht.

Lehre daraus: eine Messung des Datenpfads sagt nichts über die App. Für einen
Dauerläufer im Menübalken ist der Leerlaufverbrauch die wichtigste Zahl
überhaupt, und sie stand nirgends.

## Ergebnis im Datenpfad

| Weg | vorher | nachher | Faktor |
|---|---:|---:|---:|
| Event anwenden, 10 Sessions | 1128 µs | 13 µs | **87×** |
| Event anwenden, 500 Sessions | 25236 µs | 251 µs | **100×** |
| Schlechtester Einzelfall, 500 Sessions | 186357 µs | 467 µs | **399×** |
| Lesepfad, 500 Sessions | 5630 µs | 1197 µs | **4,7×** |
| Durchsatz, 500 Sessions | 46 Events/s | 3434 Events/s | **75×** |
| Leerlauf-Tick, 200 Sessions | 287 µs | 5,6 µs | **51×** |

Die Skalierungsaussage: die Kosten eines Events wachsen nicht mehr mit der
Zahl gehaltener Sessions. Der Lesepfad wächst weiter linear, was er muss, denn
er projiziert jede Session; wiederholte Leseanfragen auf unveränderten Zustand
kosten aber nichts mehr.

## Was der Bericht seit der Änderung zeigt, und was nicht

Nach dem Koaleszieren misst der Platten-Sweep **nicht mehr** die Kosten eines
Schreibvorgangs je Event, weil es die nicht mehr gibt. Der Bericht führt
deshalb eine Spalte `Writes`, und die ist der eigentliche Beleg:

| Szenario | Events | Writes |
|---|---:|---:|
| s500 | 5000 | 6 |
| d300 | 3000 | 3 |
| d010 | 500 | 1 |

Aus 5000 Events werden sechs Schreibvorgänge. Ein Vergleich der Plattenzeilen
von vorher und nachher vergleicht daher „ein Write je Event" mit „ein Write je
Fenster", nicht zwei Messungen desselben Vorgangs.

Diese Spalte gibt es, weil sie gefehlt hat: der Lauf beendete sich innerhalb
des Koaleszenzfensters, der letzte Zustand erreichte die Persistenz nie, und
die Plattenzeilen sahen aus wie die Speicherzeilen, ohne dass der Bericht
sagte warum. Er flusht jetzt am Ende und zählt, was wirklich geschrieben wurde.

Die frühere Spalte „Persistenz-Anteil" ist damit weggefallen. Sie war die
Differenz zweier getrennter Durchläufe über dieselben Events, und sobald die
Persistenz aus dem Ereignispfad heraus war, war diese Differenz Rauschen und
kein Signal.

## Wie gemessen wird

Das Lab spielt synthetische Lifecycle-Last durch den **echten** Store und
Reducer. Sein Lesepfad verwendet dieselbe
`SessionDisplayProjectionPipeline` wie `AppModel`: Aggregationscache,
Rollout-Projektion, Zeilen-/Statusableitung und Providerzähler sind keine
handgeschriebene Benchmarkkopie.

Die Last ist inhaltsfrei erzeugt (keine Prompts, keine Titel, keine echten
Pfade) und deterministisch: gleiche Szenario-Definition, gleiche Events,
gleiche Reihenfolge. Ein Viertel der Sessions sind Subagent-Kinder, weil ohne
sie die Aggregation nichts zu tun hat und jede Lesepfadmessung geschönt wäre.

Gemessen wird getrennt nach Stufe. Mutation/Reducer, Write-behind/Flush,
produktiver Lesepfad, Cachetreffer und UI-nahe Projektion werden getrennt
ausgewiesen. Ein einzelnes „apply dauert 24 ms" wäre nicht handlungsfähig.

## Der Befund

Baseline, vor jeder Änderung:

| Szenario | Sessions | apply p50 | reduce p50 | Persistenz-Anteil | query p50 | Events/s |
|---|---:|---:|---:|---:|---:|---:|
| s001 | 1 | 220 µs | 5 µs | 98 % | 9 µs | 4310 |
| s010 | 10 | 1098 µs | 12 µs | 99 % | 57 µs | 985 |
| s050 | 50 | 4427 µs | 33 µs | 99 % | 484 µs | 241 |
| s200 | 200 | 12523 µs | 108 µs | 99 % | 2162 µs | 81 |
| s500 | 500 | 24344 µs | 266 µs | 99 % | 5958 µs | 49 |

**99 % eines angewendeten Events war Persistenz.** Der Reducer war nie das
Problem. Der Durchsatz brach von 4310 auf 49 Events/s ein, weil bei jedem
einzelnen Event der komplette Zustand nach JSON serialisiert und geschrieben
wurde: 925 KB bei 500 Sessions, tausendfach am Tag.

## Was geändert wurde, in Reihenfolge des Nutzens

### 1. Persistenz koalesziert (Faktor ~100 auf apply)

`SessionStore` schreibt nicht mehr pro Event, sondern höchstens alle 250 ms den
jeweils neuesten Zustand. Ein Turn erzeugt mehrere Events in wenigen
Millisekunden; die teilen sich jetzt einen Encode.

Der Vertrag ist dadurch zweiteilig geworden und heißt jetzt so:

- `apply` veröffentlicht sofort in den Zustandsstrom (die UI liest Speicher,
  nicht die Datei),
- `flush()` schreibt mindestens die beim Eintritt sichtbare Mutationsrevision.

Geflusht wird bei jedem geordneten Beenden (`ServerHost.shutdown`), bei der
periodischen Wartung und bei Datenlöschung. Was ein hartes Kill verlieren kann,
sind höchstens 250 ms Status, und ein Neustart markiert ohnehin jede
unbestätigte Session als „stale". Das Bild nach der Wiederherstellung ist damit
konservativ, nicht falsch.

`flushInterval: 0` bleibt als echtes Write-Through erhalten, für Aufrufer, die
„angewendet heißt geschrieben" brauchen.

Mutation, in-flight Write und Persistenz tragen eigene Revisionen. Ein Event,
das während eines Flushes eintrifft, bleibt damit sichtbar dirty und wird nicht
hinter einer scheinbar aktuellen Datei verborgen. Permanente Fehler retryen
mit 1/2/4/8/15/30/60 Sekunden Backoff; manueller Flush und Shutdown dürfen
dieses Backoff einmal umgehen.

### 2. Schreiben aus dem Mutationspfad heraus (Faktor ~400 auf den schlechtesten Fall)

Koaleszieren allein reichte nicht: der Flush lief weiterhin auf dem Actor des
Stores, also zahlte ein Event pro Fenster den ganzen Encode und blockierte
dabei jede weitere Anwendung und jeden Snapshot. Der neue `StateWriter` ist ein
eigener Actor.

Die Reihenfolge ist dabei **explizit**, nicht geerbt: Swift-Actors garantieren
keine FIFO-Bedienung wartender Aufrufer, ein langsamer Schreibvorgang könnte
sonst nach einem neueren landen und einen älteren Zustand auf die Platte legen.
Jeder Schreibvorgang trägt eine Ticketnummer, ältere werden verworfen. Löschen
läuft über dieselbe Warteschlange, damit ein bereits laufender Schreibvorgang
nie wiederherstellt, was der Nutzer gerade entfernt hat.

### 3. Aggregation arbeitet auf Schlüsseln (Faktor 3,4 auf den Lesepfad)

`SessionAggregation.records` sortierte die **Records** selbst, jeder mit zwei
Evidenz-Ledgern und einer Historie, und kopierte sie anschließend erneut in
Gruppierungs-Arrays. Jetzt wird über Schlüssel sortiert und gruppiert; Records
werden nur dort geholt, wo einer gebraucht wird. Dazu ein Schnellpfad: hat
keine Session ein Elternteil, entfällt die Gruppierung vollständig, was der
Normalfall ist.

### 4. Aggregations-Cache (Faktor 45–64 im Leerlauf)

| Sessions | ohne Cache | mit Cache | Faktor | Trefferquote |
|---:|---:|---:|---:|---:|
| 10 | 945 µs | 21 µs | 45× | 98 % |
| 50 | 6388 µs | 100 µs | 64× | 98 % |
| 200 | 17227 µs | 339 µs | 51× | 98 % |
| 500 | 44028 µs | 884 µs | 50× | 98 % |

(60 Ticks auf unverändertem Zustand, also eine Minute Panel-Leerlauf.)

Der Schlüssel ist **exakt statt heuristisch**: `appliedSequence` ist monoton
und wird nur vom Reducer erhöht, und die Sessionzahl fängt den einen Fall ab,
in dem sich die Tabelle ohne Event ändert (Retention-Purge). Zusammen decken
sie jeden Weg ab, auf dem die Tabelle sich ändern kann, und keiner von beiden
verlangt, die Records zu hashen, was teurer wäre als die eingesparte Arbeit.

### 5. Dreifachberechnung pro Event beseitigt

Pro Event lief der Lesepfad zwei- bis dreimal: einmal für die Anzeige, einmal
für die Fusions-Diagnose, und `shadowDiagnostics` projiziert jeden Record
**doppelt** (Legacy und Fusion, um sie zu vergleichen). Die beiden Zähler
werden nur von der Diagnoseansicht und vom 30-Sekunden-Schattenprotokoll
gelesen, beide über `refresh()`. Sie werden deshalb dort berechnet und nicht
mehr bei jedem Event.

**Nebenwirkung, die genannt gehört:** das Schattenprotokoll wird weiterhin
alle 30 Sekunden geschrieben, aber es schreibt jetzt den Wert, der in genau
diesem Moment berechnet wurde. Vorher stand dort der Wert vom letzten
*Ereignis*, der beim Schreiben Stunden alt sein konnte; bei ruhigen Sessions
wurde derselbe veraltete Vergleich wieder und wieder protokolliert. Das
Rollout-Gate für die V3-Fusion (`aism tracking shadow`) wird dadurch strenger
und ehrlicher, seine bisher gezählten Tage sind mit den neuen aber nicht
vergleichbar.

### 6. Idempotenz-Index (O(512) → O(1))

`recentEventIDs` war eine Array und wurde pro Event linear durchsucht, dazu ein
`removeFirst`, das das Array verschob. Jetzt ein `RecentEventIndex` mit
Set-Spiegel und Kopfzeiger. Das persistierte Format ist unverändert ein
einfaches JSON-Array von Strings.

### 7. Retention ohne Allokation im Normalfall

`purgingClosed` lief bei jedem Event und baute per `filter` immer ein neues
Dictionary auf, also eine Kopie jedes Records, auch wenn nichts ablief. Jetzt
prüft es erst und gibt den Zustand unverändert zurück, wenn nichts zu löschen
ist.

### 8. Provider-Zähler in einem Durchgang

Vier konfigurierte Provider bedeuteten vier vollständige Durchläufe durch die
Sessiontabelle mit vier Zwischen-Arrays. Jetzt ein Durchgang.

## Verworfen, mit Begründung

**Schnellerer Encoder.** Gemessen (`--encode-ab`, 500 Sessions):

| Variante | best µs | KB | deterministisch |
|---|---:|---:|---|
| sortedKeys+iso8601 (Ist) | 39411 | 1110 | ja |
| iso8601 ohne sortedKeys | 36802 | 1110 | nein |
| sortedKeys+epoch | 35190 | 975 | ja |
| epoch ohne sortedKeys | 32465 | 975 | nein |

Bestenfalls 18 %, dafür entweder ein Formatwechsel im persistierten Zustand
oder verlorener Determinismus. Gegen den Faktor 100 aus dem Koaleszieren ist
das nicht der Rede wert, und es würde eine Migration kosten. Bleibt wie es ist.

## Caching-Strategie

Drei Ebenen, nach Lebensdauer getrennt. Was nicht in dieser Liste steht, wird
absichtlich nicht gecacht.

| Ebene | Was | Schlüssel | Ungültig durch | Belegter Nutzen |
|---|---|---|---|---|
| 1 | Sessionaggregation | `appliedSequence` + Sessionzahl | jedes Event, jeder Purge | 45–64× im Leerlauf |
| 2 | Persistenz (Write-behind) | Zeitfenster 250 ms | Flush, Wartung, Beenden | ~100× auf apply |
| 3 | Idempotenz-Mitgliedschaft | Event-ID | FIFO-Grenze 512 | O(512) → O(1) |

**Nicht gecacht, bewusst:**

- **Projektionen.** Sie hängen von `now` ab (Dauern laufen weiter), und der
  Anzeigetakt ist genau eine Sekunde. Ein Cache über Zeitfenster würde exakt
  einen Treffer pro Fenster liefern und dafür Speicher und eine
  Invalidierungsregel kosten.
- **Health und Hook-Status.** Sie lesen das Dateisystem und laufen deshalb
  bereits gedrosselt und nur auf Anforderung, nicht im Anzeigetakt.
- **Fensterauflösung.** Sie ist eine Beobachtung der Außenwelt mit eigener
  Frische-Regel; ein zusätzlicher Cache würde eine veraltete Bindung
  konservieren, und genau das darf der Fenstersprung nicht.

## Was der Lesepfad noch kostet

Bei 500 Sessions bleiben 1197 µs pro Abfrage. Davon ist der überwiegende Teil
die Projektion jeder einzelnen Session, also Arbeit, die pro angezeigter Zeile
anfällt und nicht wegoptimiert werden kann, ohne die Anzeige zu ändern. Für
realistische Größen (5–50 Sessions) liegt der Lesepfad bei 6–118 µs, im
Anzeigetakt von einer Sekunde also unter einem Promille eines Kerns.

## Korrelation: die einzige Query mit einem Produkt statt einer Summe

Für jede sichtbare Session wird jedes offene Fenster bewertet. Gemessen mit
`aism-load-lab --correlation`:

| Sessions | Fenster | µs | davon enrich | µs je Paar |
|---:|---:|---:|---:|---:|
| 5 | 10 | 348 | 7 | 6,96 |
| 25 | 40 | 6502 | 143 | 6,50 |
| 50 | 60 | 18754 | 414 | 6,25 |
| 200 | 100 | 126084 | 2740 | 6,30 |

Die Kosten je Paar sind flach, der Durchgang macht also genau die Arbeit, die
er machen muss, und keine zusätzliche. Die per Session wiederholte Anreicherung
der Kandidatenliste, der einzige strukturell vermeidbare Anteil, sind 2 %; sie
umzubauen würde die Schnittstelle des Scorers ändern und nichts einbringen.

Bei realistischer Größe (5 Sessions, 10 Fenster) sind das 348 µs alle fünf
Sekunden, also 0,007 % eines Kerns. Kein Engpass, jetzt aber belegt statt
angenommen.

## Der Empfänger unter Last

`scripts/load-burst.py` schickt Events direkt in den Socket, mit eigenem
Server, eigenem Zustand und `--no-local-sources`, rührt also nichts Echtes an.

| Last | abgewiesen | angewendet | Verlust |
|---|---:|---:|---:|
| 150 Events mit 15/s | 0 | 150 | **0** |
| 300 Events sofort | 156 | 138 | 162 |
| 600 Events sofort | 193 | 200 | 400 |
| 2000 Events sofort | 279 | 206 | 1794 |

Zwei verschiedene Grenzen, und der Unterschied ist wichtig:

**Abgewiesene Verbindungen sind nicht verloren.** Die Listen-Backlog ist 16;
wer nicht durchkommt, dessen `connect` schlägt fehl, und genau dann spoolt das
Relay das Ereignis und die Zustellung wird nachgeholt.

**Valide Ratenüberläufe werden inzwischen deferiert.** Ein separates hartes
Versuchslimit schützt weiterhin vor Missbrauch. Innerhalb dieses Limits wird
zuerst dekodiert: ungültige Zeilen zählen als `droppedInvalid`, gültige
Ereignisse über dem Verarbeitungsbudget wandern in den owner-only Spool und
zählen als `deferred`. Nur wenn auch diese Kapazität erschöpft ist, steigt
`droppedCapacity`. `accepted` und `applied` bleiben dadurch interpretierbar.

## Der Hook-Pfad

Die folgende Tabelle ist die historische Messung des früheren
AppKit-verlinkten `aism relay`:

| Schritt | ms |
|---|---:|
| Subprozess-Boden (`/usr/bin/true`) | 1,67 |
| `aism help` (nur Binary laden) | 6,83 |
| `aism relay` (voller Hook-Pfad) | 7,11 |

Die eigentliche Arbeit war **0,28 ms**. Der Rest war das Laden eines 6,1-MB-
Binaries mit AppKit/SwiftUI. Der produktive Hook verwendet nun das separate
`aism-relay`-Binary ohne diese Abhängigkeiten; `aism relay` bleibt als
Übergangsfallback. Die neue Startzeit muss am unveränderten Paket separat
gemessen werden und wird nicht aus der alten Tabelle hochgerechnet.

## Grenzen dieser Messung

- Der Datenpfad misst Store, Reducer, Aggregation und Projektion. **Nicht**
  gemessen ist der Socket-Empfang.
- 500 Sessions sind kein realistischer Arbeitstag, sondern der Punkt, an dem
  Komplexität sichtbar wird. Der reale Bereich sind 5 bis 50.
- Die Zahlen stammen von einer Maschine. Faktoren zwischen zwei Läufen auf
  derselben Maschine sind belastbar, absolute Werte auf anderer Hardware nicht.
