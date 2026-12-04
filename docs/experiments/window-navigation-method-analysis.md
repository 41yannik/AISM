# Fenstersprung: alle Kanäle in einem Raum

Stand: 29. Juli 2026

Die Matrix in diesem Dokument wird erzeugt, nicht geschrieben:
`scripts/update-navigation-report.sh` führt das Lab aus und ersetzt den
markierten Block durch dessen Ausgabe. Die Messwerte der realen Stufe stammen
aus `AISM_NAV_LAB=1 swift test --filter NavigationLiveHarnessTests` und stehen
mit ihrem Datum darunter.

## Ergebnis

Der erneute Realtest am 29. Juli korrigiert zwei zu starke Aussagen des
Vortags. `kAXRaiseAction` scheitert auf VS Code 1.130 weiterhin in vier von vier
Versuchen. Die berechtigungsfreie Editor-CLI quittiert den exakten Pfad zwar
erfolgreich, wechselte im aktuellen Mehrfensterlauf aber nicht zuverlässig zum
Ziel. Ein grüner CLI-Exit ist deshalb ausdrücklich keine Verifikation. Der
zuverlässige Backup-Pfad wählt stattdessen den eindeutigen Eintrag im
VS-Code-Menü „Fenster“ über die öffentliche Accessibility-API; der volle Pfad
endete damit bei zwei von zwei echten Fenstern mit exakt gleichem Ziel- und
Fokustoken. Terminal funktioniert weiterhin per AX, AppleScript über das TTY
liefert zusätzlich Tab-Genauigkeit.

Daraus folgt die Architektur: **ein Ziel, mehrere gerankte Kanäle mit
automatischem Rückfall**, statt eines Mechanismus für alle Hosts.

## Der Raum: jeder erwogene Kanal

| Kanal | Präzision | Berechtigung | Stand | Belegt |
|---|---|---|---|---|
| Editor-CLI (`--reuse-window`) | Fenster | keine | gebaut | 2/2 Befehle akzeptiert, Zielwechsel am 29.07. nicht zuverlässig |
| AppleScript Terminal (via `tty`) | **Tab** | Automation | gebaut | **3/3** auf Terminal 2.15 |
| Accessibility (`raise` + `AXMain`/`AXFocused`) | Fenster | Bedienungshilfen | gebaut | 6/6 Terminal, **0/4 VS Code** |
| Accessibility (exakter Fenstermenüeintrag) | Fenster | Bedienungshilfen | gebaut | voller VS-Code-Pfad **2/2 exakt verifiziert** |
| URL-Schema (`vscode://`, `antigravity-ide://`) | Fenster | keine | nicht gebaut | 54 ms gegen 3092 ms Median, aber **Zielfenster nicht belegt**: siehe unten |
| tmux `select-pane` | Pane | keine | Adapterform vorhanden | **nicht installiert**, kein Nachweis |
| kitty `kitten @ focus-window` | Fenster | keine | Adapterform vorhanden | **nicht installiert**, kein Nachweis |
| WezTerm `cli activate-pane` | Pane | keine | Adapterform vorhanden | **nicht installiert**, kein Nachweis |
| iTerm2 AppleScript | Tab | Automation | Adapterform vorhanden | **nicht installiert**, kein Nachweis |
| CGWindowList-Titelabgleich | Fenster | **Screen Recording** | gebauter Recovery-Pfad | erst nach erfolgloser freier/AX-Auflösung für fremde Projekttitel anfragen; danach einmal frisch auflösen |
| SkyLight-Privat-APIs | Fenster | – | ausgeschlossen | undokumentiert, brechen bei OS-Updates, disqualifizieren für Store und Notarisierung |
| Browser-Tabs ohne Extension | Tab | – | ausgeschlossen | Ohne Extension fehlt die Verbindung Konversation → Tab |

„Adapterform vorhanden" heißt: der Host-Katalog und die Kanal-Abstraktion
tragen sie, es existiert aber **kein** realer Nachweis auf dieser Maschine.
Diese Zeilen sind bewusst leer statt geraten.

### `--reuse-window` hat eine zerstörende Hälfte

Gemessen auf VS Code 1.130 am 28. Juli 2026: `code --reuse-window <ordner>`
fokussiert das Fenster mit diesem Ordner **nur, wenn der Ordner irgendwo offen
ist**. Ist er es nicht, tut das Flag, was sein Name sagt, und **ersetzt den
Workspace des zuletzt aktiven Fensters**. Ein Fenster mit dem Titel
`Willkommen — offen` hieß nach einem Aufruf gegen einen nicht offenen Ordner
`Willkommen — nichtoffen`; der vorherige Arbeitskontext war weg.

Produktiv erreichbar, weil der Pfad aus der **Session** kommt, die
Fensterzuordnung aber über den **Ordnernamen** aus dem Fenstertitel entsteht:
zwei gleichnamige Worktrees, offen ist nur der falsche, und der Sprung
überschreibt ihn.

Deshalb darf `EditorCLIChannel` `--reuse-window` nur ausführen, wenn die
Korrelation den **exakten bestehenden Zielpfad** bereits durch
`workspaceRootMatch`, `cwdWorktreeMatch` oder `windowLocatorMatch` belegt hat.
Ein vorkommender Ordnername ist kein Beweis; zwei gleichnamige Worktrees
bleiben getrennt. Fehlt dieser Beleg, läuft der Befehl nicht. „In neuem Fenster
öffnen“ ist eine separate Nutzeraktion und erst sie darf `--new-window`
ausführen.

Nicht als Wächter geeignet: `code --status` nennt nur Titel und kostet 2277 ms,
und `~/Library/Application Support/Code/User/globalStorage/storage.json`
kennt zwar die exakten Pfade, hinkt aber Minuten hinterher (frisch geöffnete
Fenster fehlten dort).

### Warum das URL-Schema trotz 57-fachem Tempo draußen bleibt

`vscode://file/<pfad>` antwortete im Median in 54 ms gegen 3092 ms für die CLI.
Aber die Messung konnte **nicht belegen**, dass es das richtige Fenster trifft:
die vorderste Fenster-ID änderte sich kaum, und ein Wiederholungslauf lief in
Fokuskonkurrenz mit dem Nutzer und war damit wertlos. Ein Kanal, der schnell
ist und möglicherweise das falsche Fenster oder gar den falschen Workspace
trifft, ist schlechter als ein langsamer, der es nachweislich richtig macht.
Die CLI bleibt, bis eine störungsfreie Messung vorliegt.

## Rangfolge und Rückfall

`NavigationChannelPlanner` sortiert deterministisch nach

1. **Präzision absteigend** — ein Tab schlägt ein Fenster schlägt eine App;
2. **Berechtigungskosten aufsteigend** — bei gleicher Präzision nie eine
   Freigabe verlangen, wenn ein freier Weg existiert;
3. **Kanal-ID**, damit die Reihenfolge stabil ist.

Ein unpräziserer Kanal wird nie verworfen, sondern bleibt Rückfall: der
präzisere kann scheitern. `NavigationController` läuft die Liste ab bis zum
ersten **verifizierten** Fensterwechsel und protokolliert jeden Versuch
einzeln. Für VS Code-Familien wird der gemessene 0/4-AXRaise nicht wiederholt;
der Accessibility-Kanal verwendet dort stattdessen den eindeutigen
Fenstermenüeintrag.

## Was ein Kanal beweisen darf

`NavigationEvidence` unterscheidet, was versucht und was bewiesen wurde:
`commandAccepted`, `appActivated`, `windowVerified`, `tabSelectedUnverified`.
Die Regel „seen nur nach verifizierter Navigation" hängt an echter
Verifier-Evidenz: Das nach dem Sprung beobachtete Ziel-Token muss passen. Weder
ein akzeptierter exakter CLI-Pfad noch eine bloß vordere richtige Bundle-ID
genügen. Tab-Auswahl ist
über AX nicht prüfbar, weil kein Host `distinguishTabs` gewährt; sie wird
berichtet, nie allein geglaubt.

Ein Klick erhält eine UUID. Ein neuer Klick cancelt den alten Versuch
vollständig („latest click wins“). Verifikation beginnt ohne künstlichen Sleep
bei `t=0`, danach an absoluten Deadlines 25, 75, 150, 300, 600 und 1.200 ms.
CLI-/AppleScript-/AX-Arbeit läuft als cancellable Actuation außerhalb des
MainActor.

## Ein Klick, mit Rückweg statt Doppelklick

Ein Doppelklick als Bestätigung würde jeden richtigen Sprung mit einer zweiten
Aktion belasten, um den seltenen falschen zu verhindern, und den falschen
trotzdem nicht rückgängig machen. Der Klick auf ein Signal ist außerdem schon
die einzige Bedeutung, die ein Signal hat, und er ist nie destruktiv.

Stattdessen merkt sich `NavigationController` über `captureOrigin`, welche App
**vor** dem Sprung vorn war (das Panel ist ein `nonactivating`-Fenster, dort
steht also noch die App des Nutzers), und bietet nach einem **verifizierten**
Sprung vier Sekunden lang „Zurück zu <App>" an. Bundle-ID, Prozess-ID und Label
werden dabei zusammen mit der Klick-UUID als unveränderlicher Ursprung
gebunden. Nach einem gescheiterten oder
verweigerten Sprung nicht: ein Rückweg für etwas, das nicht stattgefunden hat,
wäre eine Falschaussage. Ein Ursprung, der schon die Ziel-App ist, wird
verworfen.

## Korrelation: welches Fenster überhaupt

Springen kann nur, wer weiß wohin. Die aufgezeichnete Realität von VS Code:
**alle Fenster teilen eine PID** und melden **keinen Workspace-Pfad**, nur den
Ordnernamen aus dem Titel. Zwei Worktrees desselben Repositories sind darüber
nicht trennbar, und ein Name allein darf nie binden.

Deshalb zeichnet der Relay die Fensteridentität **zur Hook-Zeit** auf, wo der
Prozess die Umgebung des Hosts erbt. Gespeichert wird nie die Variable:
`hostProgram` ist eine Klassifikation aus geschlossenem Vokabular,
`hostWindowToken` ein Hash oder eine strikt numerische Pane-ID. Realer Beleg:

```
hostProgram     : vsCodeFamily
hostWindowToken : vsCodeFamily:c76c4981772fd0df
Socketpfad in der Spool-Datei: nein
```

WindowServer-/Electron-Kandidaten werden ohne Accessibility immer erfasst;
AX-Fakten ergänzen sie nur bei erteilter Freigabe. Fehlende oder stale Tokens
lösen pro Klick genau einen Fresh-Resolve aus. Danach folgt ein anderer Kanal
oder eine konkrete Aktion, keine Retry-Schleife.

Die reale Providerform ergänzt inzwischen einen zweiten exakten Beleg: Claude
liefert eine live geprüfte Agent-/Extension-Host-Ancestry; bei Codex wird die
offen gehaltene Rollout-Datei content-frei dem Codex-Prozess zugeordnet. Eine
lokale Pollrunde darf diese Kette nicht mehr auf `[Agent-PID]` verkürzen.
Zusammen mit einem aktuellen Projektkandidaten beweist die laufende
Editor-Session, dass der exakte Workspace existiert. Erst dann ist
`--reuse-window <exakter Pfad>` freigegeben.

## Sicherer letzter Rückfall

Kann kein Kanal das genaue Fenster beweisen, wird nicht navigiert. Der frühere
`ApplicationActivationChannel`, der ohne Berechtigung nur die Host-App nach
vorn holte, existiert nicht mehr: „App geöffnet, Fenster bitte wählen“ war ein
Fensterwechsel, den niemand verlangt hatte, und er brachte den Nutzer weg von
dem, woran er gerade arbeitete, ohne dem Klick näher zu kommen. Der Controller
filtert den Kanal deshalb auch dann heraus, wenn ein Build ihn mitliefern
würde.

Statt einer geratenen Aktivierung gibt es eine Meldung mit ausführbaren
Remedies: Berechtigung anfragen, Systemeinstellungen öffnen, erneut versuchen,
manuell wählen, ausdrücklich in neuem Fenster öffnen oder als gesehen
markieren. Nichts davon markiert etwas als gesehen. Es gibt damit weiterhin
keinen stillen Fehler und keinen geratenen Fenstersprung, jetzt aber auch
keine Ersatzbewegung mehr.

Ein bereits laufender Sprung endet, sobald ein neuer Klick ihn ablöst. Das
betrifft vor allem den AppleScript-Terminal-Kanal, dessen Skript bis zum Ende
lief und den Fokus noch auf den alten Tab zog, nachdem der Nutzer weitergeklickt
hatte; der Controller bricht die laufende Aktuation jetzt sofort ab.

<!-- BEGIN matrix (generiert) -->

Szenarien: 17. Gate: bestanden.

| Kennzahl | Wert | Sollwert |
|---|---:|---:|
| Entscheidungsgenauigkeit | 100.0 % | 100.0 % |
| Richtiges Fenster | 100.0 % | 100.0 % |
| Fehlaktivierung | 0.0 % | 0.0 % |
| Verweigerung bei Mehrdeutigkeit | 100.0 % | 100.0 % |
| Planner-Verweigerungen | 1 | – |

### Szenarien

| Szenario | Erwartet | Entschieden | Korrekt | Fehlaktivierung | Score | Gründe |
|---|---|---|:---:|:---:|---:|---|
| Ein Editorfenster, eine Session (`single-editor-window`) | unique | unique | ✓ | – | 135 | ancestorMatch, workspaceRootMatch, cwdWorktreeMatch, projectNameMatch, hostBundleIDMatch, freshFocus |
| Zwei Projekte, zwei Fenster (`two-projects-two-windows`) | unique | unique | ✓ | – | 125 | ancestorMatch, workspaceRootMatch, cwdWorktreeMatch, projectNameMatch, hostBundleIDMatch |
| Zwei gleichnamige Worktrees (`identical-worktrees`) | ambiguous | ambiguous | ✓ | – | 0 | – |
| Gleichnamige Worktrees, aber Prozessabstammung bekannt (`identical-worktrees-with-ancestry`) | unique | unique | ✓ | – | 70 | ancestorMatch, projectNameMatch, hostBundleIDMatch |
| Host beendet (`host-not-running`) | unbound | unbound | ✓ | – | 0 | – |
| PID wiederverwendet (`pid-reuse`) | unbound | unbound | ✓ | – | 0 | – |
| Bindung ist zu alt (`stale-capture`) | unique | unique | ✓ | – | 125 | ancestorMatch, workspaceRootMatch, cwdWorktreeMatch, projectNameMatch, hostBundleIDMatch |
| Terminal und Editor gleichzeitig offen (`terminal-and-editor`) | unique | unique | ✓ | – | 125 | ancestorMatch, workspaceRootMatch, cwdWorktreeMatch, projectNameMatch, hostBundleIDMatch |
| Antigravity IDE statt VS Code (`antigravity-window`) | unique | unique | ✓ | – | 125 | ancestorMatch, workspaceRootMatch, cwdWorktreeMatch, projectNameMatch, hostBundleIDMatch |
| Zwei Antigravity-Fenster im selben Projekt (`two-antigravity-same-project`) | ambiguous | ambiguous | ✓ | – | 0 | – |
| Nur ein fremdes Fenster offen (`foreign-host-only`) | unbound | unbound | ✓ | – | 0 | – |
| Fenster meldet die Session-ID selbst (`exact-session-id`) | unique | unique | ✓ | – | 140 | sessionIDMatch, projectNameMatch, hostBundleIDMatch |
| VS Code wie er real aussieht: eine PID, kein Pfad, nur Ordnernamen (`vscode-real-shape-distinct-names`) | unique | unique | ✓ | – | 70 | ancestorMatch, projectNameMatch, hostBundleIDMatch |
| Zwei Fenster desselben Editors, gleicher Ordnername (`vscode-real-shape-same-name`) | ambiguous | ambiguous | ✓ | – | 0 | – |
| Reale VS-Code-Form ohne Prozessabstammung (`vscode-real-shape-no-ancestry`) | ambiguous | ambiguous | ✓ | – | 0 | – |
| Gleicher Ordnername, aber Fenster-Locator vorhanden (`locator-closes-the-worktree-gap`) | unique | unique | ✓ | – | 100 | windowLocatorMatch, projectNameMatch, hostBundleIDMatch |
| Terminal: TTY trennt zwei gleiche Fenster (`tty-identifies-the-terminal-tab`) | unique | unique | ✓ | – | 90 | ttyMatch, projectNameMatch, hostBundleIDMatch |

<!-- END matrix (generiert) -->

## Reale Messung (Stufe B, 28.–29. Juli 2026)

```
AISM_NAV_LAB=1 swift test --filter NavigationLiveHarnessTests
```

| Messung | Ergebnis |
|---|---|
| AX raiseOnly, Terminal 2.15 | 6/6 verifiziert, Median 158 ms |
| AX raiseAndFocus, Terminal 2.15 | 6/6 verifiziert, Median 167 ms |
| AX raiseOnly, VS Code 1.130 | 0/4, Ursache `raiseFailed` |
| AX raiseAndFocus, VS Code 1.130 | 0/4, Ursache `raiseFailed` |
| Editor-CLI, VS Code 1.130 | 2/2 akzeptiert; erneuter Mehrfensterlauf ohne zuverlässigen Zielwechsel |
| AXRaise auf denselben Fenstern | 0/2 |
| Accessibility-Fenstermenü | als Fallback im vollen Pfad 2/2 |
| AppleScript Terminal über `tty` | 3/3 getroffen, unbekanntes TTY → „not-found" |
| **Voller Klickpfad, VS Code** | nach CLI-Versuch, Fenstermenü-Fallback und WindowServer/AX-Tokenabgleich **2/2 exakt verifiziert** |
| Gemeldete VS-Code-Fenster | vorher 21 (davon 11 geschlossene Geister), jetzt 2 echte |

Die Harness öffnet ausschließlich eigene Fenster in Temp-Verzeichnissen mit
einem Zufallstoken im Namen und schließt sie über deren Schließen-Knopf, nicht
über `terminate()`: ein VS-Code-Fork öffnet neue Fenster im bereits laufenden
Prozess.

## Warum der Kanalbeleg allein nicht reichte

Ein erfolgreicher Prozessabschluss sagt nur, dass ein Kanal seinen Befehl
abgegeben hat. Der erneute Lauf zeigte, dass der CLI-Exit sogar dann grün sein
kann, wenn ein anderes Fenster derselben App vorn bleibt. Deshalb verbindet
die Registry jetzt die stabile WindowServer-Fensternummer mit dem später
fokussierten AX-Element. VS Code kann dabei den Volltitel
`Willkommen — Projekt` als bloßes `Projekt` melden; normalisiert wird nur dann,
wenn dieser Projektname im Prozess eindeutig ist.

Tragende Entscheidung: Eine vom Host aufgelöste Adresse ist nur dann ein
exakter Kanal, wenn vorher das konkrete bestehende Ziel belegt ist. Eine bloße
App-Aktivierung oder ein gleichnamiger Ordner genügt nicht und markiert niemals
seen. Details in der
[Lab-README](../../Experiments/WindowNavigation/README.md).

## Offene Punkte der Recherche, hier beantwortet

| Frage | Befund |
|---|---|
| Verhält sich `NSRunningApplication.activate()` aus einer `nonactivating`-App zuverlässig? | Auf Terminal ja (6/6). Für den Fall der Verweigerung ist `kAXFrontmostAttribute` als Rückfall implementiert. |
| Ist die unvollständige Raise-Sequenz die Ursache für „falsches Fenster vorn"? | **Nein.** Auf Terminal war die alte Sequenz bereits perfekt, auf VS Code scheitern beide gleich. Die empfohlene Ergänzung bleibt, weil sie messbar nicht schadet. |
| Setzt Cursor `VSCODE_IPC_HOOK_CLI` unter demselben Namen? | Auf dieser Maschine nicht prüfbar, Cursor ist deinstalliert. VS Code und Antigravity IDE referenzieren die Variable beide in ihrem Workbench-Bundle. |
| Hat Ghostty eine Remote-Control-Schnittstelle? | Offen, nicht installiert. |
| Welche Deep Links bietet Warp? | Offen, nicht installiert. |
| Verhalten von `AXRaise` unter Stage Manager | Offen, nicht gemessen. |
| Wird eine Sandbox-App mit `com.apple.security.automation.apple-events` akzeptiert? | Offen, Store-Variante ist nicht im Scope. |

## Distribution

Der Editor-CLI-Versuch kommt ohne TCC-Berechtigung aus, zählt im Produkt aber
erst nach exakter Zielverifikation; reine App-Aktivierung ist kein
Navigationskanal. Der aktuell zuverlässige VS-Code-Fenstermenüpfad braucht
Bedienungshilfen. Fremde WindowServer-Titel können zusätzlich von
Bildschirmaufnahme abhängen; diese Freigabe wird erst nach erfolgloser freier
Auflösung angefragt. AppleScript benötigt separat Automation.

## Reproduktion

```sh
swift test --filter NavigationBenchmarkTests

# Matrix erzeugen UND dieses Dokument aktualisieren
scripts/update-navigation-report.sh

# Reale Stufe, öffnet und schließt eigene Fenster
AISM_NAV_LAB=1 swift test --filter NavigationLiveHarnessTests
```

Details zur Fixture-Aufzeichnung und zu den Sicherheitsregeln der realen Stufe:
[`Experiments/WindowNavigation/README.md`](../../Experiments/WindowNavigation/README.md).
