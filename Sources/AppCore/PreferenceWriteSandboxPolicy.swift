/// When a CLI command may write the app preferences.
///
/// Without `--preferences-file` or `--preferences-suite` the CLI addresses the real preference domain,
/// the one the running app reads. A caller that points any path at a sandbox
/// (`--socket`, `--state`, `--settings`, `--provider-home`) but forgets the
/// suite would otherwise record, for example, the provider-setup opt-out in
/// the real domain, and the real app would act on it. Such a call is refused;
/// the plain, unsandboxed call stays the user's own command and is allowed.
public enum PreferenceWriteSandboxPolicy {
    public static let sandboxFlags = ["--socket", "--state", "--settings", "--provider-home"]
    public static let suiteFlag = "--preferences-suite"
    public static let fileFlag = "--preferences-file"

    /// - Returns: nil when the write may proceed, otherwise a one-line reason.
    public static func refusal(command: String, arguments: [String]) -> String? {
        for flag in [fileFlag, suiteFlag] {
            if let index = arguments.firstIndex(of: flag), index + 1 < arguments.count {
                return nil
            }
        }
        let given = sandboxFlags.filter(arguments.contains)
        guard !given.isEmpty else { return nil }
        return "\(command) writes app preferences; \(given.joined(separator: ", ")) given "
            + "without \(fileFlag) or \(suiteFlag), refusing to write the real preference domain"
    }
}
