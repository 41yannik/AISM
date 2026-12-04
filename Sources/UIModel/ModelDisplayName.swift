import DomainCore

/// Readable name for a proven model identity, shown beside the client
/// ("Qwen Code · DeepSeek V4 Pro"). Deterministic and conservative: when a
/// token cannot be prettified without guessing (a bare number such as the
/// `4-5` in `claude-opus-4-5`, or a character outside letters, digits and
/// dots), the exact normalized model id is shown instead.
public enum ModelDisplayName {

    /// Brand spellings for model-family tokens. A token that starts with one
    /// of these followed by a digit (`qwen3.8`) keeps its version verbatim.
    private static let brands: [String: String] = [
        "deepseek": "DeepSeek", "qwen": "Qwen", "glm": "GLM", "gpt": "GPT",
        "kimi": "Kimi", "moonshot": "Moonshot", "claude": "Claude",
        "gemini": "Gemini", "grok": "Grok", "llama": "Llama", "mistral": "Mistral",
        "codestral": "Codestral", "devstral": "Devstral", "mimo": "MiMo",
        "muse": "Muse", "codex": "Codex",
    ]

    public static func text(for identity: ModelIdentity) -> String {
        let id = identity.modelID
        let tokens = id.split(separator: "-", omittingEmptySubsequences: false)
        var words: [String] = []
        for token in tokens.map(String.init) {
            guard let word = word(for: token) ?? museVersion(token, modelID: id) else { return id }
            words.append(word)
        }
        return words.joined(separator: " ")
    }

    /// Muse ids put the version in its own segment (`muse-spark-1.3`). That
    /// dotted token is shown as written. Other clients keep the exact id when
    /// a token starts with a digit.
    private static func museVersion(_ token: String, modelID: String) -> String? {
        guard modelID.hasPrefix("muse-"),
            token.contains("."),
            !token.contains(".."),
            token.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }),
            token.first?.isNumber == true,
            token.last?.isNumber == true
        else { return nil }
        return token
    }

    private static func word(for token: String) -> String? {
        guard !token.isEmpty,
            token.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "." }),
            token.first?.isLetter == true
        else { return nil }
        if let brand = brands[token] { return brand }
        // Longest brand first, so the result never depends on table order.
        if let match =
            brands
            .filter({ token.hasPrefix($0.key) })
            .max(by: { $0.key.count < $1.key.count }),
            token.dropFirst(match.key.count).first?.isNumber == true
        {
            return match.value + token.dropFirst(match.key.count)
        }
        return token.prefix(1).uppercased() + token.dropFirst()
    }
}
