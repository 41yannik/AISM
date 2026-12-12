# CLI/IPC-Testabdeckung

**Katalog-Zeile:** TST-001 — Jede API-Route braucht mindestens einen
Integrationstest für den Erfolgsfall und einen für einen Fehlerfall.

**Geltungsweise für AISM:** Es gibt keine öffentlichen HTTP-Routen. Der
analoge Vertrag sind die lokalen CLI-/IPC-Pfade: das headless `aism`-CLI
(`relay`, `emit`, `tracking`, `install-hooks`, `launch`/`serve`), der
owner-only Unix-Socket (`EventSocketServer`) und der Loopback-OTLP-Receiver.
Die Zuordnung unten deckt je Pfad Erfolgs- und Fehlerfall über die
Integrationstests in `AISMCLITests/CLIEndToEndTests.swift` und den
Server-/OTLP-Targets ab.

Pfade als `Testtarget/Datei.Testmethode`; vollständig unter
`Tests/<Target>/<Datei>.swift`.

| CLI-/IPC-Pfad | Erfolgsfall | Fehlerfall |
| --- | --- | --- |
| `aism relay` (offline suppression, restart and exact Codex response) | `AISMCLITests/CLIEndToEndTests.testOfflineRelayIsFastSilentAndExitsZero` | `AISMCLITests/CLIEndToEndTests.testQuitDiscardsHooksWithAStaleSocketAndRestartReceivesImmediately` |
| `aism emit` (explizite Emit-Grenze) | `AISMCLITests/CLIEndToEndTests.testExplicitProviderEventsFlowForAllRequestedVendors` | `AISMCLITests/CLIEndToEndTests.testLaunchRejectsUnsupportedProviderWithoutSideEffects` |
| `aism doctor` (read-only Selbstprüfung, schreibt nichts) | `AISMCLITests/CLIEndToEndTests.testDoctorPassesWithServeRunningAndFailsAfterItStops`, `AISMCLITests/CLIEndToEndTests.testDoctorReportsPendingConsentAndOptOutAsDecisionsNotFaults` | `AISMCLITests/CLIEndToEndTests.testDoctorOfflineFailsWithTypedReasonsAndWritesNothing`, `AISMCLITests/CLIEndToEndTests.testDoctorReportsAnUnreadableStateAndExitsOne` |
| `aism help` (deckt jeden dokumentierten Befehl) | `AISMCLITests/CLIEndToEndTests.testHelpExitsZeroAndListsEveryDocumentedCommand` | `AISMCLITests/CLIEndToEndTests.testUnknownCommandExitsNonZero` |
| `aism tracking` (Unterbefehl-Dispatch) | `AISMCLITests/CLIEndToEndTests.testTrackingStatusJSONIsStructuralAndWorksWithoutState` | `AISMCLITests/CLIEndToEndTests.testTrackingRejectsUnknownAndMissingSubcommandsWithoutSideEffects` |
| `aism tracking status --json` | `AISMCLITests/CLIEndToEndTests.testTrackingStatusJSONIsStructuralAndWorksWithoutState` | `AISMCLITests/CLIEndToEndTests.testStatusShowsUncertainWhenServeIsDown` |
| `aism tracking self-test` | `AISMCLITests/CLIEndToEndTests.testSelfTestEchoesNonceAndCreatesNoSessionState` | `AISMCLITests/CLIEndToEndTests.testSelfTestOfflineFailsFastWithMachineReadableReason` |
| `aism tracking shadow` | `AISMCLITests/CLIEndToEndTests.testTrackingShadowReportsConflictFreeDaysFromTheLog` | `AISMCLITests/CLIEndToEndTests.testTrackingShadowFailsWhenNoShadowDataExists` |
| `aism install-hooks` / `uninstall-hooks` | `AISMCLITests/CLIEndToEndTests.testInstallAndUninstallHooksRoundTrip` | `AISMCLITests/SocketArgumentTests.testInstallHooksRejectsOverlongSocketPath` |
| `aism launch` / `serve` (Host-Start, geordneter Shutdown) | `AISMCLITests/CLIEndToEndTests.testAnOrderlyShutdownWritesWhatWasStillCoalesced` | `AISMCLITests/CLIEndToEndTests.testStatusShowsUncertainWhenServeIsDown` |
| Unix-Socket (`EventSocketServer`, owner-only) | `ServerKitTests/ServerTests` (Ingestion-Pfad) | `ServerKitTests/ServerTests` (invalid/decode-Fälle) |
| Loopback-OTLP-Receiver | `OTLPKitTests/OTLPHTTPReceiverTests.testRequiresBearerAndAcceptsOnlyAuthenticatedProtobuf` | `OTLPKitTests/OTLPHTTPReceiverTests.testStartThrowsWhenPortIsOccupied` |

**Offene Lücke:** `aism tracking hosts`, `tracking nav-capture` und
`tracking resolve` lesen bei jedem Aufruf die echten Fenster dieses Macs über
die Bedienungshilfen. Ein Erfolgsfall lässt sich deshalb nicht offline und
ohne echte Fenster abnehmen; abgedeckt ist nur der gemeinsame Dispatch-
Fehlerfall oben. Ihr Erfolgsfall gehört zur realen Host-Matrix.
