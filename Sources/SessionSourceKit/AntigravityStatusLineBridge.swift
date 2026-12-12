import DomainCore
import Foundation

/// Antigravity CLI status-line bridge invoked via
/// `aism-relay statusline --provider antigravity`.
///
/// Extracts only numbers-only quota windows, allowlisted plan tier, and
/// structural session token totals, then delegates `--wrap` execution or
/// minimal status output to `ClaudeStatusLineBridge.finishStatusLine`.
public enum AntigravityStatusLineBridge {
    public static let stackWithDefaultFlag = "--stack-with-default"

    public static func handlesProvider(_ rawProvider: String?) -> Bool {
        guard let rawProvider else { return false }
        return AIProviderCatalog.canonicalID(rawProvider) == "antigravity"
    }

    public static func run(arguments: [String], home: URL, shouldCapture: () -> Bool) -> Int32 {
        guard shouldCapture() else { return ClaudeStatusLineBridge.passThroughStatusLine(arguments: arguments) }
        let input = FileHandle.standardInput.readDataToEndOfFile().prefix(1_048_576)
        let data = Data(input)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let now = Date()
        if let object, shouldCapture() {
            if let snapshot = AntigravityQuotaFile.snapshot(fromStatusLineJSON: object, now: now) {
                let quotaURL =
                    value(of: "--quota-file", in: arguments)
                    .map(URL.init(fileURLWithPath:))
                    ?? AntigravityQuotaFile.url(home: home)
                try? AntigravityQuotaFile.write(snapshot, to: quotaURL)
            }
            let sessionUsageURL =
                value(of: "--session-usage-file", in: arguments)
                .map(URL.init(fileURLWithPath:))
                ?? AntigravityQuotaFile.sessionUsageURL(home: home)
            try? AntigravityQuotaFile.recordSessionTokens(
                fromStatusLineJSON: object, to: sessionUsageURL, now: now)
        }
        let stackWithDefault =
            arguments.contains(stackWithDefaultFlag)
            || isJSONTrue(object?["stack_with_default"])
        return ClaudeStatusLineBridge.finishStatusLine(
            input: data,
            object: object,
            arguments: arguments,
            suppressMinimalLine: stackWithDefault)
    }

    private static func isJSONTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return false }
        return number.boolValue
    }

    private static func value(of flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }
}
