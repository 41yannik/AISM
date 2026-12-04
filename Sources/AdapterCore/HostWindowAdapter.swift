import Foundation
import DomainCore

/// One host application's window surface. Implementations live in
/// AccessibilityKit; AppCore only ever sees this protocol, which keeps the
/// resolution service unit-testable with stubs.
public protocol HostWindowAdapter: Sendable {
    var descriptor: HostDescriptor { get }
    var capabilities: HostCapabilities { get }
    func enumerateWindows(budget: AXBudget) -> Result<[RawWindowFacts], AXFailure>
    func raise(windowToken: WindowToken, budget: AXBudget) -> Result<Void, AXFailure>
}
