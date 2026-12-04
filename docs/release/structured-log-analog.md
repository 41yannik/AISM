# Strukturiertes Log-Analogon

**Katalog-Zeile:** OBS-001 — Logs müssen strukturiert (JSON) sein mit
Zeitstempel, Log-Level und Korrelations-ID je Request.

**Geltungsweise für AISM:** AISM hat keinen HTTP-Request-Pfad und kein
Request-Log im SaaS-Sinn; der einzige „Request" ist die lokale
Ingestion eines Lifecycle-Events über Socket/Spool/OTLP. An die Stelle eines
Request-Logs treten zwei strukturierte, deterministische Artefakte:

## 1. V3-Evidence-Ledger (Persistenz)

`SessionRecordV3` führt je Session und je `SensorID` die letzte Status- und
Liveness-Evidenz mit Sensor, `observedAt`, Confidence und `ingestSequence`.
Das Ledger wird als `state.json` persistiert und ist damit maschinenlesbar und
deterministisch. Es trägt Zeitstempel und eine monotone Sequenz je Ingestion —
das Analogon zur Korrelations-ID. Prompt-/Antworttext kann es strukturell nicht
enthalten (siehe [ADR-013](../architecture/adr-013-local-unix-socket-ipc-and-privacy-boundary.md));
Log-Hygiene ist über `SECRET-PROMPT`-Tests und `data-inventory.md` belegt (OBS-002).

## 2. HealthSnapshot / strukturierte Diagnose

`HealthSnapshot` und die Diagnose-Projektion führen je Kanal (Hooks, OTel,
Controlled Runtime, Local Recovery, Process Liveness) und je Grenze einen
strukturierten Zustand mit Ursache. Das ist das lokale Analogon zu
Level + Korrelations-ID eines Request-Logs: jede Anomalie ist einer
benannten Grenze zugeordnet, nicht einem Freitext.

## Nicht vorhanden und bewusst nicht ergänzt

Ein separates JSON-Request-Log wird nicht geführt, weil es keinen Request-Pfad
gibt, den es abbilden müsste. Ein neuer Log-Pfad würde zusätzlich Oberfläche
schaffen, auf der versehentlich Inhalt landen könnte — gegen die Privacy-Grenze.
