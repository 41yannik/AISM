# ADR-010 — MVP-Sprache und Lokalisierungsbasis

**Status:** angenommen für Version 0.1 Beta
**Datum:** 2026-07-22

Version 0.1 wird mit deutscher Produktoberfläche freigegeben. Eine halb übersetzte zweite Sprache ist kein RC-Ziel. Alle in Phase E neu eingeführten Onboarding-, Privacy-, Info- und Löschtexte liegen in `AppKitUI`-Lokalisierungsressourcen (`de.lproj` plus deutscher Base-Fallback). Bestehende programmgenerierte Bestandsstrings werden nicht in einem risikoreichen Gesamtumbau migriert.

Eine weitere Sprache wird später bildschirmweise ergänzt und benötigt eigene UI-/VoiceOver-Abnahme. Technische Dokumentation darf weiterhin Englisch oder Deutsch sein; rechtlich freizugebende Assets folgen der Sprache des tatsächlichen Vertriebsgebiets.
