# AISM Window Navigation Lab

Zweistufige Testumgebung für den Fenstersprung. Die beiden Stufen beantworten
verschiedene Fragen und dürfen einander nicht ersetzen.

| Stufe | Frage | Fasst Fenster an | Läuft immer |
|---|---|:---:|:---:|
| A `aism-navigation-lab` | Wird das **richtige** Fenster gewählt? | nein | ja |
| B `NavigationLiveHarnessTests` | Kommt der Sprung **an**? | ja | nur mit Opt-in |

## Stufe A ausführen

```sh
swift run -c release aism-navigation-lab \
  --suite Experiments/WindowNavigation/suite.json \
  --output .build/aism-navigation-lab
```

Erzeugt `report.md`, `results.json` und `matrix.csv`. Exit-Code 0 nur, wenn das
Gate der Produktionssignale hält. Szenarien, die eine Fenster-TTY oder einen
Hook-Zeit-Locator brauchen, bleiben in der Suite und zählen nicht ins Gate:
`WindowCandidateBuilder` füllt diese Felder nicht. Die Stufe ist offline: sie liest ausschließlich die angegebene
Suite und schreibt ausschließlich in das angegebene Verzeichnis. Provider-Homes,
Credentials, AISM-State, Unix-Sockets und Netzwerkdienste werden nicht geöffnet.

Abgespielt wird durch den **echten** `CorrelationScorer` und den **echten**
`NavigationPlanner`. Es gibt in diesem Target keine zweite Bewertungslogik. Ein
Lab, das seine eigene Nachbildung benotet, benotet nichts.

## Kennzahlen und Gate

| Kennzahl | Sollwert | Warum |
|---|---:|---|
| Fehlaktivierung | 0 % | Der Nutzer im falschen Fenster ist der schlimmste Ausgang. Schlimmer als kein Sprung. |
| Verweigerung bei Mehrdeutigkeit | 100 % | Bei zwei passenden Fenstern muss AISM verweigern statt zu raten. |
| Entscheidungsgenauigkeit | 100 % | Jedes Szenario beschreibt genau eine richtige Entscheidung. |

`Planner-Verweigerungen` ist kein Fehler, sondern eine Beobachtung: eine
eindeutige, aber veraltete Bindung wird bewusst nicht angesprungen.

## Szenarien aufzeichnen statt erfinden

```sh
aism tracking nav-capture --out /tmp/capture.json
```

Schreibt die gerade offenen Fenster in Fixture-Form. Es verlässt nur, was
`WindowCandidateBuilder` ohnehin normalisiert hat: Bundle-ID, PID,
Prozessstartzeit, Ordnername, Fokus. Rohe Fenstertitel, AX-Elemente und
Session-IDs können strukturell nicht mitkommen.

Danach im Szenario genau ein Fenster mit `"truth": true` markieren und die
Session ergänzen. Ein Szenario ohne genau eine Wahrheit wird von
`validated()` abgelehnt, damit eine widersprüchliche Fixture nicht jeden Lauf
still als bestanden benotet.

## Was die Aufzeichnung über VS Code ergeben hat

Der reale Befund vom 28. Juli 2026 hat zwei Szenarien korrigiert und eines
hinzugefügt:

- Alle Fenster eines VS-Code-Prozesses teilen **eine PID**.
- Keines meldet einen **Workspace-Pfad**; es gibt nur den Ordnernamen aus dem
  Fenstertitel, weil `AXDocument` leer bleibt.

Daraus folgt: zwei Worktrees desselben Repositories sind über Pfad und PID
**nicht** trennbar. Trennbar sind sie nur über Prozessabstammung, und die
existiert nur, wenn der Agent im integrierten Terminal des Editors läuft.
Läuft er in einem eigenen Terminal, bleibt nur der Ordnername, und ein Name
allein darf nie binden. Das ist `vscode-real-shape-no-ancestry`: AISM
verweigert korrekt und kann den Nutzer trotzdem nicht zustellen. Diese Lücke
schließt erst ein Fenster-Locator zur Hook-Zeit.

## Stufe B ausführen

```sh
AISM_NAV_LAB=1 swift test --filter NavigationLiveHarnessTests
```

Ohne die Variable überspringt jeder Test, genau wie die Render-Harness mit
`AISM_RENDER_DIR`. Mit ihr öffnet die Harness **eigene** Fenster: Terminal über
`do script` in selbst angelegten Temp-Verzeichnissen, Editoren über die
Bundle-CLI mit `-n` auf einem Ordner, dessen Name ein Zufallstoken dieses Laufs
trägt. Ziel eines Sprungs ist ausschließlich ein Fenster, das die Harness selbst
geöffnet hat.

Aufgeräumt wird über die Fenster, nicht über den Prozess. Ein VS-Code-Fork
öffnet neue Fenster im **bereits laufenden** Prozess; `terminate()` würde die
echten Fenster des Nutzers samt ungesicherter Arbeit mitnehmen. Stattdessen
drückt die Harness den Schließen-Knopf genau der Fenster, deren Titel ihr
Lauftoken enthält, wiederholt bis keines mehr übrig ist, und behauptet am Ende
nicht, dass es geklappt hat, sondern prüft es.

## Messergebnisse vom 28. Juli 2026 (historische Kanalbaseline)

Diese Einzelkanalmessung bleibt als Baseline erhalten. Der erneute volle
Mehrfensterlauf vom 29. Juli zeigte jedoch, dass „CLI-Prozess akzeptiert“ nicht
gleich „Zielfenster sichtbar“ ist; die korrigierte End-to-End-Messung steht
weiter unten.

### AX-Raise-Sequenz, alt gegen neu

Die Recherche nennt die unvollständige Raise-Sequenz als Ursache für „falsches
Fenster vorn" und empfiehlt `kAXRaiseAction` plus `kAXMain` plus `kAXFocused`.
Beide Sequenzen wurden real gemessen:

| Host | raiseOnly | raiseAndFocus | Ursache bei Fehlschlag |
|---|---|---|---|
| Terminal 2.15 | 6/6 verifiziert, Median 158 ms | 6/6 verifiziert, Median 167 ms | – |
| VS Code 1.130.0 | **0/4** | **0/4** | `raiseFailed` |

Zwei Schlüsse, beide gegen die Erwartung der Recherche:

1. **Auf Terminal ist die alte Sequenz bereits perfekt.** Die Verbesserung ist
   dort messbar wirkungslos. Sie bleibt trotzdem im Code, weil sie nachweislich
   nicht schadet und andere Hosts sich anders verhalten können.
2. **Auf VS Code scheitert der Sprung vollständig, und zwar an `kAXRaiseAction`
   selbst.** Es ist kein Verifikationsproblem: die Raise-Aktion gibt einen
   Fehler zurück, bevor irgendetwas geprüft wird. Für die gesamte VS-Code-Familie,
   also auch Antigravity IDE, gibt es damit über AX **keinen** funktionierenden
   Fenstersprung.

Punkt 2 belegt nur, dass die rohe AXRaise-Aktion für diesen Host ungeeignet ist.
Er schließt andere öffentliche Accessibility-Wege nicht aus: der aktuelle
Fallback wählt den eindeutigen Eintrag im Fenstermenü.

### Kanäle im Vergleich, auf denselben echten Fenstern

| Kanal | Präzision | Berechtigung | VS Code 1.130 | Terminal 2.15 |
|---|---|---|---|---|
| Accessibility | Fenster | Bedienungshilfen | **0/2 akzeptiert** | 6/6 verifiziert |
| Editor-CLI (`--reuse-window`) | Fenster | **keine** | **2/2 akzeptiert** | nicht zuständig |

Die damalige WindowServer-Beobachtung sah einen Z-Ordnungswechsel. Ein erneuter
Lauf am 29. Juli widerlegte daraus gezogene Garantie: VS Code quittierte
`--reuse-window` erfolgreich, während ein anderes Fenster derselben App vorn
blieb. Der freie Kanal darf weiter zuerst versuchen, sein Prozess-Exit wird
aber nie als Verifikation gewertet. Nach spätestens 1,2 Sekunden übernimmt der
Accessibility-Fenstermenüpfad.

### Host-Locator: aufzeichnen statt suchen

Der Hook-Prozess erbt die Umgebung des Hosts. Genau dort ist die Fensteridentität
einmalig exakt bekannt; später ist sie es nie wieder. Der Relay zeichnet sie
deshalb bei `SessionStart` auf, in zwei festen Formen und nie als Rohwert.

Realer End-to-End-Beleg mit gesetztem `VSCODE_IPC_HOOK_CLI`:

```
hostProgram     : vsCodeFamily
hostWindowToken : vsCodeFamily:c76c4981772fd0df
Socketpfad in der Spool-Datei: nein
```

Wirkung in der Matrix, an denselben zwei ununterscheidbaren Fenstern:

| Szenario | Entscheidung | Grund |
|---|---|---|
| `vscode-real-shape-no-ancestry` | ambiguous | nur Ordnername, korrekt verweigert |
| `locator-closes-the-worktree-gap` | **unique** | `windowLocatorMatch` |
| `tty-identifies-the-terminal-tab` | **unique** | `ttyMatch` |

Nebenbefund: `tty` lag seit jeher in der Pipeline und wurde vom Scorer **nie
gelesen**. Es ist für Terminal-Hosts exakt und zählt jetzt.

### Terminal tab-genau über AppleScript

Terminals Scripting-Dictionary gibt `tty` als lesbare Eigenschaft eines Tabs
heraus. Genau dieses TTY zeichnet der Relay für jede Session ohnehin auf. Damit
wird aus einer Titel-Heuristik ein exakter Lookup.

Real gemessen an drei Fenstern:

```
jump /dev/ttys002 -> ok         ; vorne: /dev/ttys002
jump /dev/ttys003 -> ok         ; vorne: /dev/ttys003
jump /dev/ttys002 -> ok         ; vorne: /dev/ttys002
jump /dev/ttys999 -> not-found
```

Drei von drei Sprüngen landeten auf dem angeforderten TTY, und ein unbekanntes
TTY meldet „nicht gefunden" statt zu raten.

Vorbedingung ist `NSAppleEventsUsageDescription` im Bundle: ohne den Schlüssel
beendet macOS den Prozess beim ersten AppleEvent, statt einen Dialog zu zeigen.

Bewusst **kein** Onboarding-Schritt. Die Regel lautet „Systemdialog nur nach
ausdrücklicher Nutzeraktion", und der Klick auf eine Terminal-Session **ist**
diese Aktion, im Moment des tatsächlichen Bedarfs und für genau die eine App.
Wird verweigert, fällt der Kanal aus dem Plan, Accessibility übernimmt, und das
Panel sagt „Terminal-Steuerung nicht freigegeben" statt einer Sammelmeldung.

Was der Kanal **nicht** behauptet: dass der Tab wirklich vorne ist. Kein Host
gewährt `distinguishTabs`, also ist die Tab-Auswahl nicht über AX prüfbar. Der
Kanal meldet `tabSelectedUnverified`; verifiziert wird weiterhin nur das
Fenster, und nur das darf `seen` setzen.

### Der volle Klickpfad, nicht nur der Kanal

Die Kanalmessungen oben beantworten nicht, ob ein **Klick** durchgeht. Getrennt
gemessen ergab der volle Pfad zunächst **0/2**, obwohl das Fenster sichtbar nach
vorn kam. Drei Ursachen, alle real:

1. **Zwei Identitätsräume.** VS Code veröffentlicht im Hintergrund *null*
   AX-Fenster, alle Tokens stammen also aus dem WindowServer und werden über
   `(PID, Titel)` identifiziert. `kAXFocusedWindowAttribute` liefert dagegen ein
   AX-Element mit eigenem Token. Die beiden können nie gleich sein. Die Bindung
   dafür existierte, lief aber nur als Nebeneffekt des AX-Raise, den die
   berechtigungsfreien Kanäle gar nicht ausführen. Sie ist jetzt ein eigener
   Schritt, wiederholt in jeder Verifikationsrunde.
2. **Titel sind keine Identität.** Nach der Aktivierung ändert VS Code den
   Fenstertitel, wodurch die titelbasierte Bindung ins Leere greift.
3. **Kaltstart dauert länger als 300 ms.** Eine Electron-App aus dem Hintergrund
   braucht mehr als das alte Verifikationsfenster.

Die tragende Entscheidung: ein Kanal, der das Fenster über eine **vom Host
aufgelöste** Adresse anspricht (`--reuse-window <exakter Pfad>`, `tty`), kann
kein falsches Fenster treffen. Dort genügt die verifizierte App-Aktivierung.
Das schwächt die Seen-Regel nicht, es wendet sie dort an, wo sie greift: sie
existiert, um `seen` nach dem **falschen** Fenster zu verhindern, und ein
falsches Fenster ist hier nicht erreichbar. Mehrdeutige Bindungen hat der
`NavigationPlanner` ohnehin vorher verworfen. Ein AX-Raise bleibt davon
ausgenommen, denn dort adressiert AISM selbst.

Danach: **2/2 verifiziert**.

Wo nichts bewiesen werden kann, sagt die App das jetzt auch: `unverifiable`
(„Sprung nicht bestätigt, App ist im Vordergrund") statt der Falschaussage
„Falsches Fenster im Vordergrund".

### Geisterfenster

Beim Messen aufgefallen: `CGWindowListCopyWindowInfo([.optionAll])` meldet
**geschlossene** Fenster unbegrenzt weiter, mit identischen Eigenschaften wie
lebende (gleiche Alpha, gleiche Bounds, gleicher Titel). Gemessen auf VS Code
1.130: 35 gemeldete Fenster, davon 2 real auf dem Bildschirm und 11 längst
geschlossen. Solche Geister werden zu Sprungzielen und erzeugen entweder eine
Bindung an ein nicht mehr existierendes Fenster oder eine künstliche
Mehrdeutigkeit, die einen möglichen Sprung verweigert.

Es gibt kein Merkmal, das Geister von lebenden Fenstern unterscheidet; nur die
Abfrageoption trennt sie. Die Quelle nutzt daher `.optionOnScreenOnly`. Kosten:
ein Fenster auf einem anderen Space fällt aus dieser Ergänzung heraus. Es wird
weiterhin gefunden, sobald der AX-Baum lesbar ist, und sein Fehlen führt zu
einem verweigerten statt einem falschen Sprung. Wirkung: von 21 gemeldeten
VS-Code-Fenstern auf 2 echte.

### Warum der Klick trotzdem nicht ankam

Alles oben war an der Harness gemessen, nicht an der App. Am realen Klick
scheiterte es weiterhin, aus drei Gründen, die erst `aism tracking resolve`
sichtbar gemacht hat:

```
candidates  4
45fbcd02  unique     score 70: ancestorMatch,projectNameMatch,hostBundleIDMatch
81af3837  ambiguous  40[projectNameMatch+hostBundleIDMatch] 20[...] 10[...] 10[...]
```

1. **Die laufende App war älter als jede Änderung.** Gebaut um 00:43, Änderungen
   ab 22:34. Ohne Neubau konnte nichts davon wirken.
2. **Der Fenster-Locator allein kann nicht greifen.** Die Session zeichnet ein Token
   auf, aber **kein Fenster veröffentlicht je ein Gegenstück**: weder AX noch
   der WindowServer geben eine VS-Code-Fensterkennung heraus. `windowLocatorMatch`
   kann in Produktion also nicht feuern. Zusätzlich setzt eine Session im
   VS-Code-Extension-Host `VSCODE_IPC_HOOK`, nicht `VSCODE_IPC_HOOK_CLI`.
3. **Die Abstammung wurde nachträglich wieder gelöscht.** Der Hook lieferte
   `Agent → Extension-Host → VS Code`; der lokale Poller ersetzte sie kurz
   darauf durch `[Agent]`. Genau deshalb funktionierte derselbe Sprung erst und
   wurde danach wieder mehrdeutig.
4. **Ohne Abstammung reicht der Projektname nicht, und das ist Absicht.** Die
   Session ohne VS-Code-PID im Prozessbaum erreicht 40 Punkte bei Schwelle 60.
   Ein Name allein darf nie binden, sonst greift der Worktree-Fall daneben.

### Die Auflösung: den offenen Workspace beweisen, dann adressieren

Ein Ordnername ist kein Existenzbeweis und darf `--reuse-window` nie
autorisieren. Der sichere Beleg kommt stattdessen aus der laufenden
Provider-Session: PID plus Startzeit sind noch gültig, die Prozesskette endet
im passenden Editor und ein aktueller Fensterkandidat trägt den Projektnamen.
Für Codex wird die Session-ID zusätzlich über die vom Codex-Prozess offen
gehaltene Rollout-Datei dem richtigen Extension-Host zugeordnet, ohne deren
Inhalt zu lesen.

Erst diese Kombination beweist, dass der **exakte Session-Workspace** noch
offen ist. Dann darf `code --reuse-window <exakter Pfad>` gefahrlos versucht
werden; erfolgreich ist der Sprung aber erst, wenn das danach beobachtete
Fenstertoken passt. Auf VS Code 1.130 übernimmt bei ausbleibendem Wechsel der
eindeutige Fenstermenüeintrag über Bedienungshilfen. Fehlt der Beleg, läuft die
CLI nicht; als automatischer letzter Rückfall wird nur die eindeutig bekannte
App aktiviert und die manuelle Fensterauswahl angeboten.

## Korrigierter voller Klickpfad vom 29. Juli 2026

- Der CLI-Befehl wurde 2/2 angenommen, wechselte aber nicht zuverlässig.
- „Richtige App vorn“ wurde als bisheriger Scheinerfolg entfernt.
- WindowServer-Fensternummer und fokussiertes AX-Element verwenden nun dasselbe
  prozesslokale Token; gleichnamige Fenster bleiben getrennt.
- VS Codes Fenstermenü-Fallback traf zwei echte temporäre Fenster 2/2; Ziel-
  und beobachtetes Token waren jeweils identisch.
- Roher AXRaise bleibt 0/4 und wird für VS Code nicht erneut versucht.

## Grenzen

Stufe A misst die **Auswahl**, nie die **Zustellung**. Aktivierung, Raise,
Space-Wechsel, Vollbild, Stage Manager, Latenz und Verifikation beantwortet
ausschließlich Stufe B auf echten Fenstern.
