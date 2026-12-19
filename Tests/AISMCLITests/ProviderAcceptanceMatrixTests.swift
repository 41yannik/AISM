import DomainCore
import XCTest

extension CLIEndToEndTests {
    /// Boundary acceptance, not evidence that the corresponding real client
    /// emits these events. Every catalog entry shares the same session IDs and
    /// workspace so both provider and session identity must survive ingestion.
    func testEveryCatalogProviderPreservesIndependentSessionsAcrossLifecycle() throws {
        try startServe()
        let providers = AIProviderCatalog.all.map(\.id)
        for provider in providers {
            for session in ["matrix-primary", "matrix-control"] {
                try emitMatrixEvent("working", provider: provider, session: session)
            }
        }
        try waitForMatrix(providers: providers, activity: "working")

        let transitions: [(event: String, activity: String, reason: String?)] = [
            ("permission", "needsInput", "permission"),
            ("permission-resolved", "working", nil),
            ("needs-input", "needsInput", "question"),
            ("working", "working", nil),
            ("finished", "turnFinished", nil),
            ("working", "working", nil),
            ("interrupt", "needsInput", "interrupted"),
            ("working", "working", nil),
            ("error", "error", nil),
        ]
        for transition in transitions {
            for provider in providers {
                try emitMatrixEvent(transition.event, provider: provider)
            }
            try waitForMatrix(
                providers: providers, activity: transition.activity,
                reason: transition.reason)
        }

        for provider in providers {
            try emitMatrixEvent("ended", provider: provider)
        }
        try waitForMatrix(providers: providers, activity: "error", ended: true)
        for provider in providers {
            try emitMatrixEvent("start", provider: provider)
        }
        try waitForMatrix(providers: providers, activity: "idle")

        for provider in providers {
            for session in ["matrix-primary", "matrix-control"] {
                try emitMatrixEvent("ended", provider: provider, session: session)
            }
        }
        try waitForStatus(containing: "no sessions")
    }

    /// Model identities must reach state only for verified producer contracts;
    /// the client ID must never be replaced by the model vendor.
    func testEveryCatalogProviderEnforcesModelContractThroughPersistence() throws {
        try startServe()
        let providers = AIProviderCatalog.all.map(\.id)
        for provider in providers {
            try emitMatrixEvent(
                "start", provider: provider,
                extra: ["--model", "deepseek-v4-pro"])
        }
        let records = try waitForMatrixRecords { $0.count == providers.count }
        for provider in providers {
            let record = try XCTUnwrap(records["\(provider)#matrix-primary"], provider)
            let evidence = try XCTUnwrap(record["evidence"] as? [String: Any])
            let metadata = try XCTUnwrap(evidence["metadata"] as? [String: Any])
            let model = metadata["modelIdentityEvidence"] as? [String: Any]
            if [
                "qwen-code", "opencode", "mimo-code", "muse-code",
                "claude-code", "codex", "cursor", "antigravity",
            ].contains(provider) {
                let identity = try XCTUnwrap(model?["identity"] as? [String: String], provider)
                XCTAssertEqual(identity["modelID"], "deepseek-v4-pro", provider)
                XCTAssertEqual(identity["vendorID"], "deepseek", provider)
            } else {
                XCTAssertNil(model, "\(provider) has no verified model producer contract")
            }
        }
    }

    private func emitMatrixEvent(
        _ event: String, provider: String, session: String = "matrix-primary",
        extra: [String] = []
    ) throws {
        let result = try run(
            [
                "emit", "--socket", socketPath, "--provider", provider,
                "--session", session, "--event", event,
                "--cwd", "/tmp/aism-shared-provider-fixture",
            ] + extra)
        XCTAssertEqual(result.status, 0, "\(provider)/\(session)/\(event)")
    }

    private func waitForMatrix(
        providers: [String], activity: String, reason: String? = nil, ended: Bool = false
    ) throws {
        var mismatch = "no readable snapshot"
        _ = try waitForMatrixRecords(
            detail: "Expected \(activity), ended=\(ended). Last mismatch: \(mismatch)"
        ) { records in
            mismatch = "record count \(records.count) of \(providers.count * 2)"
            guard records.count == providers.count * 2 else { return false }
            for provider in providers {
                for session in ["matrix-primary", "matrix-control"] {
                    mismatch = "\(provider)/\(session)"
                    guard let record = records["\(provider)#\(session)"],
                        let evidence = record["evidence"] as? [String: Any],
                        let status = evidence["providerStatus"] as? [String: Any],
                        let value = status["activity"] as? [String: Any],
                        let liveness = evidence["liveness"] as? [String: Any],
                        let assessment = liveness["assessment"] as? [String: Any]
                    else { return false }
                    mismatch += " activity=\(value.keys.sorted()) lifecycle=\(assessment.keys.sorted())"
                    let primary = session == "matrix-primary"
                    guard value[primary ? activity : "working"] != nil,
                        status["confidence"] as? String == "exact",
                        assessment[primary && ended ? "ended" : "live"] != nil
                    else { return false }
                    if primary, let reason {
                        let detail = value["needsInput"] as? [String: String]
                        guard detail?["_0"] == reason else { return false }
                    }
                }
            }
            return true
        }
    }

    private func waitForMatrixRecords(
        detail: @autoclosure () -> String = "No matching records",
        matching predicate: ([String: [String: Any]]) -> Bool
    ) throws -> [String: [String: Any]] {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if let data = try? Data(contentsOf: stateURL),
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let records = root["sessions"] as? [String: [String: Any]],
                predicate(records)
            {
                return records
            }
            usleep(50_000)
        }
        XCTFail("Catalog-wide persisted-state acceptance predicate did not converge. \(detail())")
        throw NSError(domain: "AISessionMonitorTests.ProviderMatrix", code: 1)
    }
}
