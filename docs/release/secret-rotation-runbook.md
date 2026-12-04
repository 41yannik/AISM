# Secret-Rotation: Runbook

Was zu tun ist, wenn ein Zugangsdatum in diesem Repository exponiert wurde.
Ergänzt das präventive Gate (`lefthook.yml` pre-commit/pre-push, `security.yml`
Job „Secrets") um den Nachlauf, den Katalogzeile `CRY-002` verlangt.

## Grundsatz

**Ein einmal exponiertes Secret gilt als kompromittiert, auch wenn der Commit
nie gepusht wurde und auch wenn er sofort wieder entfernt wird.** Entfernen aus
der Historie ersetzt die Rotation nicht, es ergänzt sie. Reihenfolge immer:
erst ungültig machen, dann aufräumen.

## Was als Exposition zählt

- gitleaks meldet einen Fund (lokal, im pre-commit/pre-push-Hook oder im
  CI-Job „Secrets")
- ein Zugangsdatum stand in einem Commit, Branch, Issue, PR-Kommentar oder in
  einer Build-Ausgabe, egal wie kurz
- ein Zugangsdatum lag in einer Datei, die versehentlich getrackt wurde

Kein Fall für dieses Runbook: Testfixtures mit offensichtlich synthetischen
Werten. Diese gehören in die gitleaks-Allowlist, nicht in eine Rotation.

## Sofortmaßnahmen (dieselbe Sitzung)

1. **Nicht pushen.** Ist der Fund lokal, bleibt er lokal.
2. **Reichweite feststellen:** Ist der Commit nur lokal, schon auf einem
   Remote-Branch, oder bereits auf `main`?
3. **Rotieren** nach der Tabelle unten. Erst danach die Historie bereinigen.
4. **Vorfall notieren:** Datum, betroffene Secret-Klasse, Reichweite,
   Rotationszeitpunkt. Der Eintrag gehört zu dieser Datei, nicht in eine
   Commit-Message.

## Secret-Klassen in diesem Projekt

Das Repository enthält bewusst keine Produktivsecrets (`CRY-001`). Real
existieren derzeit nur diese Klassen:

| Klasse | Wo sie liegt | Rotation |
|---|---|---|
| GitHub Actions Secrets (aktuell: keine gesetzt) | Repo-Settings, nie im Repo | Settings → Secrets → Wert ersetzen; der nächste Workflowlauf nutzt den neuen Wert |
| Persönliches GitHub-Token / `gh`-Auth | Keychain der Entwicklungsmaschine | Token auf github.com widerrufen, `gh auth login` neu, alte Sessions beenden |
| Developer-ID-Zertifikat und Notary-Credentials (noch nicht ausgestellt) | Apple Developer Account, lokale Keychain | Zertifikat widerrufen, neu ausstellen, App-spezifisches Passwort neu erzeugen; danach neu signieren und notarisieren |
| Lokales Installationstoken des OTLP-Empfängers | zur Laufzeit lokal erzeugt, nie im Repo | App neu starten; das Token wird neu erzeugt, alte Werte sind wertlos |

Kommt eine neue Klasse hinzu (Merchant-of-Record-Key, Lizenz-Signierschlüssel),
gehört sie vor der ersten Nutzung in diese Tabelle.

## Historie bereinigen (nach der Rotation)

- Nur lokal, letzter Commit: `git commit --amend` beziehungsweise
  `git rebase -i` auf den betroffenen Commit.
- Bereits auf einem Remote-Branch: Branch nach der Rotation neu aufbauen. Ein
  Force-Push auf einen geteilten Branch ist eine bewusste Entscheidung des
  Betreibers, kein Schritt für einen autonomen Lauf (siehe `AGENTS.md`).
- Bereits auf `main`: Historie nicht umschreiben. `main` ist per Branch
  Protection linear und ohne Force-Push. Die Rotation ist hier die vollständige
  Maßnahme; der alte Wert bleibt in der Historie und ist deshalb dauerhaft
  ungültig zu halten.

## Gate-Nachweis

Der Push-Schutz ist wirksam, nicht nur konfiguriert:

- `.git/hooks/pre-commit` und `.git/hooks/pre-push` sind installiert
  (lefthook). Pre-Commit prüft die Staging-Area (`gitleaks git --staged`),
  Pre-Push die volle Historie (`gitleaks git`).
- Verifikationslauf 2026-08-13 gegen ein lokales Testremote in einem separaten
  Worktree, `origin` wurde nicht berührt:
  - Ein Commit mit einem synthetisch erzeugten Token im GitHub-PAT-Format
    wurde vom **Pre-Commit-Hook** abgelehnt („leaks found: 1", exit status 1);
    der Commit entstand nicht.
  - Nach bewusstem Umgehen per `--no-verify` wurde derselbe Stand vom
    **Pre-Push-Hook** abgelehnt („leaks found: 1", `error: failed to push some
    refs`); das Testremote blieb auf dem vorherigen Commit stehen.
  - Testbranch, Testremote und Worktree wurden danach entfernt; `gitleaks git`
    meldet wieder 416 Commits ohne Fund.
- **Wichtig für die Testwahl:** Dokumentationsbeispiele wie
  `AKIAIOSFODNN7EXAMPLE` sind in gitleaks allowlisted und werden nicht
  gemeldet. Ein Gate-Test mit solchen Werten sieht wie ein Gate-Versagen aus,
  ist aber nur ein untauglicher Testwert.
- CI ergänzt denselben Scan als Required Check „Secrets" auf `main`.
