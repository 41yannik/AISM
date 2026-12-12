# Akzeptanztest-Register je Feature

**Katalog-Zeile:** PRD-002 — Für jedes Feature ist ein Akzeptanztest definiert,
der den Erfolgsfall und mindestens zwei Fehlerfälle abdeckt.

**Geltungsweise für AISM:** AISM besitzt kein separates Akzeptanztest-Harness
jenseits der XCTest-Suite und des `VisualRenderHarness`. Der
Akzeptanznachweis eines Features ist deshalb sein Erfolgs- plus mindestens zwei
Fehler-/Negativfälle in genau dieser Suite. Die Zuordnung ist unten je Feature
festgehalten; alle genannten Testmethoden existieren und laufen im normalen
Suite-Lauf.

Pfade als `Testtarget/Testklasse.Testmethode`; die Klasse oder eine Erweiterung
davon liegt in einer Datei unter `Tests/<Target>/` (etwa
`CLIEndToEndTests+Doctor.swift`). `scripts/check-current-docs.sh` bricht ab,
sobald eine genannte Klasse oder Methode nicht existiert. Testzahlen stehen
nur in der [technischen Baseline](current-technical-baseline.md).

| Feature | Erfolgsfall | Fehlerfall 1 | Fehlerfall 2 |
| --- | --- | --- | --- |
| Menüleisten-Icon + Rail (neutral, zustandsunabhängig) | `AppKitUITests/SessionMonitorIconRendererTests.testMenuBarUsesAStateIndependentSessionMonitorGlyph` | `UIModelTests/StatusItemModelTests.testUnknownConfidenceNeverCountsAsConfidentWorking` | `UIModelTests/StatusItemModelTests.testStaleVisibleCountedAsUncertainClosedHiddenFinishedReady` |
| Session Board (fest, Legende, Tabelle, Protokoll, Einklappen) | `UIModelTests/SessionBoardTests.testBoardLayoutIsFixed` | `UIModelTests/SessionBoardTests.testBoardRowsMapMissingWindowToKeinFenster` | `UIModelTests/SessionBoardTests.testBoardMarksChildDerivedStatusAndDisablesNavigation` |
| Session-Zustände (working/waiting/finished/error/stale/closed) | `DomainCoreTests/ReducerTests` (Zustandsübergänge) | `UIModelTests/StatusItemModelTests.testUnknownConfidenceNeverCountsAsConfidentWorking` | `UIModelTests/StatusItemModelTests.testStaleVisibleCountedAsUncertainClosedHiddenFinishedReady` |
| Globaler Hotkey `⌥⌘M` (konfigurierbar) | `UIModelTests/HotkeyConfigTests.testDefaultToggleIsOptCmdM` | `UIModelTests/HotkeyConfigTests.testRejectsNoModifier` | `UIModelTests/HotkeyConfigTests.testRejectsUnknownKey` |
| Hook-Setup (Claude, Codex, Gemini, Kimi, Qwen + Codex OTel, fremderhaltend) | `InstallerKitTests/InstallerTests.testInstallIntoMissingFileCreatesAllManagedHooks` | `InstallerKitTests/InstallerTests.testInstallWithMalformedHooksThrowsAndLeavesFileUntouched` | `InstallerKitTests/InstallerTests.testInstallPreservesForeignSettingsAndHooks` |
| Codex-Diagnostik (Hooks, OTel, App Server, Recovery, Liveness) | `AppCoreTests/DiagnosticsProjectionTests.testMultipleProvidersEachKeepTheirOwnChannelsGrouped` | `AppCoreTests/DiagnosticsProjectionTests.testChannelRemedySuggestsTheFixOnlyWhenNotObserved` | `AppCoreTests/DiagnosticsProjectionTests.testHealthSectionShowsANoticeUntilFirstChecked` |
| Provider capability levels (structural source, adapter, declaration) | `DomainCoreTests/ProviderCapabilityTests.testGrokChannelCapabilitiesReflectCurrentImplementation` | `DomainCoreTests/ProviderCapabilityTests.testStubProvidersHaveNoInstallerAndDeclaredSource` | `AISMCLITests/CLIEndToEndTests.testLaunchRejectsUnsupportedProviderWithoutSideEffects` |
| Codex `session_meta`-Klassifikation | `SessionSourceKitTests/CodexSessionLabelReaderTests.testLabel_exactJoinHit` | `SessionSourceKitTests/CodexSessionLabelReaderTests.testLabel_exactJoinMissReturnsNil` | `SessionSourceKitTests/CodexSessionLabelReaderTests.testLabel_rejectsUnsanitaryThreadName` |
| Relay über Unix-Socket (schnell, nicht blockierend, owner-only) | `AISMCLITests/CLIEndToEndTests.testHookEventsFlowEndToEnd` | `AISMCLITests/CLIEndToEndTests.testQuitDiscardsHooksWithAStaleSocketAndRestartReceivesImmediately` | `AISMCLITests/CLIEndToEndTests.testStatusShowsUncertainWhenServeIsDown` |
| State V5 / geordnete Status-, Parent- und Modell-Evidenz / atomare Migration | `PersistenceTests/MigrationTests.testCurrentV5ModelIdentityEvidenceRoundTrips` | `DomainCoreTests/ModelIdentityTests.testOlderOrWeakerDisagreementCannotOverrideOrConflict` | `PersistenceTests/MigrationTests.testV4ParentLinkMigratesIntoV5WithoutInventingModelIdentity` |
| Deterministic Fusion (Provenance, TTL, Konflikt→unklar) | `DomainCoreTests/FusionMatrixTests.testAXMayFillInAfterExactHookTTLExpiresButOnlyHeuristic` | `DomainCoreTests/FusionMatrixTests.testAXCannotOverrideFreshHookStatus` | `UIModelTests/SessionDisplayProjectionTests.testShadowKeepsChildVisibleBecauseLegacyCannotProjectMergedLedger` |
| OTLP-Receiver (Loopback, authentifiziert, Allowlist) | `OTLPKitTests/OTLPLogsParserTests.testMapsAllowlistedLifecycleAttributesAndDropsBody` | `OTLPKitTests/OTLPHTTPReceiverTests.testStartThrowsWhenPortIsOccupied` | `OTLPKitTests/OTLPLogsParserTests.testRejectsMalformedAndOversizedProtobuf` |
| Fensterkorrelation + Klick-Sprung (evidence-backed, Ambiguity-Retry) | `AppCoreTests/NavigationControllerTests.testAVerifiedJumpOffersTheWayBack` | `AppCoreTests/NavigationControllerTests.testAmbiguousRefusesWithoutSeenOrRaise` | `AppCoreTests/NavigationControllerTests.testWrongWindowAfterRaiseFailsWithoutSeen` |
| Diagnose (Hooks, Host-Health, Persistenz, Integration) | `UIModelTests/HealthSnapshotTests.testHealthyLines` | `UIModelTests/HealthSnapshotTests.testDegradedPersistenceShowsDetail` | `UIModelTests/HealthSnapshotTests.testUnknownRecoveryReasonFallsBackToTheRawValue` |
| Erststart-Setup + sessionfreier Relay-Selbsttest | `AppCoreTests/OnboardingSelfTestSocketEndToEndTests.testRealRelayPassesAgainstReceiverWithoutCreatingASession` | `AppCoreTests/OnboardingSelfTestServiceTests.testRawOrUnknownChildOutputNeverReachesOnboardingCopy` | `AppCoreTests/OnboardingSelfTestSocketEndToEndTests.testRealRelaySelfTestDoesNotReadStandardInput` |
| Version-/Privacy-Oberfläche + Löschung | `AppKitUITests/InfoSettingsResourceTests.testPrivacyDetailsActuallyLoad` | `AppKitUITests/AppSigningStatusTests.testMissingSignalsRemainUnknown` | `SessionStoreKitTests/SessionStoreTests.testClearSessionDataKeepsCurrentStateWhenPersistenceFails` |
| Headless CLI (relay, emit, tracking, shadow, launch, serve) | `AISMCLITests/CLIEndToEndTests.testTrackingStatusJSONIsStructuralAndWorksWithoutState` | `AISMCLITests/CLIEndToEndTests.testUnknownCommandExitsNonZero` | `AISMCLITests/CLIEndToEndTests.testTrackingShadowFailsWhenNoShadowDataExists` |
| Zustandsmatrix der Oberflächen (Empty States, Nutzungskarten, Selbsttest, Anbieterzeilen, Signalpunkte) | `AppKitUITests/ViewStateMatrixTests.testEveryEmptyStateRendersInsideItsBoxAndSpeaksItsTitle` | `AppKitUITests/ViewStateMatrixTests.testEveryUsageCardQuotaStateRendersInsideTheOverview` | `AppKitUITests/ViewStateMatrixTests.testEveryProviderSignInStateRendersItsRowAndDetailSheet` |
