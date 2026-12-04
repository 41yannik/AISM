import Foundation

/// One structural policy for JSON hook documents shared by every reader and
/// writer in InstallerKit. Unknown keys are preserved, but unknown shapes are
/// never re-serialized by AISM.
enum HookSchemaValidator {
    enum Failure: Error, Equatable {
        case hooksNotObject
        case eventNotArray
        case entryNotObject
        case missingNestedHooks
        case nestedHooksNotArray
        case hookNotObject
        case missingType
        case unsupportedType
        case missingCommand
        case invalidArguments
    }

    struct Document {
        let events: [String: [[String: Any]]]

        func entries(for event: String) -> [[String: Any]] {
            events[event] ?? []
        }
    }

    static func validate(root: [String: Any]) throws -> Document {
        guard let rawHooks = root["hooks"] else {
            return Document(events: [:])
        }
        guard let hooks = rawHooks as? [String: Any] else {
            throw Failure.hooksNotObject
        }
        return try validate(hooks: hooks)
    }

    static func validate(hooks: [String: Any]) throws -> Document {
        var events: [String: [[String: Any]]] = [:]
        for (event, rawEntries) in hooks {
            guard let values = rawEntries as? [Any] else {
                throw Failure.eventNotArray
            }
            events[event] = try values.map { rawEntry in
                guard let entry = rawEntry as? [String: Any] else {
                    throw Failure.entryNotObject
                }
                try validate(entry: entry)
                return entry
            }
        }
        return Document(events: events)
    }

    private static func validate(entry: [String: Any]) throws {
        guard let rawHooks = entry["hooks"] else {
            throw Failure.missingNestedHooks
        }
        guard let hooks = rawHooks as? [Any] else {
            throw Failure.nestedHooksNotArray
        }
        for rawHook in hooks {
            guard let hook = rawHook as? [String: Any] else {
                throw Failure.hookNotObject
            }
            try validate(hook: hook)
        }
    }

    private static func validate(hook: [String: Any]) throws {
        guard let type = hook["type"] as? String, !type.isEmpty else {
            throw Failure.missingType
        }
        guard type == "command" else {
            throw Failure.unsupportedType
        }
        guard let command = hook["command"] as? String, !command.isEmpty else {
            throw Failure.missingCommand
        }
        if let rawArguments = hook["args"] {
            guard let arguments = rawArguments as? [Any],
                arguments.allSatisfy({ $0 is String })
            else {
                throw Failure.invalidArguments
            }
        }
    }
}
