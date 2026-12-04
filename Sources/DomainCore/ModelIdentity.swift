import Foundation

/// Structured, content-free identity of the MODEL a session talks to.
///
/// Deliberately separate from the host client (`SessionKey.provider`): the
/// client is what runs on this Mac and owns the lifecycle, the model is what
/// the client reported it was calling. DeepSeek and GLM exist here as model
/// identities inside a host client — they are never invented as standalone
/// local clients by new integrations.
///
/// That rule is enforced where clients are actually discovered and configured,
/// not by a second alias table beside `AIProviderCatalog`:
/// `LocalSourceRegistry.readingProviderIDs` names every client with a real
/// local layout, `ProviderIntegrationManager` names every client AISM
/// configures, and the legacy `deepseek`/`glm` descriptors are inert in both.
/// A future integration that wants either of them as a running client has to
/// add it to one of those production tables, which is exactly the change that
/// must not happen by accident.
///
/// Both fields come from bounded structured fields. The production adapters
/// accept the structured model field from Qwen Code and the OpenCode family on
/// `SessionStart`, and the top-level `model` of the newest assistant record in
/// Qwen Code's local transcript; every provider on that list carries its own
/// verified producer contract. Nothing here is ever derived from prompt, answer,
/// tool-argument or notification text.
public struct ModelIdentity: Codable, Equatable, Sendable {
    /// Canonical model vendor id (`"deepseek"`, `"zhipu"`, `"openai"`, …).
    /// Nil is impossible by construction of the normalizer: an identity that
    /// cannot be attributed to a known vendor is rejected instead of guessed.
    public let vendorID: String
    /// Normalized model id exactly as the structured field reported it,
    /// lowercased and bounds-checked. Never free text.
    public let modelID: String

    public init(vendorID: String, modelID: String) {
        self.vendorID = vendorID
        self.modelID = modelID
    }
}

/// Why a candidate model identity was refused. Fail-closed reasons only; the
/// caller never gets a "best effort" identity.
public enum ModelIdentityRejection: String, Equatable, Sendable {
    case oversized
    case controlCharacters
    case unsupportedCharacters
    case unknownVendor
    case unknownModelShape
    case vendorConflict
}

public enum ModelIdentityDecision: Equatable, Sendable {
    /// The structured field carried nothing at all. Not an error: absence is
    /// absence, and it must stay `nil`/unknown downstream.
    case absent
    case identity(ModelIdentity)
    case rejected(ModelIdentityRejection)

    public var identity: ModelIdentity? {
        if case .identity(let value) = self { return value }
        return nil
    }
}

/// Table-driven normalization of the two structured model fields.
public enum ModelIdentityNormalizer {
    /// Bounded by contract: anything longer is a payload, not an identifier.
    public static let maxFieldLength = 64
    /// The only characters a model or vendor identifier may consist of.
    private static let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-_:/+")

    /// Vendor aliases, conservative on purpose: an alias is only listed when
    /// it identifies exactly one vendor.
    private static let vendorAliases: [String: String] = [
        "openai": "openai", "chatgpt": "openai", "codex": "openai",
        "anthropic": "anthropic", "claude": "anthropic",
        "google": "google", "gemini": "google",
        "xai": "xai", "grok": "xai",
        "moonshot": "moonshot", "moonshotai": "moonshot", "kimi": "moonshot",
        "alibaba": "alibaba", "qwen": "alibaba", "gwen": "alibaba",
        "deepseek": "deepseek",
        "zhipu": "zhipu", "zhipuai": "zhipu", "z.ai": "zhipu", "chatglm": "zhipu",
        "glm": "zhipu",
        "meta": "meta", "llama": "meta",
        "mistral": "mistral",
        "xiaomi": "xiaomi", "mimo": "xiaomi",
    ]

    /// Model-id prefixes that identify a vendor without any guessing. Longest
    /// match wins, so `glm-4.6` and `gemini-3` cannot collide.
    private static let modelPrefixes: [(prefix: String, vendorID: String)] = [
        ("gpt-", "openai"), ("o1-", "openai"), ("o3-", "openai"), ("o4-", "openai"),
        ("codex-", "openai"),
        ("claude-", "anthropic"),
        ("gemini-", "google"),
        ("grok-", "xai"),
        ("kimi-", "moonshot"), ("moonshot-", "moonshot"),
        ("qwen", "alibaba"),
        ("deepseek-", "deepseek"),
        ("glm-", "zhipu"),
        ("llama-", "meta"),
        ("muse-", "meta"),
        ("mistral-", "mistral"), ("codestral-", "mistral"), ("devstral-", "mistral"),
        ("mimo-", "xiaomi"),
    ]

    /// Normalizes a structured vendor/model pair.
    ///
    /// - Parameters:
    ///   - vendor: An optional structured vendor token from a verified adapter.
    ///   - model: A structured model token, currently Qwen `SessionStart.model`.
    public static func normalize(vendor: String?, model: String?) -> ModelIdentityDecision {
        let rawVendor = trimmed(vendor)
        let rawModel = trimmed(model)
        if rawVendor == nil, rawModel == nil { return .absent }

        var declaredVendor: String?
        if let rawVendor {
            switch sanitize(rawVendor) {
            case .failure(let reason): return .rejected(reason)
            case .success(let value):
                guard let canonical = vendorAliases[value] else {
                    return .rejected(.unknownVendor)
                }
                declaredVendor = canonical
            }
        }

        guard let rawModel else {
            // A vendor alone is not a model identity. It is kept only when it
            // came with a model, because "DeepSeek, model unknown" would be a
            // label nobody can verify against the session.
            return .rejected(.unknownModelShape)
        }
        let modelID: String
        switch sanitize(rawModel) {
        case .failure(let reason): return .rejected(reason)
        case .success(let value): modelID = value
        }

        let derivedVendor =
            modelPrefixes
            .filter { modelID.hasPrefix($0.prefix) }
            .max { $0.prefix.count < $1.prefix.count }?
            .vendorID

        switch (declaredVendor, derivedVendor) {
        case (let declared?, let derived?):
            guard declared == derived else { return .rejected(.vendorConflict) }
            return .identity(ModelIdentity(vendorID: declared, modelID: modelID))
        case (let declared?, nil):
            return .identity(ModelIdentity(vendorID: declared, modelID: modelID))
        case (nil, let derived?):
            return .identity(ModelIdentity(vendorID: derived, modelID: modelID))
        case (nil, nil):
            return .rejected(.unknownModelShape)
        }
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private enum Sanitized {
        case success(String)
        case failure(ModelIdentityRejection)
    }

    private static func sanitize(_ value: String) -> Sanitized {
        guard value.count <= maxFieldLength else { return .failure(.oversized) }
        if value.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        }) {
            return .failure(.controlCharacters)
        }
        let lowered = value.lowercased()
        guard lowered.allSatisfy({ allowed.contains($0) }) else {
            return .failure(.unsupportedCharacters)
        }
        return .success(lowered)
    }
}

/// How a candidate identity may change what a record already knows.
public enum ModelIdentityUpdate: Equatable, Sendable {
    /// Nothing changes (no candidate, older/weaker candidate, or sticky conflict).
    case keep
    case adopt(ModelIdentityEvidence)
    /// Two fresh exact sources disagreed. The record must fall back to "no
    /// identity" and retain both claims: a guessed winner is worse than an
    /// honest gap.
    case conflict(ModelIdentityConflictEvidence)
}

public enum ModelIdentityLedger {
    public static func reconcile(
        current: ModelIdentityEvidence?,
        conflict: ModelIdentityConflictEvidence?,
        candidate: ModelIdentityEvidence?
    ) -> ModelIdentityUpdate {
        guard let candidate else { return .keep }
        guard conflict == nil else { return .keep }
        guard let current else { return .adopt(candidate) }

        // A candidate must be at least as strong and no older before it may
        // affect the stored fact. This is deliberately a partial order: a
        // newer weaker observation and an older stronger observation are both
        // ineligible, so neither can erase a better coordinate on one axis.
        guard candidate.confidence >= current.confidence,
            candidate.observedAt >= current.observedAt
        else { return .keep }

        if candidate.identity == current.identity {
            return precedes(candidate, current) ? .adopt(candidate) : .keep
        }

        if candidate.confidence > current.confidence {
            return .adopt(candidate)
        }

        // A model switch (`/model` in Qwen Code) is reported by the sensor
        // that already owns the fact. The same sensor saying something
        // strictly newer changes the fact; it does not contradict it.
        // Disagreement between different sensors, or within one sensor at
        // the same instant, still becomes the sticky conflict below.
        if candidate.sensor == current.sensor,
            candidate.confidence == .exact,
            current.confidence == .exact,
            candidate.observedAt > current.observedAt
        {
            return .adopt(candidate)
        }

        // Heuristic disagreement never selects a winner and never creates a
        // sticky conflict. Production reconciliation stores only fresh exact
        // candidates; keeping this guard here also makes persisted defensive
        // calls safe.
        guard candidate.confidence == .exact,
            current.confidence == .exact,
            precedes(candidate, current)
        else { return .keep }
        return .conflict(ModelIdentityConflictEvidence(first: current, second: candidate))
    }

    private static func precedes(
        _ lhs: ModelIdentityEvidence,
        _ rhs: ModelIdentityEvidence
    ) -> Bool {
        if lhs.observedAt != rhs.observedAt { return lhs.observedAt > rhs.observedAt }
        if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
        if lhs.ingestSequence != rhs.ingestSequence {
            return lhs.ingestSequence > rhs.ingestSequence
        }
        if lhs.sensor.kind.authority != rhs.sensor.kind.authority {
            return lhs.sensor.kind.authority > rhs.sensor.kind.authority
        }
        return lhs.sensor < rhs.sensor
    }
}
