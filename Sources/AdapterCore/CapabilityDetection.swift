import Foundation

/// Pure (profile, version) -> capabilities table. An unknown version degrades
/// to the conservative set; it never removes the host.
///
/// That last sentence used to be false in practice: `WindowResolutionService`
/// skipped any adapter lacking `observeFocus`, which the conservative set does
/// not contain, so an untabled version silently produced zero candidates. The
/// service now requires only `enumerateWindows`, and missing focus observation
/// degrades verification instead of deleting the host.
public enum CapabilityDetection {

    /// What every host can do even when its exact version is unknown: list its
    /// windows. Exact activation remains unavailable until a supported
    /// profile/version is detected.
    public static let conservative: HostCapabilities = [.enumerateWindows]

    /// The minimum for a host to take part in correlation at all. Without a
    /// window list there is nothing to correlate against.
    public static let requiredForResolution: HostCapabilities = [.enumerateWindows]

    public static func capabilities(for descriptor: HostDescriptor) -> HostCapabilities {
        guard descriptor.profile.matches(bundleID: descriptor.bundleID),
            HostCatalog.profile(bundleID: descriptor.bundleID) != nil,
            descriptor.profile.hasSafeVersion(descriptor.detectedVersion)
        else {
            return conservative
        }
        return descriptor.family.defaultCapabilities
    }

    public static func isRealMatrixVerified(for descriptor: HostDescriptor) -> Bool {
        descriptor.profile.matches(bundleID: descriptor.bundleID)
            && HostCatalog.profile(bundleID: descriptor.bundleID) != nil
            && descriptor.profile.hasVerifiedVersion(descriptor.detectedVersion)
    }

    /// German feature names for the diagnostics view: everything in `.all`
    /// minus what this host actively supports.
    public static func degradedFeatures(for descriptor: HostDescriptor) -> [String] {
        let active = capabilities(for: descriptor)
        var missing: [String] = []
        if !active.contains(.enumerateWindows) { missing.append("Fensterliste") }
        if !active.contains(.distinguishTabs) { missing.append("Tab-Unterscheidung") }
        if !active.contains(.observeFocus) { missing.append("Fokus-Beobachtung") }
        if !active.contains(.raiseWindow) { missing.append("Direktes AX-Anheben") }
        if !active.contains(.readWorkspace), descriptor.family == .vsCodeFamily {
            missing.append("Workspace-Erkennung")
        }
        if !active.contains(.remoteControl), descriptor.family == .vsCodeFamily {
            missing.append("Editor-Fernsteuerung")
        }
        // Terminal never claims readWorkspace as a capability; its workspace
        // reading is best-effort title parsing, so it is not listed as degraded.
        return missing
    }
}
