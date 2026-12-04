# Phase-E QA-Nachweis — 2026-07-22

## Referenzsystem

| Merkmal | Wert |
|---|---|
| Gerät | MacBook Air, Mac14,2 |
| Chip/RAM | Apple M2, 8 GB |
| macOS | 26.5.2 (25F84), arm64 |
| Terminal | 2.15 (470.2) |
| Cursor | 3.9.16, Bundle `com.todesktop.230313mzl4w4u92`, ungewöhnlicher Installationspfad `/Applications/Applications/Cursor.app` |
| Signing | 0 gültige Code-Signing-Identitäten |
| notarytool | 1.1.2 (41) |

## Ausgeführte Nachweise

- Isolierter Start des gepackten App-Bundles mit temporärem Socket, State und Claude-Settingspfad.
- First-Run-Fenster visuell geprüft: keine abgeschnittenen Texte, verständliche drei Schritte, optionales AX klar erklärt, Abschluss vor Hookinstallation deaktiviert, Dark Mode lesbar.
- Socket und State mit `0600`, temporäres Elternverzeichnis `0700`.
- Nach 5:30 Minuten Leerlauf: einzelner `ps`-Messpunkt `0.0 % CPU`, `8.80 MiB RSS`. Das ist ein Smoke-Messpunkt, keine Zeitreihe.
- SIGTERM: Prozess beendet und Socket entfernt.
- 40 lokale Hookereignisse über echten Relay → Unix-Socket → Validierung → geordnete Ingestion → atomare Persistenz: p50 `20.409 ms`, p95 `27.126 ms`, max `49.355 ms`. Das ist ein Hook-to-Persist-Proxy; die geforderte Hook-to-UI-Endmessung bleibt offen.
- CLI-End-to-End: sieben Fälle grün, darunter markiertes `SECRET-PROMPT`, Offline-Relay, Restart-Degradation und Installerroundtrip.
- Credential-freies Releaseartefakt: App, ZIP und SHA-256 geprüft; Bundlewerte `0.1.0 (1), Direct-Beta`; Start/Status/Shutdown grün.

## Nicht als bestanden gewertete Gates

1. Die 13-Fälle-AX-Matrix wurde nicht ausgeführt: der isolierte App-Lauf hatte keine AX-Freigabe. Zum damaligen Phase-E-Stand lag Cursor 3.9.16 zudem außerhalb der Capabilitytabelle; der spätere Restplan ergänzt die Fixture, aber weiterhin keinen realen Navigationsnachweis.
2. Hook-to-UI, AX-Frische und Panelöffnungszeit benötigen einen UI-/AX-fähigen Messlauf.
3. VoiceOver-Reihenfolge und vergrößerte Schrift benötigen manuelle Bedienung; der visuelle Default-/Dark-Mode-Smoke ersetzt das nicht.
4. Sleep/Wake, Space, Fullscreen, Stage Manager, minimiertes Fenster, Trust revoke/grant und Clean-User-Beta bleiben real auszuführen.
5. Der 5-Minuten-Idlewert ist nur ein Endpunkt; für ein RC werden Zeitreihe und Grenzwerte im Releaseprotokoll ergänzt.

## Betriebsfälle mit automatisiertem Nachweis

| Fall | Nachweis |
|---|---|
| Restart/recovery | Live-State wird beim Writerstart stale persistiert; Tests grün |
| Crash/Server down | `status` zeigt unsicher, nicht working; E2E grün |
| beschädigter/neuer State | Quarantäne bzw. expliziter Recoveryfehler; Tests grün |
| nicht schreibbares Verzeichnis | typisierter Persistence-Health-Fehler; Tests grün |
| Offline-Relay | schnell, still, Exit 0; E2E grün |
| Hook-Pfaddrift | Diagnose/Repair und Installerfixtures grün |
| zweiter App-/Serverstart | Statepfadbasierter Lock; ServerHost-Test grün |
| unbekannte Hostversion | konservative Fähigkeiten statt optimistischer Navigation; Tests grün |

**QA-Entscheidung:** technische Teilbaseline bestanden; E6-Gesamtgate offen.

## Funktionsrestplan-Recheck

Nach Umsetzung von Optimierungscodex 12 wurde die technische Baseline vollständig neu erzeugt:

| Nachweis | Ergebnis |
|---|---|
| Clean-Buildtests | `313,48 s`, keine Compilerwarnung |
| Testsuite | final `381` Tests, `0` Fehler, `6,935 s` |
| Multi-Provider-E2E | acht kanonische Provider über `emit`; Provider-/Privacy-State geprüft |
| Privatsymbol-Sweep | sauber |
| Releasebuild | `131,73 s` |
| Bundle | `0.1.0 (1)`, Direct-Beta, arm64, ad-hoc, gültige Codesign-Prüfung |
| ZIP | `892555` Bytes |
| SHA-256 | `26bddd6546ef90641870d426ced3e4daedd3e593c4858e3aa5131af70366b897` |

Umgebungsprüfung: Claude, Codex, Gemini, Grok, Kimi, Qwen und Vibe sind nicht als CLI installiert. Cursor 3.9.16 liegt unter `/Applications/Applications/Cursor.app`, Terminal 2.15 unter `/System/Applications/Utilities/Terminal.app`; der Prüfprozess ist nicht für Bedienungshilfen freigegeben. Automatische reale Providerhooks und die AX-Matrix bleiben daher unbestanden. Das Multi-Provider-E2E belegt die gemeinsame Adaptergrenze, nicht die Konfiguration fremder Clients.

**Aktualisierte QA-Entscheidung:** automatisierter Quell- und Paketpfad bestanden; reale Provider-, AX-, VoiceOver-, Plattform- und Performanceabnahme bleibt Release-No-Go.
