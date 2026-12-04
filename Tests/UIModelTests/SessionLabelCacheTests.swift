import XCTest
import DomainCore
@testable import UIModel

final class SessionLabelCacheTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_000)

    private func session(
        id: String = "s1",
        provider: String = "claude-code",
        cwd: String = "/repo/AISM",
        lastObservedAt: Date? = nil
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: provider, providerSessionID: id),
            cwd: cwd, workspaceRoot: cwd, tty: nil, parentPID: nil, processTree: [],
            activity: .working, attention: .seen, confidence: .exact, lifecycle: .live,
            activityChangedAt: base,
            lastObservedAt: lastObservedAt ?? base,
            closedAt: nil, startedAt: base)
    }

    func testLabelsResolveOnMissAndHitOnSameFingerprint() {
        let cache = SessionLabelCache()
        var resolveCount = 0
        let s = session()
        let first = cache.labels(for: [s]) { _ in
            resolveCount += 1
            return "Hover title"
        }
        XCTAssertEqual(first[s.key.storageKey], "Hover title")
        XCTAssertEqual(resolveCount, 1)
        XCTAssertEqual(cache.misses, 1)
        XCTAssertEqual(cache.hits, 0)

        let second = cache.labels(for: [s]) { _ in
            resolveCount += 1
            return "Should not run"
        }
        XCTAssertEqual(second[s.key.storageKey], "Hover title")
        XCTAssertEqual(resolveCount, 1)
        XCTAssertEqual(cache.hits, 1)
    }

    func testEmptyResolveIsOmittedFromMapButCachedAsMissing() {
        let cache = SessionLabelCache()
        var resolveCount = 0
        let s = session()
        let first = cache.labels(for: [s]) { _ in
            resolveCount += 1
            return nil
        }
        XCTAssertNil(first[s.key.storageKey])
        _ = cache.labels(for: [s]) { _ in
            resolveCount += 1
            return "late"
        }
        XCTAssertEqual(resolveCount, 1, "nil miss is memoised until fingerprint changes")
    }

    func testFingerprintChangeReResolves() {
        let cache = SessionLabelCache()
        var resolveCount = 0
        let firstSession = session(lastObservedAt: base)
        _ = cache.labels(for: [firstSession]) { _ in
            resolveCount += 1
            return "v1"
        }
        let updated = session(lastObservedAt: base.addingTimeInterval(60))
        let second = cache.labels(for: [updated]) { _ in
            resolveCount += 1
            return "v2"
        }
        XCTAssertEqual(second[updated.key.storageKey], "v2")
        XCTAssertEqual(resolveCount, 2)
    }

    func testAbsentSessionsAreForgotten() {
        let cache = SessionLabelCache()
        let a = session(id: "a")
        let b = session(id: "b")
        _ = cache.labels(for: [a, b]) { s in s.key.providerSessionID }
        _ = cache.labels(for: [a]) { s in s.key.providerSessionID }
        // Only `a` retained; next call with `b` is a miss again.
        var resolveCount = 0
        _ = cache.labels(for: [b]) { _ in
            resolveCount += 1
            return "b-again"
        }
        XCTAssertEqual(resolveCount, 1)
    }
}
