import XCTest
import DomainCore
import HookContract
@testable import RelayKit

final class RuntimeBridgeTests: XCTestCase {
    func testCodexStatusNotificationMapsOnlyStructuralFields() {
        let observer = RuntimeProtocolObserver(provider: "codex")
        let line = """
            {"jsonrpc":"2.0","method":"thread/status/changed","params":{"threadId":"t-1","status":{"type":"active","activeFlags":[]},"prompt":"SECRET"}}

            """
        let signals = observer.consume(
            Data(line.utf8), direction: .providerToClient)

        XCTAssertEqual(
            signals,
            [
                RuntimeLifecycleSignal(
                    provider: "codex",
                    sessionID: "t-1",
                    hookEventName: "UserPromptSubmit")
            ])
        XCTAssertFalse(String(describing: signals).contains("SECRET"))
    }

    func testCodexStatusFlagsMapApprovalBeforeUserInput() {
        let observer = RuntimeProtocolObserver(provider: "codex")
        let approval = """
            {"jsonrpc":"2.0","method":"thread/status/changed","params":{"threadId":"t-1","status":{"type":"active","activeFlags":["waitingOnUserInput","waitingOnApproval"]}}}

            """
        let question = """
            {"jsonrpc":"2.0","method":"thread/status/changed","params":{"threadId":"t-1","status":{"type":"active","activeFlags":["waitingOnUserInput"]}}}

            """

        XCTAssertEqual(
            observer.consume(Data(approval.utf8), direction: .providerToClient),
            [
                RuntimeLifecycleSignal(
                    provider: "codex", sessionID: "t-1",
                    hookEventName: "PermissionRequest")
            ])
        XCTAssertEqual(
            observer.consume(Data(question.utf8), direction: .providerToClient),
            [
                RuntimeLifecycleSignal(
                    provider: "codex", sessionID: "t-1",
                    hookEventName: "Notification",
                    notificationType: NotificationKind.agentNeedsInput.rawValue)
            ])
    }

    func testCodexTurnCompletedUsesFinalStatusAndUnknownFailsClosed() {
        for (status, event) in [
            ("completed", "Stop"),
            ("interrupted", "Interrupt"),
            ("failed", "StopFailure"),
        ] {
            let observer = RuntimeProtocolObserver(provider: "codex")
            let line = """
                {"jsonrpc":"2.0","method":"turn/completed","params":{"threadId":"t-1","turn":{"status":"\(status)"}}}

                """
            XCTAssertEqual(
                observer.consume(Data(line.utf8), direction: .providerToClient)
                    .map(\.hookEventName),
                [event])
        }
        let observer = RuntimeProtocolObserver(provider: "codex")
        let unknown = """
            {"jsonrpc":"2.0","method":"turn/completed","params":{"threadId":"t-1","turn":{"status":"future"}}}

            """
        XCTAssertTrue(
            observer.consume(Data(unknown.utf8), direction: .providerToClient).isEmpty)
    }

    func testCodexParallelApprovalResolvesOnlyAfterLastRequest() {
        let observer = RuntimeProtocolObserver(provider: "codex")
        func request(_ id: Int) -> Data {
            Data(
                """
                {"jsonrpc":"2.0","id":\(id),"method":"item/commandExecution/requestApproval","params":{"threadId":"t-1","command":"SECRET-COMMAND"}}

                """.utf8)
        }
        func resolved(_ id: Int) -> Data {
            Data(
                """
                {"jsonrpc":"2.0","method":"serverRequest/resolved","params":{"threadId":"t-1","requestId":\(id)}}

                """.utf8)
        }

        XCTAssertEqual(
            observer.consume(request(1), direction: .providerToClient)
                .map(\.hookEventName),
            ["PermissionRequest"])
        XCTAssertEqual(
            observer.consume(request(2), direction: .providerToClient)
                .map(\.hookEventName),
            ["PermissionRequest"])
        let first = observer.consume(resolved(1), direction: .providerToClient)
        XCTAssertEqual(first.map(\.hookEventName), ["PermissionRequest"])
        XCTAssertFalse(String(describing: first).contains("SECRET-COMMAND"))
        XCTAssertEqual(
            observer.consume(resolved(2), direction: .providerToClient)
                .map(\.hookEventName),
            ["PermissionResult"])
    }

    func testCodexRequestResolutionIsScopedToThreadAndType() {
        let observer = RuntimeProtocolObserver(provider: "codex")
        func request(_ thread: String, method: String) -> Data {
            Data(
                """
                {"jsonrpc":"2.0","id":7,"method":"\(method)","params":{"threadId":"\(thread)"}}

                """.utf8)
        }
        func resolved(_ thread: String) -> Data {
            Data(
                """
                {"jsonrpc":"2.0","method":"serverRequest/resolved","params":{"threadId":"\(thread)","requestId":7}}

                """.utf8)
        }

        _ = observer.consume(
            request("t-1", method: "item/commandExecution/requestApproval"),
            direction: .providerToClient)
        _ = observer.consume(
            request("t-2", method: "item/tool/requestUserInput"),
            direction: .providerToClient)

        XCTAssertEqual(
            observer.consume(resolved("t-2"), direction: .providerToClient)
                .map(\.hookEventName),
            ["InputResult"])
        XCTAssertEqual(
            observer.consume(resolved("t-1"), direction: .providerToClient)
                .map(\.hookEventName),
            ["PermissionResult"])
    }

    func testCodexQuestionAndElicitationUseContentFreeKinds() {
        let observer = RuntimeProtocolObserver(provider: "codex")
        let question = """
            {"jsonrpc":"2.0","id":"q-1","method":"item/tool/requestUserInput","params":{"threadId":"t-1","questions":[{"text":"SECRET-QUESTION"}]}}

            """
        let questionResolved = """
            {"jsonrpc":"2.0","method":"serverRequest/resolved","params":{"threadId":"t-1","requestId":"q-1"}}

            """
        let elicitation = """
            {"jsonrpc":"2.0","id":"e-1","method":"mcpServer/elicitation/request","params":{"threadId":"t-1","message":"SECRET-MESSAGE","url":"https://secret.invalid"}}

            """

        let questionSignals = observer.consume(
            Data(question.utf8), direction: .providerToClient)
        XCTAssertEqual(
            questionSignals.first?.notificationType,
            NotificationKind.agentNeedsInput.rawValue)
        XCTAssertFalse(String(describing: questionSignals).contains("SECRET-QUESTION"))
        XCTAssertEqual(
            observer.consume(Data(questionResolved.utf8), direction: .providerToClient)
                .map(\.hookEventName),
            ["InputResult"])

        let elicitationSignals = observer.consume(
            Data(elicitation.utf8), direction: .providerToClient)
        XCTAssertEqual(
            elicitationSignals.first?.notificationType,
            NotificationKind.elicitationDialog.rawValue)
        XCTAssertFalse(String(describing: elicitationSignals).contains("SECRET-MESSAGE"))
        XCTAssertFalse(String(describing: elicitationSignals).contains("secret.invalid"))
    }

    func testCodexSystemErrorAndUnknownStatus() {
        let observer = RuntimeProtocolObserver(provider: "codex")
        let error = """
            {"jsonrpc":"2.0","method":"thread/status/changed","params":{"threadId":"t-1","status":{"type":"systemError","activeFlags":[]}}}

            """
        let unknown = """
            {"jsonrpc":"2.0","method":"thread/status/changed","params":{"threadId":"t-1","status":{"type":"notLoaded","activeFlags":[]}}}

            """

        XCTAssertEqual(
            observer.consume(Data(error.utf8), direction: .providerToClient)
                .map(\.hookEventName),
            ["StopFailure"])
        XCTAssertTrue(
            observer.consume(Data(unknown.utf8), direction: .providerToClient).isEmpty)
    }

    func testKimiPromptRequestAndResponseBecomeStartAndStop() {
        let observer = RuntimeProtocolObserver(provider: "kimi-code")
        let request = """
            {"jsonrpc":"2.0","id":7,"method":"session/prompt","params":{"sessionId":"k-1","prompt":[{"text":"SECRET"}]}}

            """
        let response = """
            {"jsonrpc":"2.0","id":7,"result":{"stopReason":"end_turn","message":"SECRET"}}

            """

        XCTAssertEqual(
            observer.consume(Data(request.utf8), direction: .clientToProvider)
                .map(\.hookEventName),
            ["UserPromptSubmit"])
        XCTAssertEqual(
            observer.consume(Data(response.utf8), direction: .providerToClient)
                .map(\.hookEventName),
            ["Stop"])
    }

    func testPartialLinesAreBufferedAndUnknownMethodsAreIgnored() {
        let observer = RuntimeProtocolObserver(provider: "codex")
        let first = Data(#"{"method":"turn/started","params":{"threadId":"t-1""#.utf8)
        let second = Data(
            "}}\n{\"method\":\"account/updated\",\"params\":{\"threadId\":\"t-1\"}}\n".utf8)

        XCTAssertTrue(
            observer.consume(first, direction: .providerToClient).isEmpty)
        XCTAssertEqual(
            observer.consume(second, direction: .providerToClient)
                .map(\.hookEventName),
            ["UserPromptSubmit"])
    }

    func testRuntimeWireMapsToRuntimeSensorNotHookSensor() throws {
        let now = Date(timeIntervalSince1970: 100)
        let wire = WireEvent(
            schemaVersion: 2,
            eventID: "runtime-1",
            provider: "codex",
            providerSessionID: "t-1",
            hookEventName: "Stop",
            notificationType: nil,
            cwd: nil,
            tty: nil,
            parentPID: nil,
            processTree: [],
            observedAtMicros: 100_000_000,
            eventSource: .runtimeAPI)

        let event = try HookEventMapper.sessionEvent(
            from: wire, receivedAt: now)

        XCTAssertEqual(event.source, .runtimeAPI)
        XCTAssertEqual(event.sensorID.kind, .runtimeAPI)
        XCTAssertEqual(event.sensorID.instance, "controlled-runtime")
    }

    func testTypedRPCIDsDistinguishStringAndIntegerAndRejectBooleans() {
        let observer = RuntimeProtocolObserver(provider: "kimi-code")
        let stringPrompt = """
            {"jsonrpc":"2.0","id":"1","method":"session/prompt","params":{"sessionId":"k-str"}}

            """
        let intPrompt = """
            {"jsonrpc":"2.0","id":1,"method":"session/prompt","params":{"sessionId":"k-int"}}

            """
        let boolPrompt = """
            {"jsonrpc":"2.0","id":true,"method":"session/prompt","params":{"sessionId":"k-bool"}}

            """
        let boolResponse = """
            {"jsonrpc":"2.0","id":true,"result":{}}

            """
        let intResponse = """
            {"jsonrpc":"2.0","id":1,"result":{"stopReason":"end_turn"}}

            """
        let stringResponse = """
            {"jsonrpc":"2.0","id":"1","error":{"code":-32000}}

            """

        XCTAssertEqual(
            observer.consume(Data(stringPrompt.utf8), direction: .clientToProvider),
            [RuntimeLifecycleSignal(provider: "kimi-code", sessionID: "k-str", hookEventName: "UserPromptSubmit")])
        XCTAssertEqual(
            observer.consume(Data(intPrompt.utf8), direction: .clientToProvider),
            [RuntimeLifecycleSignal(provider: "kimi-code", sessionID: "k-int", hookEventName: "UserPromptSubmit")])
        XCTAssertEqual(
            observer.consume(Data(boolPrompt.utf8), direction: .clientToProvider),
            [RuntimeLifecycleSignal(provider: "kimi-code", sessionID: "k-bool", hookEventName: "UserPromptSubmit")])
        XCTAssertTrue(
            observer.consume(Data(boolResponse.utf8), direction: .providerToClient).isEmpty,
            "boolean id true must not collide with integer 1 or string '1'")
        XCTAssertEqual(
            observer.consume(Data(intResponse.utf8), direction: .providerToClient),
            [RuntimeLifecycleSignal(provider: "kimi-code", sessionID: "k-int", hookEventName: "Stop")])
        XCTAssertEqual(
            observer.consume(Data(stringResponse.utf8), direction: .providerToClient),
            [RuntimeLifecycleSignal(provider: "kimi-code", sessionID: "k-str", hookEventName: "StopFailure")])
    }

    func testKimiResponsesResolveOnlyMatchingDirectionWhenIDOneCollides() {
        let observer = RuntimeProtocolObserver(provider: "kimi-code")
        let newSession = """
            {"jsonrpc":"2.0","id":2,"method":"session/new","params":{}}

            """
        let fakeClientNewResponse = """
            {"jsonrpc":"2.0","id":2,"result":{"sessionId":"k-forged"}}

            """
        let realProviderNewResponse = """
            {"jsonrpc":"2.0","id":2,"result":{"sessionId":"k-1"}}

            """
        let promptRequest = """
            {"jsonrpc":"2.0","id":1,"method":"session/prompt","params":{"sessionId":"k-1"}}

            """
        let permissionRequest = """
            {"jsonrpc":"2.0","id":1,"method":"session/request_permission","params":{"sessionId":"k-1"}}

            """
        let clientPermissionResponse = """
            {"jsonrpc":"2.0","id":1,"result":{"outcome":"approved"}}

            """
        let providerPromptResponse = """
            {"jsonrpc":"2.0","id":1,"result":{"stopReason":"end_turn"}}

            """

        XCTAssertTrue(observer.consume(Data(newSession.utf8), direction: .clientToProvider).isEmpty)
        XCTAssertTrue(
            observer.consume(Data(fakeClientNewResponse.utf8), direction: .clientToProvider).isEmpty,
            "clientToProvider response must never resolve pendingSessionCreation")
        XCTAssertEqual(
            observer.consume(Data(realProviderNewResponse.utf8), direction: .providerToClient),
            [RuntimeLifecycleSignal(provider: "kimi-code", sessionID: "k-1", hookEventName: "SessionStart")])

        XCTAssertEqual(
            observer.consume(Data(promptRequest.utf8), direction: .clientToProvider)
                .map(\.hookEventName),
            ["UserPromptSubmit"])
        XCTAssertEqual(
            observer.consume(Data(permissionRequest.utf8), direction: .providerToClient)
                .map(\.hookEventName),
            ["PermissionRequest"])
        XCTAssertEqual(
            observer.consume(Data(clientPermissionResponse.utf8), direction: .clientToProvider)
                .map(\.hookEventName),
            ["PermissionResult"],
            "client response id=1 must resolve pendingPermission, not pendingPrompt")
        XCTAssertEqual(
            observer.consume(Data(providerPromptResponse.utf8), direction: .providerToClient)
                .map(\.hookEventName),
            ["Stop"],
            "provider response id=1 must still resolve pendingPrompt")
    }
}
