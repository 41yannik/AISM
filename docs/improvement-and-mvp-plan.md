# AISessionMonitor — Verbesserungs-, Optimierungs- und MVP-Plan

> **Status:** Architektur- und Umsetzungs-Blueprint — **historisch**
>
> **Stand:** 20. Juli 2026
>
> **Hinweis:** Dieser Plan beschreibt den Audit-Stand vom 20. Juli 2026 und die damals empfohlene Zielarchitektur. Modulnamen und Einordnungen (z. B. „technische Alpha", `EventContract`/`AdapterKit`) sind überholt; verbindlich sind die [Roadmap](roadmap.md), die [Architektur-Übersicht](architecture/overview.md) und die [technische Baseline](release/current-technical-baseline.md).
>
> **Zielgruppe:** Produktentwicklung, Architektur, QA und Release Engineering
>
> **Geltungsbereich:** bestehende Swift-Codebase, geplante Accessibility-Integration, Cursor-Adapter, Produktisierung und erstes öffentlich nutzbares MVP

Dieses Dokument konsolidiert die Bestandsanalyse der gesamten Codebase und ihrer bisherigen Planungsdokumente. Es beschreibt nicht nur Auffälligkeiten, sondern übersetzt sie in eine belastbare Zielarchitektur, priorisierte Arbeitspakete, konkrete Umsetzungsvorschläge, Tests und messbare Abnahmekriterien.

Der zentrale Befund lautet: Die Codebase besitzt bereits einen guten technischen Kern, ist aber noch eine **technische Alpha** und kein auslieferbares Produkt. Pure Reducer-Logik, Actor-Isolation, lokaler Unix-Socket, strukturelle Datenschutzgrenzen und die vorhandene Testsuite sind ein starkes Fundament. Vor dem Ausbau der Accessibility-Korrelation müssen jedoch einige P0-Probleme in Event-Reihenfolge, Wiederanlauf, Persistenz, Lifecycle und Distribution gelöst werden.

---

## Inhaltsübersicht

1. [Produktziel und klare Nicht-Ziele](#1-produktziel-und-klare-nicht-ziele)
2. [Bestandsaufnahme](#2-bestandsaufnahme)
3. [Leitprinzipien der Zielarchitektur](#3-leitprinzipien-der-zielarchitektur)
4. [Priorisierte Befundübersicht](#4-priorisierte-befundübersicht)
5. [P0: Korrektheit und Datenintegrität](#5-p0-korrektheit-und-datenintegrität)
6. [P0: Persistenz, Single Writer und Wiederanlauf](#6-p0-persistenz-single-writer-und-wiederanlauf)
7. [P0: Produktpaket, Signierung und stabile Identität](#7-p0-produktpaket-signierung-und-stabile-identität)
8. [P1: Evidenzmodell und Source Fusion](#8-p1-evidenzmodell-und-source-fusion)
9. [P1: Lifecycle und Reconciliation](#9-p1-lifecycle-und-reconciliation)
10. [P1: Accessibility und Korrelation](#10-p1-accessibility-und-korrelation)
11. [P1: Provider- und Host-Adapter](#11-p1-provider--und-host-adapter)
12. [P1: App-, UI- und Bedienungsqualität](#12-p1-app--ui--und-bedienungsqualität)
13. [P1: Hook-Vertrag und Installer](#13-p1-hook-vertrag-und-installer)
14. [P1: IPC- und Server-Hardening](#14-p1-ipc--und-server-hardening)
15. [P1: Datenschutz und Sicherheit](#15-p1-datenschutz-und-sicherheit)
16. [P2: Performance und Beobachtbarkeit](#16-p2-performance-und-beobachtbarkeit)
17. [P2: Teststrategie und Qualitätssicherung](#17-p2-teststrategie-und-qualitätssicherung)
18. [P2: Repository-, Dokumentations- und Release-Reife](#18-p2-repository--dokumentations--und-release-reife)
19. [Empfohlene Zielarchitektur](#19-empfohlene-zielarchitektur)
20. [Neu geordnete Umsetzungsphasen](#20-neu-geordnete-umsetzungsphasen)
21. [Definition des ersten MVP](#21-definition-des-ersten-mvp)
22. [Priorisierter Backlog](#22-priorisierter-backlog)
23. [Risiken und Architekturentscheidungen](#23-risiken-und-architekturentscheidungen)
24. [Die nächsten zehn konkreten Schritte](#24-die-nächsten-zehn-konkreten-schritte)
25. [Erfolgsmessung](#25-erfolgsmessung)

---

## 1. Produktziel und klare Nicht-Ziele

### 1.1 Produktziel

AISessionMonitor soll eine lokale macOS-Menüleisten-App sein, die laufende und kürzlich beendete AI-Coding-Sessions zuverlässig darstellt. Sie beantwortet in wenigen Sekunden vier Fragen:

1. **Welche AI-Sessions existieren gerade?**
2. **Welche Session arbeitet, wartet auf Eingabe oder ist fehlgeschlagen?**
3. **In welchem Host-Fenster befindet sich die Session?**
4. **Kann dieses Fenster sicher und nachvollziehbar in den Vordergrund gebracht werden?**

Die App soll Statusinformationen möglichst exakt aus Provider-Ereignissen beziehen und Window-/Focus-Informationen ergänzend aus macOS Accessibility. Sie darf nicht so tun, als sei eine heuristisch erkannte Information exakt.

### 1.2 Wesentliche Produktversprechen

- **Lokal:** keine Cloud-Abhängigkeit und keine Telemetrie im MVP.
- **Datensparsam:** keine Prompt- oder Antwortinhalte; keine dauerhafte Speicherung vollständiger Fenstertitel.
- **Verlässlich:** kein falsches „arbeitet noch“ nach Restart, Sleep oder Prozessende.
- **Nachvollziehbar:** Herkunft, Frische und Unsicherheit eines Status sind intern modelliert und in Diagnostics erklärbar.
- **Sicher bedienbar:** bei mehrdeutiger Window-Zuordnung wird niemals automatisch das falsche Fenster aktiviert.
- **Installierbar:** signierte, notarized `.app` mit stabiler Bundle-ID, sauberem Hook-Lifecycle und optionalem Login-Start.

### 1.3 Nicht-Ziele des ersten MVP

- Prompt- oder Antwortverlauf anzeigen
- AI-Sessions fernsteuern, starten, fortsetzen, Prompts einspeisen oder automatisch beantworten ([ADR-025](architecture/adr-025-session-launch-from-the-deck.md) ist seit 2026-10-23 abgelehnt)
- Remote-Dashboard, Account-System oder Cloud-Synchronisierung
- Nutzerverhalten messen oder Telemetrie versenden
- beliebig viele Provider und Host-Apps schon in Version 1 unterstützen
- automatische Aktionen bei Fehlern oder Eingabeanforderungen
- eine allgemeine Terminal- oder Prozessverwaltung ersetzen

Diese Begrenzung ist wichtig: Der Produktwert des MVP entsteht durch **korrekten Status, klare Aufmerksamkeit und verlässliche Navigation**, nicht durch maximale Integrationsbreite.

---

## 2. Bestandsaufnahme

### 2.1 Was bereits gut funktioniert

Die aktuelle Implementierung besitzt mehrere architektonisch wertvolle Eigenschaften:

- SwiftPM-Module trennen Domain, Persistence, Relay, Server, Host, App-Core und AppKit-Oberfläche.
- `DomainCore.Reducer` ist weitgehend pure Logik und dadurch gut testbar.
- `SessionStore` kapselt mutierbaren Zustand als Actor.
- `AppModel` hält UI-relevante Mutation auf dem Main Actor.
- Hook-Nachrichten werden strukturiert und ohne Prompt-/Antwortinhalt transportiert.
- Der Unix-Socket ist lokal und mit restriktiven Dateirechten angelegt.
- Offline-Relay-Verhalten ist schnell und soll den aufrufenden Provider nicht blockieren.
- Status, Aufmerksamkeit, Confidence und Lifecycle sind bereits als getrennte Dimensionen gedacht.
- Die bestehende Testsuite läuft zum Audit-Zeitpunkt vollständig durch.

Das ist ein besserer Ausgangspunkt als ein monolithischer Prototyp. Die nachfolgenden Maßnahmen sollen diese Trennung schärfen, nicht verwerfen.

### 2.2 Derzeitiger Datenfluss

```mermaid
flowchart LR
    H[Claude Code Hooks] --> R[aism relay]
    R -->|NDJSON / Unix Socket| S[EventSocketServer]
    S --> SS[SessionStore Actor]
    SS --> RED[Pure Reducer]
    RED --> P[MonitorState Persistence]
    SS --> STREAM[AsyncStream Snapshots]
    STREAM --> AM[AppModel @MainActor]
    AM --> VM[UIModel]
    VM --> UI[AppKit Menu Bar + Panel]
```

Dieser Fluss ist grundsätzlich sinnvoll. Sein größtes aktuelles Problem liegt zwischen Socket und Store: Die Verarbeitung wird in unstrukturierten Tasks angestoßen und besitzt damit keine garantierte FIFO-Reihenfolge.

### 2.3 Reifegradbewertung

| Bereich | Aktueller Stand | Ziel für MVP | Bewertung |
|---|---|---|---|
| Domain-Modell | gute Basis, aber source-fusion zu grob | Evidenz + Projektion + Migration | Gelb |
| Event-Ingestion | funktional, nicht deterministisch | FIFO, versioniert, validiert | Rot |
| Persistence | atomar gedacht, Fehler unsichtbar | migrierbar, beobachtbar, single-writer | Rot |
| Lifecycle | Restart-Stale teilweise vorhanden | Sleep/Wake/Prozess-Reconciliation | Rot |
| Hook-Integration | Kernereignisse vorhanden | aktueller Hook-Vertrag + Gesundheitsstatus | Gelb |
| Accessibility | noch nicht umgesetzt | sicherer Cursor-Vertical-Slice | Rot |
| App/UI | Menüleisten-Prototyp vorhanden | Onboarding, Settings, echte Navigation | Gelb |
| Packaging | CLI-Executable | signierte/notarized `.app` | Rot |
| Tests | gute Unit-Basis | Integration, E2E, AX und Release-Smoke | Gelb |
| Dokumentation | umfangreiche Grunddokumente | umsetzbare Specs, ADRs, Operations | Gelb |

### 2.4 Warum das Produkt noch kein MVP ist

Der aktuelle Stand kann Hook-Ereignisse empfangen und anzeigen. Ein Nutzer kann die App aber noch nicht als stabiles Produkt installieren, berechtigen, beim Login starten, zuverlässig über Sleep/Restart hinweg verwenden oder durch Klick zur richtigen Cursor-Session navigieren. Außerdem können gleichzeitige Ereignisse aufgrund der aktuellen Zeit- und Task-Semantik den Zustand zurückdrehen.

Die korrekte Einordnung lautet deshalb:

> **Starker technischer Alpha-Kern, aber noch kein end-to-end validiertes MVP.**

---

## 3. Leitprinzipien der Zielarchitektur

### 3.1 Fakten, Evidenz und Darstellung trennen

Ein Hook-Ereignis, ein AX-Fenster und ein UI-Status sind nicht dasselbe:

- **Fakt/Evidenz:** „Claude Hook `Stop` für Session X wurde um T empfangen.“
- **Korrelation:** „Session X gehört wahrscheinlich zu Cursor-Fenster Y.“
- **Projektion:** „Session X wird als fertig und ungesehen dargestellt.“
- **Aktion:** „Fenster Y wurde aktiviert und die Navigation verifiziert.“

Jede Schicht braucht einen eigenen Typ und klar definierte Übergänge. Dadurch lässt sich verhindern, dass eine schwache Heuristik unbemerkt einen exakten Status überschreibt.

### 3.2 Single Writer, deterministische Reihenfolge

Jede Mutation am Monitorzustand muss über genau eine geordnete Ingestion-Pipeline laufen. Ein Socket-Worker darf dekodieren und validieren, aber nicht eigenständig nebenläufig Reducer-Aufrufe starten.

### 3.3 Explizite Unsicherheit

`unknown`, `ambiguous`, `stale` und `unavailable` sind Produktzustände, keine Fehler, die in Logs versteckt werden. Sie müssen im Modell, in Diagnostics und gegebenenfalls in der Oberfläche darstellbar sein.

### 3.4 Capability statt App-Name

Adapter sollen nicht nur auf Bundle-IDs prüfen, sondern Fähigkeiten deklarieren:

- kann Fenster aufzählen
- kann Tabs unterscheiden
- kann Fokus erkennen
- kann ein bestimmtes Ziel anheben
- kann Projekt-/Workspace-Metadaten liefern
- benötigt Accessibility oder zusätzliche provider-spezifische Schnittstellen

Das erlaubt kontrolliertes Degradieren, wenn sich Cursor oder macOS ändern.

### 3.5 Stable Identity vor Permissions

Accessibility-Berechtigungen und Login-Items hängen an einer stabilen App-Identität. Die `.app`, Bundle-ID und Signierung müssen deshalb vor der produktiven AX-Integration feststehen.

### 3.6 Privacy by construction

Die Architektur soll sensible Inhalte gar nicht erst aufnehmen. Wo externe APIs vollständige Titel oder Texte liefern, werden diese nur flüchtig verarbeitet, sofort normalisiert und nicht persistiert oder ungefiltert protokolliert.

### 3.7 Beobachtbare Degradation

Ein Ausfall soll nicht in scheinbar gesunden Daten enden:

- Persistence-Fehler → sichtbarer Health-Zustand
- Hooks unvollständig → Onboarding/Diagnostics zeigt „teilweise installiert“
- AX entzogen → Navigation deaktiviert mit verständlicher Ursache
- Korrelation mehrdeutig → Kandidaten/Gründe in Diagnostics, keine automatische Aktivierung
- Prozess nicht auffindbar → Session zunächst stale, später geschlossen

---

## 4. Priorisierte Befundübersicht

| ID | Priorität | Befund | Auswirkung | Zielmaßnahme |
|---|---:|---|---|---|
| COR-01 | P0 | Unstrukturierte Tasks können Events umordnen | Status-Rewind, falsche Aufmerksamkeit | FIFO-Ingestion + Sequenzierung |
| COR-02 | P0 | ISO-8601-Wire-Zeit verliert Subsekunden | gleichzeitige Events nicht ordnbar | Epoch-Mikrosekunden oder fractional ISO |
| REC-01 | P0 | Restart-Stale wird nicht persistiert | CLI und laufende App widersprechen sich | Bootstrap-Recovery vor Listen persistieren |
| PER-01 | P0 | Save-Fehler werden verschluckt | Nutzer glaubt an persistierten Zustand | Persistence Health + Fehlerpropagation |
| DST-01 | P0 | keine stabile `.app`-/Signierungsidentität | AX, Login-Start und Release nicht belastbar | Packaging-Foundation vor AX |
| MOD-01 | P1 | jede Quelle kann `confidence = exact` setzen | Heuristik überschreibt exakte Hooks | evidenzbasierte Source-Fusion |
| LIF-01 | P1 | Sleep/Wake und verlorenes SessionEnd fehlen | dauerhaft falsches „working“ | Lifecycle Coordinator + Reconciliation |
| AX-01 | P1 | kein sicheres Window-Correlation-Modell | falsches Fenster könnte aktiviert werden | Kandidatenbewertung + Ambiguity Policy |
| HOK-01 | P1 | Hook-Liste/Installer nicht vollständig aktuell | Fehler- und CWD-Signale fehlen | Hook Contract aktualisieren |
| SRV-01 | P1 | Lock hängt nur am Socket-Pfad | zwei Hosts können dieselbe State-Datei schreiben | State-basierter Single-Writer-Lock |
| SRV-02 | P1 | Shutdown nicht als Barrier modelliert | alte Clients schreiben in neuen Host | geordneter, idempotenter Shutdown |
| UI-01 | P1 | Panelöffnung markiert Sessions pauschal gesehen | ungesehene Aufmerksamkeit geht verloren | Seen nur nach verifizierter Interaktion |
| UI-02 | P1 | Hotkey ist nicht vollständig konfigurierbar | versteckte oder kollidierende Funktion | Settings + Validierung + Rebinding |
| INS-01 | P1 | Hook-Status ist nur boolesch | teilweise Installation bleibt unsichtbar | missing/partial/complete/disabled |
| SEC-01 | P1 | State-/Panel-Dateirechte nicht garantiert | lokale Metadaten unnötig exponiert | `0600`, Elternverzeichnis `0700` |
| OBS-01 | P2 | Diagnostics bildet Gesundheit unvollständig ab | Fehleranalyse schwierig | strukturierter Health Snapshot |
| DOC-01 | P2 | spätere Pläne sind keine ausführbaren Specs | Implementierungsrisiko und Drift | Plan-Spezifikationen + ADRs |
| REL-01 | P2 | kein CI-/Release-Pfad | nicht reproduzierbare Builds | CI, Archive, Sign, Notarize, Smoke |

P0 blockiert den Ausbau. P1 blockiert das MVP. P2 muss überwiegend vor dem ersten externen Release abgeschlossen sein, kann aber teilweise parallelisiert werden.

---

## 5. P0: Korrektheit und Datenintegrität

### 5.1 Event-Reihenfolge ist derzeit nicht garantiert

#### Problem

`EventSocketServer.processLine` startet für gültige Events einen unstrukturierten `Task`, der anschließend `SessionStore.apply` aufruft. Der Actor serialisiert zwar einzelne Aufrufe, garantiert aber nicht, dass konkurrierend erzeugte Tasks in Erzeugungsreihenfolge eintreffen.

Zusätzlich nutzt der Relay-Encoder aktuell ISO-8601 ohne verlässlich erhaltene Subsekunden. Zwei in derselben Sekunde beobachtete Events können deshalb denselben Zeitstempel besitzen. Der Reducer verwirft nur Events mit `observedAt < lastObservedAt`; ein gleich datiertes, verspätet eintreffendes Event darf den neueren Zustand wieder überschreiben.

#### Beispiel

```text
10:15:30.100 UserPromptSubmit -> working
10:15:30.800 Stop             -> finished

Wire-Darstellung beider Events: 10:15:30Z
Verarbeitung durch Tasks: Stop, danach UserPromptSubmit
Ergebnis: Session erscheint wieder als working
```

Das ist ein Produktfehler, weil die UI einen falschen Live-Zustand anzeigen kann.

#### Zielbild

```mermaid
flowchart LR
    C1[Socket Client A] --> D[Decode + Validate]
    C2[Socket Client B] --> D
    D --> Q[Bounded FIFO Ingestion Queue]
    Q --> SEQ[Assign monotonic ingestSequence]
    SEQ --> STORE[SessionStore.apply envelope]
    STORE --> SAVE[Persist]
    SAVE --> PUB[Publish Snapshot]
```

#### Verbesserungsansatz

1. `WireEvent` erhält eine neue, versionierte Zeitrepräsentation:
   - bevorzugt `observedAtUnixMicros: Int64`, oder
   - alternativ ISO-8601 mit verpflichtenden Fractional Seconds.
2. Der Host weist jedem akzeptierten Event eine monotone `ingestSequence` zu.
3. Alle dekodierten Events gehen in genau eine geordnete, begrenzte Queue.
4. Nur der Queue-Consumer ruft `SessionStore.apply` auf.
5. Die Ordnungsregel wird explizit:
   - primär valide Provider-/Observed-Time,
   - sekundär Host-Ingest-Sequence,
   - bei provider-spezifischer Sequenz bevorzugt diese.
6. `EventEnvelope` trennt Wire-Daten von Host-Metadaten:

```swift
struct EventEnvelope: Sendable {
    let event: WireEvent
    let receivedAt: ContinuousClock.Instant
    let wallClockReceivedAt: Date
    let ingestSequence: UInt64
    let peer: PeerIdentity?
}
```

7. Bei Queue-Überlast darf nicht still verworfen werden. Diagnostics muss `backpressure`, `droppedEvents` und `lastDropReason` zeigen. Für die geringe erwartete Last reicht eine kleine bounded Queue mit großzügigem Grenzwert.

#### Tests und Abnahme

- 1.000 Events aus mehreren parallelen Socket-Verbindungen ergeben reproduzierbar dieselbe Projektion.
- Zwei Events innerhalb derselben Millisekunde werden über Sequenz/Tie-Breaker korrekt geordnet.
- `working -> finished` kann durch ein älteres oder gleich datiertes späteres Event nicht zurückgedreht werden.
- Test mit künstlich verzögertem Store-Aufruf reproduziert den alten Fehler und verifiziert die Korrektur.
- Wire-v1 wird während einer kurzen Migration entweder gelesen oder mit klarer Diagnose abgelehnt; kein stilles Fehlinterpretieren.

### 5.2 Protokollversionierung und Eingabevalidierung

#### Problem

Ein lokaler Socket ist kein Grund, Eingaben als vertrauenswürdig zu behandeln. Jeder Prozess desselben Nutzers kann versuchen, Nachrichten zu senden. Außerdem erschwert ein unversionierter Vertrag spätere Migrationen.

#### Verbesserungsansatz

- `schemaVersion` verpflichtend machen.
- Provider auf bekannte Werte begrenzen.
- Session-ID, Projektname, CWD und optionale Metadaten mit Maximalgrößen versehen.
- leere IDs und Strings mit Steuerzeichen ablehnen.
- Zeitstempel nur innerhalb eines definierten Fensters akzeptieren; extreme Zukunfts-/Vergangenheitswerte markieren oder auf Host-Zeit degradieren.
- Prozess-/Ancestor-Listen in Länge und Tiefe begrenzen.
- dekodierte, validierte und angewendete Events getrennt zählen.
- unbekannte Felder für Vorwärtskompatibilität tolerieren, unbekannte Event-Typen aber sichtbar diagnostizieren.

#### Abnahme

- Fuzz- und Boundary-Tests für übergroße Strings, tiefe JSON-Strukturen, ungültige Enums, negative PIDs und extreme Zeitwerte.
- Eine invalide Nachricht verändert niemals State und blockiert keine nachfolgenden gültigen Nachrichten.

---

## 6. P0: Persistenz, Single Writer und Wiederanlauf

### 6.1 Restart-Zustand muss auf Disk und im Host identisch sein

#### Problem

Beim Start markiert `SessionStore` zuvor aktive Sessions im Speicher als stale, persistiert diese Recovery-Projektion aber nicht unmittelbar. `aism status` liest bei erreichbarem Socket weiterhin die alte Datei und kann deshalb „exact live working“ melden, während der laufende Store dieselbe Session schon als stale behandelt.

#### Ziel

Nach jedem Host-Start existiert genau ein autoritativer Zustand. CLI, App-UI und Diagnostics dürfen sich nicht widersprechen.

#### Verbesserungsansatz

**Kurzfristig:**

1. State laden und migrieren.
2. alle zuvor live geglaubten Sessions mit `recoveryReason = appRestart` stale markieren.
3. Recovery-Zustand erfolgreich persistieren.
4. erst danach Socket zum Listening freigeben.

**Langfristig robuster:**

- Der laufende Host bietet einen read-only Status-Request über eine kleine IPC-Control-Schnittstelle.
- `aism status` fragt zuerst den Host-Snapshot ab.
- Nur wenn der Host nicht erreichbar ist, liest die CLI eine read-only Disk-Repräsentation und kennzeichnet sie als offline snapshot.

Damit ist „Socket erreichbar“ nicht länger ein indirekter Beweis dafür, dass die Datei aktuell ist.

#### Abnahme

- Nach Live-State, hartem Prozessende und Neustart melden App und CLI sofort denselben stale-Zustand.
- Der neue Host nimmt erst Events an, nachdem die Recovery-Persistenz erfolgreich war.
- Bei nicht beschreibbarer State-Datei startet der Host nicht scheinbar gesund, sondern zeigt einen klaren Fehlerzustand.

### 6.2 Persistence Health statt verschluckter Fehler

#### Problem

Save-Fehler werden aktuell nicht bis zur UI transportiert. Das gefährdet Restart-Verhalten und vermittelt falsche Sicherheit.

#### Zielmodell

```swift
enum PersistenceHealth: Equatable, Sendable {
    case healthy(lastSuccessfulWrite: Date)
    case degraded(lastSuccessfulWrite: Date?, error: PersistenceIssue)
    case unavailable(error: PersistenceIssue)
}
```

`PersistenceIssue` soll eine redigierte Kategorie enthalten, etwa `permissionDenied`, `diskFull`, `encodingFailed`, `atomicReplaceFailed` oder `migrationFailed`; sensible Pfade oder Inhalte gehören nicht ungefiltert in UI/Logs.

#### Verbesserungsansatz

- `save` wirft typisierte Fehler.
- `SessionStore` aktualisiert atomar State und Persistence Health.
- Ein fehlgeschlagener Save wird nicht als „persisted event“ gezählt.
- UI zeigt ein dezentes Warnsymbol; Diagnostics erklärt Ursache und letzte erfolgreiche Speicherung.
- Wiederholungen erhalten begrenztes Backoff; dauerhaftes Busy-Looping ist ausgeschlossen.
- No-op-Änderungen werden nicht geschrieben.
- häufige interne Änderungen wie `markSeen` können als ein Batch persistiert werden.

### 6.3 Migration statt pauschaler Korruptionsbehandlung

#### Problem

Eine unbekannte Schema-Version wird faktisch wie eine beschädigte Datei behandelt. Das verhindert saubere Upgrades. Außerdem mutiert `load()` derzeit den Dateibaum, indem es korrupte Dateien verschiebt. Eine ältere `aism status`-Binary könnte so eine Datei des laufenden neueren Hosts quarantänen.

#### Verbesserungsansatz

- Zwei getrennte APIs:

```swift
func inspect() throws -> PersistedStateInspection   // strikt read-only
func loadForWriter() throws -> LoadedState           // darf migrieren/quarantänen
```

- explizite `StateMigrator`-Kette, zunächst `v1 -> v2`.
- unbekannte **neuere** Version: nicht anfassen, verständlich „requires newer app“ melden.
- echte Decode-Korruption: nur der autorisierte Writer quarantäniert.
- Backup-Namen mit Nanosekunden oder UUID statt Sekundengenauigkeit.
- Fehler beim Verschieben nicht verschlucken.
- Dateirechte nach jeder Erzeugung/Ersetzung auf `0600`, State-Verzeichnis auf `0700` prüfen.
- Migrations-Fixtures dauerhaft im Test-Bundle behalten.

### 6.4 Single-Writer-Lock am autoritativen Zustand

#### Problem

Der Host-Lock ist nur an den Socket-Pfad gebunden. Zwei Prozesse mit unterschiedlichen Socket-Pfaden können dieselbe State-Datei nutzen und sich gegenseitig überschreiben.

#### Verbesserungsansatz

- Lock aus dem kanonischen State-Pfad ableiten.
- optional zusätzlich Socket-spezifischen Lock halten.
- Symlinks und relative Pfade vor Locking kanonisieren.
- der Lock umfasst die komplette Writer-Lebensdauer einschließlich finalem Persist und Socket-Drain.
- zweiter Host beendet sich mit einem diagnostischen, nicht destruktiven Fehler.

---

## 7. P0: Produktpaket, Signierung und stabile Identität

### 7.1 Warum Packaging vor Accessibility kommen muss

macOS bindet Accessibility-Vertrauen, Login-Item-Registrierung und Teile des Sicherheitsmodells an die Identität einer App. Ein wechselnder SwiftPM-Build-Pfad ist keine belastbare Produktidentität. Wird AX zuerst gegen Debug-Binaries entwickelt, entstehen später schwer nachvollziehbare Berechtigungsprobleme und doppelte TCC-Einträge.

### 7.2 Zielartefakte

- `AISessionMonitor.app` als reguläres macOS-App-Bundle
- stabile Reverse-DNS Bundle-ID
- `LSUIElement = true` für Menüleistenbetrieb ohne Dock-Icon, soweit im Produkt gewünscht
- semantische App-Version plus monotone Build-Nummer
- App Icon und minimale About-Metadaten
- Developer-ID-Signierung mit Hardened Runtime
- Notarisierung und Stapling
- DMG oder PKG mit klarer Installationsanweisung
- unveränderlicher, innerhalb des App-Bundles befindlicher Relay-Pfad
- reproduzierbarer Release-Workflow

### 7.3 Distribution-Entscheidung

Für das MVP ist eine direkte, notarized Developer-ID-Distribution voraussichtlich passender als der Mac App Store. Accessibility-Zugriff sowie die verwaltete Änderung von `~/.claude/settings.json` passen schlecht zu einem stark gesandboxten Store-Modell. Diese Annahme muss als ADR dokumentiert und mit einem signierten Prototyp validiert werden.

Offizielle Referenzen:

- [Protecting user data with App Sandbox](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox)
- [Creating distribution-signed code for the Mac](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)
- [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)

### 7.4 Login-Start

- `SMAppService.mainApp` verwenden.
- Opt-in über Settings; keine heimliche Aktivierung.
- aktuellen Status (`enabled`, `requiresApproval`, `notRegistered`, Fehler) anzeigen.
- System-Settings-Deep-Link anbieten, falls Nutzerfreigabe erforderlich ist.
- Registrierung und Deregistrierung idempotent testen.

### 7.5 Upgrade- und Uninstall-Vertrag

Ein Produkt-Upgrade darf Hooks nicht auf einen veralteten oder zufälligen Build-Pfad zeigen lassen.

Empfohlener Vertrag:

1. Hook-Kommandos verweisen auf den stabilen Pfad im installierten `.app`-Bundle oder einen kontrolliert installierten Helper.
2. Beim App-Start wird die aktuelle Installation gegen diesen Pfad geprüft.
3. Upgrade erhält State und Nutzer-Settings.
4. Uninstall kann eigene Hook-Einträge entfernen, ohne fremde Claude-Konfiguration zu verändern.
5. Ein „Repair Integration“-Befehl stellt nur verwaltete Einträge wieder her.

### 7.6 Abnahmekriterien

- Download auf einem sauberen unterstützten macOS-Gerät öffnet ohne Gatekeeper-Warnung für unbekannte/ungültige Signatur.
- AX-Zustimmung bleibt über normale App-Neustarts und Updates erhalten.
- Login-Start startet genau eine Instanz.
- Upgrade bewahrt State, Settings und Hook-Integration.
- vollständige Deinstallation ist dokumentiert und verändert keine fremden Hooks.

---

## 8. P1: Evidenzmodell und Source Fusion

### 8.1 Problem des aktuellen Confidence-Modells

Der Reducer kann bei Statusupdates pauschal `confidence = exact` setzen, unabhängig davon, ob die Information aus einem strukturierten Hook oder einer heuristischen AX-Beobachtung stammt. Das wird mit mehreren Quellen gefährlich: Eine schwächere Beobachtung könnte einen frischen, exakten Hook-Status überschreiben.

### 8.2 Ziel: Evidenz speichern, effektiven Zustand projizieren

Statt einen einzigen Status direkt zu mutieren, werden Quellen getrennt erfasst:

```swift
struct SessionEvidence: Codable, Sendable {
    var providerStatus: ProviderStatusEvidence?
    var liveness: LivenessEvidence?
    var attention: AttentionEvidence?
    var windowBinding: WindowBindingEvidence?
    var metadata: MetadataEvidence
}

struct ProviderStatusEvidence: Codable, Sendable {
    var activity: Activity
    var source: ProviderSource
    var observedAtMicros: Int64
    var ingestSequence: UInt64
    var confidence: EvidenceConfidence
}

struct WindowBindingEvidence: Codable, Sendable {
    var resolution: WindowResolution
    var source: WindowSource
    var evaluatedAtMicros: Int64
    var expiresAtMicros: Int64
}
```

Eine pure `SessionProjector`-Funktion berechnet daraus die UI-Sicht:

```swift
func project(_ evidence: SessionEvidence, now: Date) -> EffectiveSession
```

### 8.3 Prioritäts- und Frischeregeln

Empfohlene Grundregeln:

1. frischer strukturierter Provider-Hook schlägt heuristischen AX-Status.
2. AX beschreibt primär Window-Binding, Fokus und ergänzende Liveness, nicht Provider-Aktivität.
3. alte Evidenz verliert über definierte TTLs an Verbindlichkeit.
4. ein explizites terminales Provider-Event wird nicht durch bloße Prozessanwesenheit wieder zu `working`.
5. Prozessende kann Liveness widerlegen, aber nicht rückwirkend den letzten Provider-Status erfinden.
6. heuristische Textklassifikation wird nie als `exact` markiert.
7. Konflikte werden in Diagnostics sichtbar und deterministisch aufgelöst.

### 8.4 Vorgeschlagenes State-Schema v2

```swift
struct MonitorStateV2: Codable, Sendable {
    let schemaVersion: Int
    var sessions: [SessionID: SessionRecordV2]
    var host: HostMetadata
}

struct SessionRecordV2: Codable, Sendable {
    var identity: SessionIdentity
    var evidence: SessionEvidence
    var effective: EffectiveSession
    var history: BoundedEventHistory
}

struct SessionIdentity: Codable, Sendable {
    var provider: ProviderID
    var providerSessionID: String
    var project: ProjectIdentity?
    var process: ProcessIdentity?
}

struct ProcessIdentity: Codable, Sendable {
    var pid: Int32
    var startTimeMicros: Int64
    var bundleID: String?
}
```

`PID` allein reicht nicht, weil macOS PIDs wiederverwendet. Prozessstartzeit oder Audit-Token muss Teil der Identität sein.

### 8.5 Bounded History

Für Diagnose und deterministische Projektion ist eine kleine, begrenzte Historie sinnvoll. Sie darf keine Inhalte enthalten und muss größenbegrenzt sein, zum Beispiel die letzten 32 normalisierten Status-/Lifecycle-Ereignisse pro Session. Alte abgeschlossene Sessions und History werden nach einer dokumentierten Retention Policy entfernt.

### 8.6 Abnahme

- Tabellengetriebene Tests decken jede Quellenkombination ab.
- AX kann einen frischen exakten Hook-Status nicht überschreiben.
- veraltete Evidenz führt deterministisch zu stale/unknown.
- Migration v1 → v2 bewahrt Sessionidentität und setzt nicht rekonstruierbare Felder bewusst auf unknown.
- gleiche Eingaben plus gleiche Zeit ergeben bitweise gleichwertige Projektionen.

---

## 9. P1: Lifecycle und Reconciliation

### 9.1 Fehlende Systemereignisse

Ohne Sleep-/Wake-Behandlung kann eine vor dem Ruhezustand arbeitende Session nach Stunden noch als exakt aktiv erscheinen. Ohne Prozess-Reconciliation kann ein verlorenes `SessionEnd` zu dauerhaftem Live-State führen. Startet die App, während eine Session bereits läuft, kennt sie diese erst beim nächsten Hook.

### 9.2 Neuer `LifecycleCoordinator`

Der Coordinator bündelt ausschließlich System- und Host-Lifecycle-Signale:

- App bootstrap completed
- system will sleep / did wake
- target application launched / terminated
- process appeared / disappeared
- AX trust changed
- display configuration changed
- periodic low-frequency reconciliation tick

Er erzeugt normalisierte `LifecycleEvidence` und schreibt nicht direkt in UI oder Persistence.

### 9.3 Wake-Policy

Empfohlenes Verhalten:

1. Beim Wake werden alle zuvor live geglaubten Sessions sofort `stale(reason: wake)`.
2. Innerhalb eines kurzen Reconciliation-Fensters werden bekannte Prozesse und Fenster neu ermittelt.
3. Positive Evidenz kann Liveness wiederherstellen.
4. fehlende Evidenz schließt nicht sofort; nach einer TTL wird der Zustand `unknown` oder `endedByReconciliation`.
5. UI zeigt während Reconciliation einen unaufdringlichen, verständlichen Zustand statt falscher Exaktheit.

### 9.4 Verlorenes SessionEnd

Ein Provider-Prozess, dessen `SessionEnd` fehlt, wird stufenweise behandelt:

```text
live -> stale(process missing) -> endedByReconciliation
```

Die Zeitfenster müssen konfigurierbar und getestet sein. „Prozess nicht gefunden“ ist keine sofortige Garantie für ein sauberes Ende, etwa während App-Updates oder kurzzeitiger AX-Ausfälle.

### 9.5 Abnahme

- Sleep/Wake-Test markiert live Sessions vor jeder UI-Aktualisierung stale.
- PID-Reuse erzeugt keine falsche Fortsetzung einer alten Session.
- verlorenes SessionEnd endet nach definierter Policy, nicht unendlich spät und nicht sofort voreilig.
- App-Start während laufender Cursor-/Claude-Session kann mindestens einen korrekten unknown/stale Kandidaten rekonstruieren und auf kommende Hooks zusammenführen.

---

## 10. P1: Accessibility und Korrelation

### 10.1 Accessibility ist eine unzuverlässige, privilegierte Quelle

AX kann verweigert, später entzogen, langsam, inkonsistent oder versionsabhängig sein. `AXUIElement`-Referenzen sind flüchtig und dürfen nicht als persistente Identität behandelt werden. Die Architektur muss deshalb AX-Ausfälle als normalen Degradationspfad modellieren.

### 10.2 Window-Correlation als pure Engine

Die eigentliche Bewertung gehört in ein macOS-unabhängig testbares `CorrelationCore`.

#### Eingang

- normalisierte Provider-Sessionidentität
- Prozessidentität und Ancestor-Kette
- Host-App und Bundle-ID
- CWD/Workspace/Repository/Branch, soweit vorhanden
- TTY- oder Terminal-Kontext, soweit belastbar
- normalisierte, flüchtig extrahierte Window-/Tab-Tokens
- Fokuszustand, Zeitstempel und Adapterfähigkeiten

#### Ausgang

```swift
enum WindowResolution: Codable, Sendable {
    case unbound
    case unique(candidate: WindowFingerprint, score: Int, reasons: [MatchReason])
    case ambiguous(candidates: [RankedCandidate])
    case unavailable(reason: AvailabilityReason)
    case stale(lastKnown: WindowFingerprint)
}
```

### 10.3 Scoring-Regeln

Positive Signale können sein:

- direkte provider-/adapterseitige Session-ID
- passende Prozess- und Ancestor-Beziehung
- PID plus identische Prozessstartzeit
- passender Cursor-Workspace oder Repository-Root
- passender normalisierter CWD-/Worktree-Kontext
- passende Host-Bundle-ID
- frischer Fokus-/Window-Kontext
- optional passender Ancestor-TTY, falls zuverlässig ermittelbar

Negative Signale:

- Prozessstartzeit widerspricht
- Fenster gehört zu anderer Host-App
- Workspace ist eindeutig ein anderes Repository
- Evidenz ist abgelaufen
- Kandidat ist nicht mehr vorhanden

**Ein Projektname allein darf niemals für eine eindeutige Zuordnung genügen.** Zwei Worktrees, gleichnamige Ordner und mehrere Fenster desselben Repositories sind reale Fälle.

### 10.4 Navigation und Verifikation

Der Klickablauf muss transaktional gedacht werden:

```mermaid
sequenceDiagram
    participant U as Nutzer
    participant UI as Panel
    participant C as Correlation Engine
    participant AX as AX Adapter
    U->>UI: Session anklicken
    UI->>C: aktuelle Resolution anfordern
    alt unique und frisch
        C-->>UI: Kandidat + Gründe
        UI->>AX: App aktivieren + Fenster anheben
        AX->>AX: Fokus/Window verifizieren
        alt Erfolg
            AX-->>UI: verified success
            UI->>UI: Session als gesehen markieren
        else Fehler
            AX-->>UI: failure reason
            UI->>UI: ungesehen lassen + Hinweis
        end
    else ambiguous/unavailable
        C-->>UI: kein sicheres Ziel
        UI->>UI: nicht automatisch navigieren
    end
```

Wesentliche Regel: **Seen wird erst nach erfolgreicher, verifizierter Navigation gesetzt.** Das bloße Öffnen des Panels ist kein Beweis, dass der Nutzer eine Session gesehen hat.

### 10.5 AX-Beobachtungsstrategie

- eventgetriebene `AXObserver`-Benachrichtigungen bevorzugen.
- periodische Vollscans nur als langsame Reconciliation, nicht alle zwei Sekunden.
- Adapterzugriffe mit Zeitbudget und Fehlerklassifikation versehen.
- Raw-AX-Objekte nur kurzlebig im Adapter halten.
- stabile `WindowFingerprint` aus nicht-sensiblen, normalisierten Merkmalen ableiten.
- nach Display-Wechsel, Space-/Fullscreen-Änderung oder App-Restart Kandidaten neu auflösen.

### 10.6 Berechtigungs-Onboarding

Die App braucht einen klaren Ablauf:

1. Nutzen erklären, bevor der Systemdialog ausgelöst wird.
2. aktuellen AX-Trust prüfen.
3. Systemprompt nur nach Nutzeraktion anfordern.
4. Link zu den relevanten Systemeinstellungen anbieten.
5. Rückkehr/Änderung erkennen, ohne App-Neustart zu erzwingen.
6. ohne AX weiterhin Hook-Status anzeigen; Navigation klar als nicht verfügbar kennzeichnen.

---

## 11. P1: Provider- und Host-Adapter

### 11.1 Klare Trennung

Die geplante Architektur sollte drei Rollen unterscheiden:

| Rolle | Verantwortung | Beispiele |
|---|---|---|
| `ProviderConnector` | Session-, Status- und Metadaten-Ereignisse | Claude Code, später Codex CLI |
| `HostWindowAdapter` | Fenster, Tabs, Fokus und Raise | Cursor, Terminal, iTerm, VS Code |
| `CorrelationEngine` | Kandidaten verbinden und bewerten | provider-/hostunabhängige pure Logik |

Cursor ist primär ein Host-Adapter. Claude Code ist ein Provider. Diese Konzepte dürfen in Plan und Typen nicht als dieselbe Adapterart behandelt werden.

### 11.2 Vertikaler Slice statt spekulativer Generalisierung

Empfehlung: Nicht zuerst ein maximal generisches Adapterframework bauen und danach Cursor integrieren. Stattdessen:

1. minimale gemeinsame Contracts definieren,
2. Claude Code + Cursor als realen Referenz-Slice implementieren,
3. dabei Korrelation und Capability-Modell extrahieren,
4. anschließend mit einem zweiten Host-Adapter überprüfen, ob die Abstraktion trägt.

So werden Cursor-spezifische Besonderheiten früh sichtbar, ohne sie versehentlich zum generischen Modell zu erklären.

### 11.3 Capability-Modell

```swift
struct HostCapabilities: OptionSet, Sendable {
    let rawValue: UInt

    static let enumerateWindows = Self(rawValue: 1 << 0)
    static let distinguishTabs  = Self(rawValue: 1 << 1)
    static let observeFocus     = Self(rawValue: 1 << 2)
    static let raiseWindow      = Self(rawValue: 1 << 3)
    static let readWorkspace    = Self(rawValue: 1 << 4)
}
```

Diagnostics zeigt erkannte Adapterversion, Fähigkeiten und degradierte Features. Ein Cursor-Update führt dann nicht automatisch zu einem Totalfehler.

### 11.4 TTY-Annahme überprüfen

Moderne Command-Hooks laufen nach aktueller Provider-Dokumentation in einer eigenen Umgebung ohne direkt kontrollierendes Terminal. `ttyname(0/1/2)` ist deshalb voraussichtlich häufig leer. TTY darf nicht als primärer Schlüssel geplant werden.

Mögliche Verbesserung:

- kontrolliert die Parent-/Ancestor-Prozesskette untersuchen,
- TTY nur als optionales Evidenzsignal verwenden,
- fehlendes TTY nicht als Integrationsfehler behandeln,
- Prozesssuche in Tiefe und Laufzeit begrenzen.

---

## 12. P1: App-, UI- und Bedienungsqualität

### 12.1 Attention-Semantik korrigieren

Das aktuelle Öffnen des Panels markiert abgeschlossene ungesehene Sessions pauschal als gesehen. Das ist semantisch falsch, besonders wenn nicht alle Einträge im sichtbaren Bereich liegen oder der Nutzer nur kurz das Panel öffnet.

**MVP-Regel:**

- Panelöffnung verändert Seen-Status nicht.
- erfolgreiche Sessionnavigation markiert genau diese Session gesehen.
- optional kann ein expliziter „Alle als gesehen markieren“-Befehl ergänzt werden.
- wenn später echte Sichtbarkeitsmessung gewünscht ist, zählt nur nachweisbare Row-Visibility plus sinnvolle Verweildauer.

### 12.2 Panel-Positionierung

- primär unter/nahe dem Status-Item ankern.
- bei fehlendem Anchor kontrolliertes Fallback auf aktiven Bildschirm.
- `didChangeScreenParameters` beobachten.
- gespeicherte Position gegen aktuelle visible frame clampen.
- nach Monitorentfernung, Auflösungswechsel und Dock-/Menüleistenwechsel neu positionieren.
- Parent-Verzeichnis vor Speicherung der Panelposition sicher erzeugen.

### 12.3 Dismissal und Tastatur

- Klick außerhalb einschließlich anderer eigener Fenster konsistent behandeln.
- Escape-Unterstützung gewährleisten; dafür Panel-Key-Verhalten bewusst entscheiden.
- kein globaler Monitor ohne sauberes Entfernen im Lifecycle.
- Accessibility des Panels selbst testen: VoiceOver-Reihenfolge, Labels, Fokus und ausreichende Kontraste.

### 12.4 Diagnostics als echte Betriebsansicht

Diagnostics soll nicht nur Debug-Text enthalten, sondern einen konsistenten `HealthSnapshot`:

```text
Host             running / degraded / stopped
Socket           path, permissions, queue depth, last accepted event
Persistence      health, schema, last write, last error category
Hooks            complete / partial / missing / disabled
Accessibility    trusted / denied / unknown / changedAt
Adapters         detected, version, capabilities, last successful scan
Correlation      unique / ambiguous / unavailable counts
Lifecycle        last sleep, wake, reconciliation and duration
Build            version, build, bundle ID, channel
```

Die Ansicht braucht einen eigenen, sparsamen Refresh-Mechanismus. Sie darf nicht einfrieren, wenn das Hauptpanel geschlossen ist und keine Events eintreffen. „Listening“ soll einen echten Host-/Socket-Healthcheck widerspiegeln, nicht nur das Vorhandensein eines lokalen Controller-Objekts.

### 12.5 Settings für das MVP

Mindestens:

- Login bei Anmeldung
- globaler Hotkey inklusive Rebinding
- Hotkey deaktivieren
- Hook-Integration installieren, reparieren, entfernen
- AX-Status und Link zu Systemeinstellungen
- Retention/„abgeschlossene Sessions entfernen“ in einfacher Form
- About, Version, Build und Privacy-Hinweis

Hotkey-Registrierung muss:

- Fehler des Systems auswerten,
- Kollision verständlich melden,
- EventHotKeyID filtern,
- alte Registrierung erst nach erfolgreichem oder kontrolliertem Rebinding entfernen,
- Callback sicher zum Main Actor übergeben.

### 12.6 Text- und Statusqualität

- Singular/Plural korrekt lokalisieren.
- live, stale und recently finished differenziert benennen.
- Empty State unterscheidet mindestens:
  - keine Sessions, Host gesund, Hooks vollständig
  - Hooks nicht installiert
  - Host/Persistence fehlerhaft
  - AX fehlt, Status funktioniert aber
- Provider-/Host-Glyphen nur dort zeigen, wo sie Orientierung schaffen.
- harte deutsche Strings in lokalisierbare Ressourcen überführen; für MVP mindestens Deutsch und eine strukturierte Basis für Englisch, idealerweise beide Sprachen.

---

## 13. P1: Hook-Vertrag und Installer

### 13.1 Hook-Ereignisse aktualisieren

Der verwaltete Satz deckt derzeit SessionStart, UserPromptSubmit, Notification, Stop und SessionEnd ab. Der aktuelle Claude-Hook-Vertrag dokumentiert zusätzlich relevante Ereignisse wie `StopFailure`, `CwdChanged` und `PermissionRequest`.

Empfohlene Abbildung:

| Hook | interne Wirkung | Confidence |
|---|---|---|
| `SessionStart` | Session anlegen/reaktivieren | exact |
| `UserPromptSubmit` | activity = working | exact |
| `Notification` | gemäß strukturiertem notification type | exact bei bekanntem Typ |
| `PermissionRequest` | needsInput(reason: permission) | exact |
| `Stop` | finished oder idle gemäß Vertrag | exact |
| `StopFailure` | error/unseen | exact |
| `CwdChanged` | Projekt-/CWD-Metadaten aktualisieren | exact für Metadatum |
| `SessionEnd` | lifecycle = ended | exact |

Offizielle Referenz: [Claude Code hooks](https://code.claude.com/docs/en/hooks)

### 13.2 Keine exakte Confidence aus Nachrichtentext-Heuristik

Wenn ein Notification-Typ strukturiert vorliegt, ist er Source of Truth. Falls aus Kompatibilitätsgründen ein Freitext-Fallback nötig bleibt:

- Ergebnis als `heuristic` markieren,
- Originalnachricht nicht persistieren,
- nur normalisierte Klassifikation transportieren,
- unbekannte Texte als unknown behandeln, nicht raten,
- Heuristikversion diagnostizierbar machen.

### 13.3 Installer-Zustandsautomat

`isInstalled: Bool` reicht nicht. Benötigt wird:

```swift
enum HookInstallationStatus {
    case missing
    case partial(missingEvents: [HookEvent], conflictingEvents: [HookEvent])
    case complete
    case disabledGlobally
    case unreadable(error: HookSettingsIssue)
}
```

### 13.4 Konfigurationssicherheit

- fremde Hook-Einträge byte-/strukturtreu bewahren.
- malformed Subtrees nicht still durch leere Arrays ersetzen.
- nur exakt eigene Kommandos entfernen.
- `disableAllHooks` respektieren und sichtbar melden.
- Backups kollisionsfrei benennen und Rotation begrenzen.
- Dateirechte und erhaltbare Metadaten beim Atomic Replace bewahren.
- Shell-Pfad/Argumente robust quoten; möglichst einen stabilen Helper ohne komplexe Shell-Interpolation verwenden.
- vor Write validieren, nach Write erneut lesen und verwaltete Einträge verifizieren.
- bei Fehler atomar zum unveränderten Original zurückkehren.

### 13.5 Hook darf Provider nie blockieren

- Relay liest begrenzt von stdin.
- JSON-Fehler, fehlender Socket und Host-Ausfall führen schnell zu Exit 0, sofern der Hook-Vertrag dies verlangt.
- keine UI, keine Prompts, kein Netzwerk, keine langen Retries im Hook-Prozess.
- p95-Latenz und Worst-Case-Timeout werden als Release-Gate gemessen.

---

## 14. P1: IPC- und Server-Hardening

### 14.1 Geordneter, idempotenter Shutdown

Der Shutdown muss als Zustandsautomat implementiert werden:

```text
running -> stopping -> stopped
```

Er muss:

1. neue Verbindungen stoppen,
2. bestehende Reader abbrechen oder kontrolliert drainen,
3. Ingestion Queue schließen,
4. alle bereits akzeptierten Events anwenden/persistieren,
5. Socket-Datei entfernen,
6. erst danach State-/Host-Lock freigeben.

Mehrfacher Shutdown darf keinen bereits anderweitig wiederverwendeten File Descriptor schließen. Die API soll eine awaitbare Barrier bieten.

### 14.2 Ressourcenlimits

Ein gültiger Event-Rate-Limiter schützt nicht vor vielen stillen oder invaliden Verbindungen. Zusätzlich nötig:

- maximale parallele Connections
- Deadline bis zur ersten vollständigen Zeile
- maximale Zeilenlänge vor JSON-Decoding
- maximale Nachrichten pro Verbindung
- Token Bucket möglichst vor teurer Worker-Erzeugung
- monotone Clock für Deadlines und Rate Windows
- sofortiges Schließen bei wiederholter Protokollverletzung

### 14.3 Diagnostische Stufen

Zähler sollen semantisch präzise sein:

- connections accepted/rejected
- lines read/oversized
- events decoded/invalid
- events enqueued/dropped
- events applied/ignored as stale
- states persisted/failed
- snapshots published

Nur „accepted“ zu zählen, bevor ein Event persistiert wurde, kann einen scheinbar gesunden Server anzeigen, obwohl der Zustand verloren geht.

### 14.4 Lokale Peer-Identität

Als Defense in Depth kann der Server auf Darwin die Peer-UID über passende Socket-APIs prüfen. Mindestens muss dokumentiert sein, dass der Trust Boundary „Prozesse desselben macOS-Nutzers“ lautet. Peer-Prüfung ersetzt nie die Payload-Validierung.

### 14.5 Socket- und Verzeichnisrechte

- Socket: `0600`
- Socket-Verzeichnis: `0700`
- bestehende Parent-Verzeichnisse nicht blind akzeptieren; Besitzer und Rechte validieren oder kontrolliert verschärfen.
- Symlink-Angriffe bei Pfaden verhindern.

---

## 15. P1: Datenschutz und Sicherheit

### 15.1 Dateninventar

Die App verarbeitet voraussichtlich:

- Provider- und Session-IDs
- Projektname, CWD oder Repository-Metadaten
- Prozess-IDs und Startzeiten
- Host-App-/Bundle-Informationen
- normalisierte Window-/Workspace-Merkmale
- Status-, Lifecycle- und Attention-Zeitstempel
- Health- und Fehlerkategorien

Sie soll ausdrücklich **nicht** verarbeiten oder persistieren:

- Prompttexte
- Antworten/Outputs
- vollständige Terminalinhalte
- vollständige AX-Baum-Snapshots
- vollständige Fenstertitel in Logs oder State
- Zugangsdaten, Tokens oder Umgebungsvariablen (der Host-Locator speichert
  eine Klassifikation und einen Hash, nie die Variable; siehe
  [data-inventory.md](release/data-inventory.md))

### 15.2 Datenminimierung

- Projektpfade für UI auf erforderliche Teile kürzen.
- Korrelation möglichst mit normalisierten Komponenten oder nicht umkehrbaren Hashes durchführen.
- Raw-Titel nur im Arbeitsspeicher und nur während eines Scans halten.
- begrenzte Retention abgeschlossener Sessions, zum Beispiel 24–72 Stunden als zu validierender Default.
- „Verlauf löschen“ im UI anbieten.

### 15.3 Redigierter Diagnoseexport

Falls ein Support-Snapshot eingeführt wird, ist er explizit opt-in und zeigt vor dem Speichern eine Vorschau. Er darf nur enthalten:

- Versionen und Health-Kategorien
- Zähler und Zeitdauern
- gehashte Session-/Window-IDs mit exportlokalem Salt
- redigierte Fehlercodes
- keine Prompt-, Antwort-, Titel- oder vollständigen Pfadinhalte

### 15.4 Security Tests

- Socket-Payload-Fuzzing
- Symlink-/Permission-Szenarien
- malicious Hook-Settings-Strukturen
- extrem große stdin-/NDJSON-Nachrichten
- unerwartete neuere State-Schema-Version
- Log- und Export-Scan auf sensible Testmarker
- Signatur-, Hardened-Runtime- und Notarization-Prüfung

---

## 16. P2: Performance und Beobachtbarkeit

### 16.1 Performance-Budgets

| Metrik | MVP-Ziel |
|---|---:|
| Idle CPU | < 1 % auf Referenzgerät |
| Idle Memory | < 100 MB auf Referenzgerät |
| Relay p95 ohne Host | < 100 ms, Exit 0 |
| Relay p95 mit Host bis Enqueue | < 500 ms |
| UI-Aktualisierung nach Hook | < 500 ms p95 |
| AX-/Window-Statusfrische | < 4 s im normalen Betrieb |
| Panel-Öffnung | < 150 ms subjektiv/auf Referenzgerät |
| Persistence pro Event | kein Main-Thread-I/O; messbar ohne UI-Hitch |

Diese Werte sind anfängliche Budgets und müssen auf einem benannten Referenzgerät gemessen werden.

### 16.2 Keine aggressive Vollabfrage

Ein kompletter AX-Baumscan alle zwei Sekunden wäre energie- und fehleranfällig. Priorität:

1. Hook-Events
2. AXObserver-/Workspace-Notifications
3. gezielte Adapterabfragen
4. langsame Reconciliation mit adaptivem Intervall

Bei geöffnetem Panel kann kurzfristig höher, im Idle deutlich niedriger aktualisiert werden.

### 16.3 Signposts und strukturierte Logs

- `os.Logger` mit Kategorien: ingestion, reducer, persistence, lifecycle, accessibility, correlation, ui, integration.
- private Felder konsequent als private markieren oder gar nicht loggen.
- `OSSignposter` für Event-to-UI, AX-Scan, Correlation und Persistenz.
- Diagnostics liest strukturierte Health-Modelle, nicht Log-Text.
- Debug-Logging ist begrenzt und rotierbar; Release-Default bleibt sparsam.

### 16.4 Health Snapshot

Ein immutable, `Sendable` Health Snapshot vereinheitlicht App, CLI und Tests. Er enthält ausschließlich normalisierte Statuswerte und Zähler. Dadurch werden Diagnosen testbar und UI/CLI widersprechen sich weniger.

---

## 17. P2: Teststrategie und Qualitätssicherung

### 17.1 Testpyramide

#### A. Pure Unit Tests

- Reducer und SessionProjector
- Source-Fusion-Policy
- Correlation Scoring und Ambiguity
- State-Migration
- Hook-Normalisierung und Installer-Planung
- UIModel, Sortierung, Texte und Badge-Logik

#### B. Komponenten- und Integrationstests

- mehrere parallele Socket-Clients → FIFO-Ingestion
- Server → Store → Persistence → Snapshot
- Restart und Recovery-State
- Persistence-Fehler und Health-Propagation
- Hook-Settings Read/Modify/Write mit fremden Einträgen
- Locking und zweiter Host
- geordneter Shutdown mit verbundenem Client

#### C. Prozess-E2E

- `aism serve`, `aism relay`, `aism status`
- Offline Relay und kaputter Socket
- Upgrade von State v1 auf v2
- Kill -9 des Hosts und Wiederanlauf
- reale App-Start-/Stop-Smokes

#### D. Accessibility-Adaptertests

- pure Fixtures für normalisierte Window-Snapshots
- Adapter-Contract-Tests pro unterstützter Cursor-Version
- UI-Automation nur für gezielte, stabile Flows
- manuelle Matrix für Spaces, Fullscreen, Stage Manager und mehrere Monitore

#### E. Release-Smoke

- Signatur mit `codesign` verifizieren
- Notarization/Gatekeeper mit `spctl` prüfen
- frische Installation
- AX-Prompt und Persistenz der Berechtigung
- Login-Start
- Upgrade
- Uninstall/Hook-Cleanup

### 17.2 Kritische Szenarien

Folgende Tests sind Release-Blocker:

- Events mit identischen Wire-Zeitstempeln
- Events aus parallelen Verbindungen in gegensätzlicher Reihenfolge
- App-Restart während `working`
- Sleep/Wake während `working`
- verlorenes `SessionEnd`
- PID-Wiederverwendung
- AX verweigert und später erteilt
- AX während Betrieb entzogen
- zwei gleichnamige Projekte/Worktrees
- mehrere Cursor-Fenster desselben Repositories
- Cursor beendet oder aktualisiert während Navigation
- Monitor wird entfernt, während Panel sichtbar ist
- Disk full, Permission denied, korrupter State, neuere Schema-Version
- zweiter Host mit anderer Socket-, aber gleicher State-Datei
- Upgrade mit bestehenden Hook-Einträgen anderer Tools

### 17.3 Qualitäts-Gates in CI

Pro Pull Request:

- Build ohne Warnungen
- Unit- und Integrationstests
- SwiftFormat/SwiftLint nur bei abgestimmter Konfiguration
- keine uncommitted generierten Artefakte
- optional Leak-/Thread-Sanitizer-Nightly, soweit AppKit/AX praktikabel

Vor Release:

- Release-Build und Archive
- Signing/Entitlements-Check
- Notarization
- E2E-Smoke auf unterstützten macOS-Versionen
- Performance-Budget
- Datenschutz-Check des Diagnoseexports
- manueller MVP-Acceptance-Pass

---

## 18. P2: Repository-, Dokumentations- und Release-Reife

### 18.1 Fehlende Repository-Grundlagen

Für ein öffentlich oder teamübergreifend wartbares Produkt sollten ergänzt werden:

- Root-`README.md` mit Produktbild, Installationsstatus, Dev-Start und Architekturüberblick
- `LICENSE`
- `CONTRIBUTING.md`
- `SECURITY.md` mit Meldeweg und unterstützten Versionen
- `CHANGELOG.md` oder automatisierte Release Notes
- CI-Workflow
- Release-Workflow
- Issue-/PR-Templates, falls das Repository kollaborativ genutzt wird

### 18.2 Planungsdokumente ausführbar machen

Die vorhandenen frühen Pläne sind detaillierter als die späteren Roadmap-Abschnitte. Für jede kommende Phase sollte es geben:

1. **Spec:** Nutzerproblem, Scope, Nicht-Scope, Semantik, UX und Akzeptanz.
2. **Implementation Plan:** Module, Types, Migration, Tasks, Tests, Rollout und Risiken.
3. **ADR:** irreversible oder weitreichende Architekturentscheidung.

Insbesondere nötig:

- ADR Distribution: Developer ID vs App Store
- ADR Process Model: eingebetteter Host vs separater Helper
- ADR Event Ordering und Wire Schema v2
- ADR State Schema v2 und Migration
- ADR AX Correlation/Privacy Boundary
- Spec Cursor MVP Adapter
- Spec Onboarding/Permissions/Repair

### 18.3 Dokumentationsdrift beseitigen

Absolute Aussagen wie „keine Races“ oder „keine verlorenen UI-Updates“ sollten nur stehen, wenn die Ingestion-Reihenfolge tatsächlich bewiesen ist. Bereits versprochene, aber noch nicht implementierte Punkte wie Display-Observer, Escape-Verhalten oder konfigurierbarer Hotkey müssen entweder umgesetzt oder im aktuellen Stand korrekt als geplant markiert werden.

### 18.4 Placeholder-Tests

Leere oder rein vorbereitende Testdateien sollen mit realen Szenarien gefüllt oder entfernt werden. Placeholder erzeugen sonst ein falsches Bild von Abdeckung.

---

## 19. Empfohlene Zielarchitektur

### 19.1 Module

| Modul | Zweck | Darf kennen |
|---|---|---|
| `DomainCore` | Identitäten, Evidenz, Projektion, Policies | Foundation |
| `EventContract` | versioniertes Wire- und Hook-Schema | DomainCore |
| `CorrelationCore` | pure Kandidatenbewertung | DomainCore |
| `SessionStoreKit` | single-writer State Actor, Ingestion | DomainCore, EventContract, Persistence |
| `Persistence` | State-Dateien, Migration, Settings | DomainCore |
| `RelayKit` | stdin → validiertes Wire Event → UDS | EventContract |
| `ServerKit` | UDS, Limits, FIFO Queue, Control Requests | EventContract |
| `ServerHost` | Bootstrap, Locks, Shutdown, Health | ServerKit, SessionStoreKit |
| `LifecycleKit` | Sleep/Wake, Prozesse, App-/Display-Lifecycle | DomainCore |
| `AccessibilityKit` | sichere AX-Wrapper und Beobachter | AdapterKit |
| `AdapterKit` | Provider-/Host-Contracts und Capabilities | DomainCore |
| `ClaudeConnector` | Claude Hooks und Normalisierung | AdapterKit, EventContract |
| `CursorAdapter` | Cursor-Fenster, Fokus und Raise | AdapterKit, AccessibilityKit |
| `UIModel` | pure Präsentationsprojektion | DomainCore |
| `AppCore` | Main-Actor-Orchestrierung | Stores, Lifecycle, Adapter, UIModel |
| `AppKitUI` | Status Item, Panel, Settings, Onboarding | AppCore |
| `AISessionMonitorApp` | App-Bundle, Ressourcen, Distribution | AppKitUI, ServerHost |

### 19.2 Abhängigkeitsrichtung

```mermaid
flowchart TD
    APP[AISessionMonitorApp] --> UI[AppKitUI]
    APP --> HOST[ServerHost]
    UI --> CORE[AppCore]
    CORE --> STORE[SessionStoreKit]
    CORE --> LIFE[LifecycleKit]
    CORE --> CURSOR[CursorAdapter]
    CORE --> UIM[UIModel]
    CURSOR --> AX[AccessibilityKit]
    CURSOR --> ADAPTER[AdapterKit]
    LIFE --> DOMAIN[DomainCore]
    STORE --> PERSIST[Persistence]
    STORE --> EVENT[EventContract]
    STORE --> DOMAIN
    UIM --> DOMAIN
    ADAPTER --> DOMAIN
    AX --> ADAPTER
    HOST --> SERVER[ServerKit]
    HOST --> STORE
    SERVER --> EVENT
    EVENT --> DOMAIN
    CORR[CorrelationCore] --> DOMAIN
    CORE --> CORR
```

Regeln:

- AppKit und AX bleiben an den Rändern.
- `DomainCore` kennt keine Dateisystem-, Socket-, AppKit- oder AX-Typen.
- Korrelation ist pure Logik; Adapter liefern nur normalisierte Snapshots.
- Persistence kennt keine UI.
- CLI und App greifen auf denselben Health-/Status-Contract zu.

### 19.3 Event-to-UI Commit-Semantik

Eine klare Commit-Reihenfolge verhindert widersprüchliche Diagnosewerte:

```text
decoded -> validated -> enqueued -> reduced -> persisted -> published
```

Für das MVP sollte ein Snapshot erst nach erfolgreicher Persistenz als durable veröffentlicht werden. Falls bewusst „UI-first, persist async“ gewählt wird, muss das Produkt einen sichtbaren non-durable Zustand modellieren. Die einfachere und sicherere erste Variante ist `reduce -> persist -> commit/publish` bei geringem Eventvolumen.

### 19.4 Prozessmodell als offene ADR

Zwei realistische Optionen:

**A. Host im Main-App-Prozess**

- weniger Installationskomplexität
- Menüleisten-App muss laufen, damit Relay zustellen kann
- einfacherer MVP

**B. separater, signierter Helper**

- unabhängigere Lebensdauer und klarer Hintergrunddienst
- erheblich mehr Signing-, Update- und Launchd-Komplexität

Empfehlung für das erste MVP: Main-App-Prozess, solange Relay offline schnell und sicher beendet. Helper erst einführen, wenn ein nachgewiesener Produktbedarf besteht.

---

## 20. Neu geordnete Umsetzungsphasen

Die bisherige Roadmap sollte so umgestellt werden, dass Korrektheit und Produktidentität vor Accessibility kommen.

### Phase 0 / Plan 2.5 — Correctness Foundation

**Ziel:** Der vorhandene Hook-basierte Kern ist deterministisch, migrierbar und über Restarts konsistent.

#### Lieferumfang

- Wire Schema v2 mit Subsekunden/Sequenz
- FIFO-Ingestion ohne unstrukturierte Apply-Tasks
- Bootstrap-Recovery wird vor Listening persistiert
- read-only CLI-Inspection oder Host-Control-Snapshot
- Persistence Health
- State-Verzeichnis und Dateien mit expliziten Rechten
- State-basierter Single-Writer-Lock
- idempotente Shutdown-Barrier
- Hook Contract mit StopFailure, CwdChanged und PermissionRequest
- Installerstatus missing/partial/complete/disabled

#### Definition of Done

- alle COR-/REC-/PER-/SRV-P0-Tests grün
- keine bekannte Möglichkeit, einen neueren Eventzustand durch Reordering zurückzudrehen
- CLI und UI stimmen nach Restart überein
- Save-Fehler erscheinen in Diagnostics
- bestehende v1-State-Fixture migriert ohne Datenverlust im unterstützten Umfang

### Phase 1 / Plan 3 — Product Shell und Release Foundation

**Ziel:** Eine installierbare App mit stabiler Identität und vollständigem Integrations-Onboarding.

#### Lieferumfang

- Xcode-App-Target oder äquivalentes reproduzierbares `.app`-Packaging
- Bundle-ID, LSUIElement, Version, Build, Icon
- Developer-ID-Signierung, Hardened Runtime, Notarization
- DMG/PKG-Workflow
- Login-Start via SMAppService
- Settings, About und Privacy-Übersicht
- Hook Install/Repair/Remove UI
- stabiler Relay-Pfad über Upgrades
- CI-Build und Release-Pipeline

#### Definition of Done

- Installation auf sauberem Referenz-Mac
- Gatekeeper-/Signaturprüfung erfolgreich
- Login-Start genau einmal
- Update bewahrt State und Hooks
- Uninstall-Ablauf dokumentiert und getestet

### Phase 2 / Plan 4 — Evidence, Lifecycle und Correlation Core

**Ziel:** Das Domain-Modell kann mehrere Quellen korrekt fusionieren und Lifecycle-Lücken sicher degradieren.

#### Lieferumfang

- MonitorState v2 und Migrator
- getrennte Evidence-Typen
- pure SessionProjector-Policy
- ProcessIdentity mit Startzeit
- LifecycleCoordinator
- Sleep/Wake- und Prozess-Reconciliation
- CorrelationCore mit Scoring, Gründen und Ambiguity
- Health Snapshot v2

#### Definition of Done

- Source-Fusion-Matrix vollständig getestet
- frischer Hookstatus wird nie von AX-Heuristik überschrieben
- Sleep/Wake und verlorenes SessionEnd führen nicht zu dauerhaft falschem live
- Korrelation kann mit Fixtures unique/ambiguous/unavailable deterministisch unterscheiden

### Phase 3 / Plan 5 — Claude Code + Cursor Vertical Slice

**Ziel:** Ein Nutzer kann eine Claude-Code-Session in Cursor erkennen und sicher zum korrekten Fenster navigieren.

#### Lieferumfang

- Accessibility-Onboarding und dynamische Trust-Erkennung
- AXObserver-basierte Window-/Focus-Beobachtung
- CursorAdapter mit Version/Capabilities
- normalisierte Window-Snapshots ohne persistente Raw-Titel
- Korrelation über Prozess, Workspace, CWD und weitere Evidenz
- sichere Raise-/Focus-Verifikation
- Seen erst nach Navigationserfolg
- Ambiguity- und unavailable-UI
- Multi-Monitor-, Space-, Fullscreen- und Stage-Manager-Härtung

#### Definition of Done

- unterstützte Cursor-Versionen explizit dokumentiert
- zwei gleichnamige Projekte werden nicht falsch verbunden
- mehrdeutige Fälle aktivieren kein Fenster automatisch
- erfolgreicher Klick bringt das korrekte Ziel nach vorn und verifiziert Fokus
- AX-Entzug lässt Hook-Status weiter funktionieren

### Phase 4 — MVP Polish und Release Candidate

**Ziel:** Der Vertical Slice ist verständlich, stabil und auslieferbar.

#### Lieferumfang

- vollständiges First-Run-Onboarding
- klare Empty-, Error-, Stale- und Permission-States
- Hotkey-Rebinding und Konfliktfeedback
- live Diagnostics und redigierter Support-Snapshot, falls vorgesehen
- deutsche und englische Lokalisierung oder klar entschiedener MVP-Sprachumfang
- Retention und Verlauf löschen
- Accessibility-/VoiceOver-Pass
- Performance- und Privacy-Validierung
- Release Notes und Known Limitations

#### Definition of Done

- alle MVP-Akzeptanzkriterien erfüllt
- keine offenen P0/P1-Fehler
- Release-Smoke auf allen unterstützten macOS-Versionen bestanden
- signiertes/notarized RC-Artefakt von Testnutzern installiert und durch Kernflow geführt

### Nach dem MVP

- zweiter Host-Adapter zur Validierung der Abstraktion, etwa Terminal oder VS Code
- weitere ProviderConnectoren
- optionales Update-Framework
- ausgefeiltere Historie und Filter
- erst bei belegtem Bedarf separater Helper-Prozess

---

## 21. Definition des ersten MVP

### 21.1 Must-have Funktionsumfang

Das MVP ist erst fertig, wenn alle folgenden Punkte gemeinsam erfüllt sind:

1. Claude-Code-Hooks liefern exakte Provider-Statussignale.
2. App zeigt Sessions geordnet mit Activity, Attention, Confidence und Lifecycle.
3. Restart, Crash-Recovery und Sleep/Wake erzeugen keinen falschen exact-live-Status.
4. Nutzer kann Hooks in der App installieren, reparieren und entfernen.
5. Nutzer kann AX bewusst freigeben; ohne AX bleibt Status funktionsfähig.
6. Claude-Code-Sessions in einer dokumentierten Cursor-Version werden zuverlässig korreliert.
7. Klick navigiert bei eindeutiger Zuordnung zum richtigen Cursor-Fenster.
8. Mehrdeutige Zuordnung wird angezeigt und löst keine automatische falsche Navigation aus.
9. App ist signiert, notarized, installierbar und optional als Login-Item aktivierbar.
10. Diagnostics zeigt Host, Hooks, Persistence, AX, Adapter und Korrelation wahrheitsgemäß.

### 21.2 Explizit nicht ausreichend

Folgende Zustände dürfen nicht als „MVP fertig“ gelten:

- nur CLI/SwiftPM-Binary ohne `.app`
- UI zeigt Hooks, aber keine echte Cursor-Navigation
- AX funktioniert nur auf dem Entwicklergerät
- Status bleibt nach Sleep oder verlorenen Events unbegrenzt live
- Korrelation funktioniert nur, solange jedes Projekt einen eindeutigen Namen hat
- Hook-Installer überschreibt oder beschädigt fremde Einstellungen
- Persistence-Fehler sind nur im Terminal sichtbar
- Release ist nicht signiert/notarized

### 21.3 MVP-Akzeptanzmatrix

| Fähigkeit | Erfolgsfall | Degradationsfall |
|---|---|---|
| Providerstatus | Hook wird < 500 ms sichtbar | Host offline blockiert Claude nicht |
| Restart | vorher live wird sofort stale | korrupter State wird sicher diagnostiziert |
| AX | Trust vorhanden, Fenster erkannt | Trust fehlt, Status bleibt verfügbar |
| Korrelation | unique Kandidat mit Gründen | ambiguous → keine automatische Aktion |
| Navigation | Raise und Fokus verifiziert | Ziel verschwunden → ungesehen + Hinweis |
| Persistence | atomarer erfolgreicher Commit | Fehler sichtbar, kein falsches „healthy“ |
| Hooks | complete und verifiziert | partial/disabled mit Repair-Anleitung |
| Distribution | notarized Installation | Update erhält State/Integration |

---

## 22. Priorisierter Backlog

### 22.1 P0 — sofort

| ID | Aufgabe | Abhängigkeit | Ergebnis |
|---|---|---|---|
| P0-01 | WireEvent v2 mit Mikrosekunden und Schema-Version | keine | eindeutige Zeitbasis |
| P0-02 | FIFO-Ingestion Queue implementieren | P0-01 | deterministische Verarbeitung |
| P0-03 | Gleichzeitige-/Reordering-Integrationstests | P0-02 | Regression abgesichert |
| P0-04 | Recovery-State vor Socket-Start persistieren | keine | CLI/UI konsistent |
| P0-05 | Persistence Health propagieren | keine | Fehler sichtbar |
| P0-06 | inspect vs loadForWriter trennen | P0-05 | read-only CLI sicher |
| P0-07 | State v1 → v2 Migrator-Grundlage | P0-01 | Upgradefähigkeit |
| P0-08 | Lock auf kanonischen State-Pfad umstellen | keine | echter Single Writer |
| P0-09 | idempotente Shutdown-Barrier | P0-02, P0-08 | sicherer Handover |
| P0-10 | Packaging-/Distribution-ADR | keine | stabile Produktentscheidung |

### 22.2 P1 — MVP-kritisch

| ID | Aufgabe | Abhängigkeit | Ergebnis |
|---|---|---|---|
| P1-01 | `.app`-Target, Bundle-ID, Ressourcen | P0-10 | stabile Identität |
| P1-02 | Sign/Notarize/DMG Pipeline | P1-01 | installierbares Artefakt |
| P1-03 | SMAppService Settings | P1-01 | Login-Start |
| P1-04 | Hook Contract aktualisieren | P0-01 | vollständige Statussignale |
| P1-05 | Hook Installer Status + Repair | P1-01, P1-04 | belastbares Onboarding |
| P1-06 | Evidence-Modell + Projector | P0-07 | korrekte Source Fusion |
| P1-07 | LifecycleCoordinator | P1-06 | Sleep/Wake/Reconcile |
| P1-08 | CorrelationCore + Fixtures | P1-06 | sichere Kandidatenbewertung |
| P1-09 | AX Trust/Observer Layer | P1-01 | stabile Accessibility-Basis |
| P1-10 | CursorAdapter | P1-08, P1-09 | Host-Integration |
| P1-11 | verifizierte Navigation | P1-10 | Kernnutzen |
| P1-12 | Seen-Semantik korrigieren | P1-11 | korrekte Aufmerksamkeit |
| P1-13 | Settings/Hotkey/Diagnostics | P1-03, P1-05 | produktfähige Bedienung |
| P1-14 | Multi-Monitor/Space-Härtung | P1-10 | reale macOS-Nutzung |

### 22.3 P2 — Release-Reife

| ID | Aufgabe | Ergebnis |
|---|---|---|
| P2-01 | Root README, Security, License, Contributing | wartbares Repository |
| P2-02 | strukturierte Logs und Signposts | messbare Performance |
| P2-03 | Privacy-redacted Diagnoseexport | Supportfähigkeit |
| P2-04 | Lokalisierungsbasis | konsistente Texte |
| P2-05 | Release-Smoke-Matrix | reproduzierbares Release |
| P2-06 | Retention und Verlauf löschen | Datensparsamkeit |
| P2-07 | Accessibility/VoiceOver QA | inklusive Bedienbarkeit |

---

## 23. Risiken und Architekturentscheidungen

### 23.1 Risikoregister

| Risiko | Wahrscheinlichkeit | Schaden | Gegenmaßnahme |
|---|---:|---:|---|
| Cursor-AX-Struktur ändert sich | hoch | hoch | Capability Detection, Version-Matrix, Adapter-Tests |
| falsche Window-Korrelation | mittel | sehr hoch | Schwellenwert, negative Evidenz, ambiguous statt raten |
| TCC-Berechtigung instabil durch Buildpfade | hoch ohne Packaging | hoch | stabile signierte `.app` vor AX |
| Hook-Schema ändert sich | mittel | mittel | versionierter Connector, unbekannte Events diagnostizieren |
| verlorene Provider-Events | mittel | hoch | Lifecycle/Reconciliation und stale TTL |
| State-Migration beschädigt Nutzerdaten | niedrig-mittel | hoch | Fixtures, Backup, writer-only Migration |
| App verbraucht im Idle zu viel CPU | mittel | mittel | Observer-first, adaptive Scans, Signposts |
| Installer verändert fremde Settings | niedrig-mittel | sehr hoch | strukturtreue Mutation, Backups, Round-trip-Tests |
| Direct Distribution erschwert Updates | mittel | mittel | klarer Installer/Updater-Plan, stabiler Pfad |
| Scope wächst durch viele Adapter | hoch | hoch | Claude + Cursor MVP-Slice festschreiben |

### 23.2 Notwendige ADRs

| ADR | Entscheidung |
|---|---|
| ADR-001 | direkte Developer-ID-Distribution oder Mac App Store |
| ADR-002 | Main-App-Host oder separater Helper |
| ADR-003 | Wire-Zeit, Sequenzierung und Kompatibilitätsfenster |
| ADR-004 | Commit-Reihenfolge: persist-before-publish |
| ADR-005 | State v2 und Retention |
| ADR-006 | AX-Datenminimierung und WindowFingerprint |
| ADR-007 | Correlation Score, Unique-Schwelle und Ambiguity UX |
| ADR-008 | stabiler Relay-Pfad und Hook-Upgradevertrag |

### 23.3 Entscheidungen, die nicht vertagt werden sollten

- Bundle-ID und Distribution
- Event-Reihenfolge
- State-Migrationsstrategie
- Single-Writer-Definition
- Bedeutung von exact/heuristic/stale
- Seen-Semantik
- Privacy-Grenze für AX-Titel

Werden diese Punkte erst während der Cursor-Implementierung entschieden, entstehen unnötige Migrationen und inkonsistente Produktsemantik.

---

## 24. Die nächsten zehn konkreten Schritte

Diese Reihenfolge liefert den höchsten Risikogewinn bei überschaubaren Änderungen:

1. **Failing Regression Tests für Event-Reordering schreiben.** Zwei Events mit identischer Sekundendarstellung und kontrollierter Task-Verzögerung müssen den Fehler beweisen.
2. **Wire Schema v2 definieren.** Mikrosekunden, `schemaVersion`, Grenzen und Kompatibilitätsverhalten schriftlich festlegen.
3. **FIFO-Ingestion implementieren.** Unstrukturierte Store-Tasks entfernen und Apply/Persist/Publish klar sequenzieren.
4. **Restart-Konsistenz reparieren.** Recovery-State speichern, bevor der Server Listening meldet; App-/CLI-Test ergänzen.
5. **Persistence Health und read-only Inspection einführen.** Fehler nicht mehr verschlucken; nur Writer darf migrieren/quarantänen.
6. **Lock und Shutdown härten.** kanonischer State-Lock, Connection-Drain, Queue-Flush und idempotente Barrier.
7. **Distribution-ADR entscheiden und App-Target anlegen.** Bundle-ID, LSUIElement, Versionierung, signierbares `.app`-Gerüst.
8. **Hook Contract/Installer aktualisieren.** StopFailure, CwdChanged, PermissionRequest, partial/disabled/repair und sichere Round Trips.
9. **State v2 Evidence-Modell samt Migrator implementieren.** Source Fusion und Projector vollständig in pure Tests bringen.
10. **Claude + Cursor Vertical-Slice spezifizieren.** reale Cursor-Versionen, AX-Snapshot-Fixtures, Scoring, Ambiguity und Navigationserfolg festschreiben, bevor UI-Code entsteht.

Nach Schritt 6 ist der bestehende Kern korrekt genug für Produktaufbau. Nach Schritt 8 existiert eine installierbare, betreibbare Shell. Nach Schritt 10 ist die Umsetzung des eigentlichen Cursor-MVPs klar abgegrenzt.

---

## 25. Erfolgsmessung

### 25.1 Produktmetriken ohne Telemetrie

Da das MVP keine Telemetrie senden soll, werden Qualität und Nutzen über lokale Testprotokolle, strukturierte Beta-Feedbacks und reproduzierbare Szenarien bewertet:

- Anteil korrekt erkannter Test-Sessions
- Anteil unique vs ambiguous Correlations in einer kuratierten Fixture-Matrix
- Fehlaktivierungen: Zielwert **0**
- Hook-to-UI-Latenz p50/p95
- Navigationserfolg bei unique Kandidaten
- Anzahl notwendiger manueller Repairs nach Installation/Update
- CPU/Memory im Idle und während aktiver Sessions
- Anzahl offener P0/P1-Bugs pro Release Candidate

### 25.2 Go/No-Go für das MVP

**Go**, wenn:

- keine offenen P0/P1-Fehler existieren,
- Fehlaktivierungen in Test und Beta bei 0 liegen,
- Restart/Sleep/Lost-Event-Szenarien korrekt degradieren,
- AX-Entzug keinen Crash und keinen falschen Status verursacht,
- Installation, Update, Login-Start und Uninstall auf sauberen Systemen funktionieren,
- Signatur/Notarization und Performance-Budgets erfüllt sind,
- Datenschutzgrenzen durch Tests und manuellen Review bestätigt sind.

**No-Go**, wenn:

- ein neuerer Status durch Reihenfolge zurückgedreht werden kann,
- die App ein mehrdeutiges oder falsches Fenster automatisch aktiviert,
- UI und Diskzustand nach Restart widersprechen,
- fremde Hook-Konfiguration beschädigt werden kann,
- AX-/Persistence-Fehler als gesund erscheinen,
- das Artefakt keine stabile, notarized Produktidentität besitzt.

---

## Schlussbewertung

AISessionMonitor braucht keinen grundlegenden Rewrite. Der vorhandene modulare Kern sollte erhalten und durch vier gezielte Architekturverbesserungen belastbar gemacht werden:

1. **deterministische, versionierte Event-Ingestion,**
2. **evidenzbasierte statt quellenblind mutierte Zustände,**
3. **stabile signierte Produktidentität vor Accessibility,**
4. **ein realer Claude-Code-plus-Cursor-Vertical-Slice mit sicherer Ambiguity-Policy.**

Die größte Gefahr ist nicht fehlender Funktionsumfang, sondern ein scheinbar plausibler, aber falscher Status oder eine falsche Window-Aktivierung. Deshalb müssen Korrektheit, Frische, Herkunft und Unsicherheit als Produktfunktionen behandelt werden. Wird die Roadmap in der vorgeschlagenen Reihenfolge umgesetzt, kann aus dem vorhandenen Alpha-Kern ohne unnötige Neuentwicklung eine belastbare macOS-App und ein klar begrenztes erstes MVP entstehen.
