import Foundation
import DomainCore
import Persistence

/// Serializes state writes OFF the mutation path.
///
/// Coalescing already took the encode off the per-event path, but the flush
/// itself still ran on the store's actor, so one event in every window paid
/// the whole encode: 28 ms at 500 sessions, during which no other event could
/// be applied and no snapshot could be read. Here the encode happens on its
/// own actor while the store stays free.
///
/// Ordering is explicit rather than inherited. Swift actors do not promise
/// FIFO for suspended callers, so a slow write could otherwise land after a
/// newer one and put an older state on disk. Every write carries a ticket and
/// anything older than what has already been written is dropped.
actor StateWriter {
    private let persistence: any StatePersisting
    private var lastWrittenTicket: UInt64 = 0
    private var lastWrittenState: MonitorState?

    init(persistence: any StatePersisting) {
        self.persistence = persistence
    }

    enum Outcome: Equatable {
        /// Written; carries the ticket so the caller can confirm it was theirs.
        case written(ticket: UInt64)
        /// A newer state was already on disk. Not an error: the newer write
        /// contains everything this one did.
        case superseded
        case failed(PersistenceIssue)
    }

    func write(_ state: MonitorState, ticket: UInt64) -> Outcome {
        guard ticket > lastWrittenTicket else { return .superseded }
        if let lastWrittenState, lastWrittenState == state {
            lastWrittenTicket = ticket
            return .written(ticket: ticket)
        }
        do {
            try persistence.save(state)
            lastWrittenTicket = ticket
            lastWrittenState = state
            return .written(ticket: ticket)
        } catch PersistenceError.issue(let issue) {
            return .failed(issue)
        } catch {
            return .failed(.unknown)
        }
    }

    /// Returns once any write that had already started has finished.
    ///
    /// `write` contains no suspension point, so the actor runs one to
    /// completion before it takes the next message: a call that arrives while
    /// a write is running necessarily runs after it. That is what makes this a
    /// barrier, and it is what lets `flush()` promise "on disk" even when the
    /// work was already in flight and the store no longer saw itself as dirty.
    func barrier() {}

    /// Deletion goes through the same queue so a write that was already in
    /// flight can never restore what the user just removed.
    func clearRetainedSessionData(ticket: UInt64) throws {
        // Monotone, like every other move of this value. Lowering it would let
        // an older write become acceptable again.
        lastWrittenTicket = max(lastWrittenTicket, ticket)
        do {
            try persistence.clearRetainedSessionData()
            lastWrittenState = .empty
        } catch {
            lastWrittenState = nil
            throw error
        }
    }
}
