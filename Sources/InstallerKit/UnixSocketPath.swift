import Foundation

/// Shared sun_path length guard for installer-side validation.
///
/// Uses exactly the same predicate as ServerKit/HealthProbe.swift:82,
/// ServerKit/EventSocketServer.swift:112, ServerHost/ServerHost.swift:154, and
/// RelayKit/SocketClient.swift:26 (`path.utf8.count < MemoryLayout.size(ofValue:
/// sockaddr_un().sun_path)`). A shared extraction into a common module is
/// blocked while Package.swift carries uncommitted owner changes; those four
/// existing copies must not be touched from this work.
public enum UnixSocketPath {
    public static func fits(_ path: String) -> Bool {
        path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    }
}
