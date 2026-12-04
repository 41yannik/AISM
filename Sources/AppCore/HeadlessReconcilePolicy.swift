/// When the headless `aism serve` may rewrite provider hook configuration.
///
/// `serve` is mostly a test and scripting tool. Run from a development build
/// against the default home, an unattended reconcile would repoint every
/// installed provider's hooks at that build's relay and throwaway socket.
/// It therefore writes only when the caller named the provider home or asked
/// for the reconcile explicitly; the opt-out still applies on top.
public enum HeadlessReconcilePolicy {
    public static let explicitFlag = "--reconcile-providers"

    public static func mayReconcile(providerHomeGiven: Bool, explicitlyRequested: Bool) -> Bool {
        providerHomeGiven || explicitlyRequested
    }
}
