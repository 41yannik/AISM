# ADR-009: Phase-E-Vertrieb und Geschäftsmodell

**Status:** Superseded (2026-12-04) by the MIT Open-Source release decision ([oss-release-decision-2026-12-04.md](../release/oss-release-decision-2026-12-04.md)). Proprietary licensing and paid distribution plans are retired; AISessionMonitor is published under the MIT License on GitHub (`41yannik/AISM`), with ad-hoc DMGs distributed as GitHub Pre-Releases while notarized direct downloads remain NO-GO.
**Datum:** 2026-07-22 (superseded 2026-12-04)
**Geltungsbereich:** Phase E und Version 0.1 Beta (historisch)

## Kontext

AISessionMonitor verändert mit ausdrücklicher Nutzeraktion Claude-Code-Hooks unter `~/.claude`, betreibt einen lokalen Unix-Socket und hält lokalen State unter Application Support. Zu Beginn von Phase E verwendete der Phase-D-Pfad noch eine private AX-Funktion; E2 hat sie durch eine öffentliche, tokenbasierte Registry ersetzt. Der Mac App Store verlangt zusätzlich App Sandbox; ein Storepfad bleibt deshalb ein eigener Integrationsumbau und kein Packagingdetail.

Auf dem aktuellen Entwicklungsgerät sind `notarytool`, aber keine gültige Codesigning-Identität vorhanden.

## Entscheidung

1. Der erste RC wird als **kostenlose, nicht monetarisierte macOS-Beta** geplant.
2. Der Vertrieb erfolgt **direkt als Developer-ID-signiertes und notarisiertes ZIP**.
3. Die empfohlene Installation ist `/Applications/AISessionMonitor.app`.
4. Version 0.1 besitzt keinen eingebauten Updater. Updates werden als neues signiertes ZIP installiert; State und Hooks bleiben erhalten beziehungsweise werden über den vorhandenen Repairpfad aktualisiert.
5. Der Mac App Store, Verkauf, Abo, Werbung, Affiliate-Links und App-eigener Vertragsschluss sind nicht Teil dieses RC.
6. Ein späterer Store- oder Commercezweig benötigt eine eigene Spec und eine neue ADR.
7. Die private AX-Funktion ist entfernt und wird durch ein statisches CI-Gate ausgeschlossen. Direct Distribution ist keine Ausnahme von der Public-API-Qualitätsgrenze.

## Folgen

- DSA-Trader- und App-Privacy-Formulare in App Store Connect sind keine RC-Gates.
- Developer ID, Hardened Runtime, Notarisierung, Stapling und Gatekeeper sind harte technische Gates.
- Support-, Datenschutz- und Anbieterinformationen bleiben vor öffentlichem Download erforderlich und werden extern freigegeben.
- AGB/EULA, Widerrufs- und Zahlungsfunktionen werden nicht ohne ein entsprechendes Geschäftsmodell implementiert.
- Ohne Developer-ID-Zertifikat und Notary-Credentials kann lokal nur der credential-freie Teil der Releasepipeline verifiziert werden; ein RC bleibt dann No-Go.

## Alternativen

### Mac App Store

Zurückgestellt. Benötigt mindestens Sandbox-/Dateizugriffsdesign, ausschließlich öffentliche APIs, Storemetadaten und App Review.

### Unsigned oder ad hoc veröffentlichen

Verworfen. Das aktuelle ad-hoc Bundle ist ausschließlich ein lokales Entwicklungsartefakt.

### Bezahlter Direct Download

Zurückgestellt. Würde Commerce-, Lizenz-, Steuer- und Verbraucherpflichten in den Scope ziehen, bevor der technische Kern real abgenommen ist.

## Revisit

Nach einem stabilen kostenlosen Beta-RC und realen Nutzertests wird entschieden, ob ein Updater, ein Bezahlmodell oder ein Mac-App-Store-Zweig wirtschaftlich und architektonisch sinnvoll ist.
