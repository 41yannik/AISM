import Darwin
import Foundation

/// Caches successful versions for the fixed provider command catalog.
public struct ProviderVersionCache: Sendable {
    private struct ExecutableIdentity: Equatable, Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            self.path = path
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Entry: Sendable {
        let identity: ExecutableIdentity
        let version: String
        let probedAt: ContinuousClock.Instant
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public mutating func refresh(force: Bool = false) -> [String: String] {
        refresh(
            force: force, now: ContinuousClock.now,
            resolve: ProviderVersionDetector.executablePath(named:),
            probe: { ProviderVersionDetector.version(executablePath: $0, command: $1) })
    }

    mutating func refresh(
        force: Bool = false,
        now: ContinuousClock.Instant,
        resolve: (String) -> String?,
        probe: (String, String) -> String?
    ) -> [String: String] {
        var versions: [String: String] = [:]
        for provider in ProviderVersionDetector.cliCommands.keys.sorted() {
            if Task.isCancelled { break }

            guard let command = ProviderVersionDetector.cliCommands[provider],
                let path = resolve(command)
            else {
                entries.removeValue(forKey: provider)
                continue
            }
            let identity = ExecutableIdentity(path: path)
            // A wrapper can load updated code while its own file stays identical.
            if !force, let cached = entries[provider], cached.identity == identity,
                cached.probedAt.duration(to: now) < .seconds(600)
            {
                versions[provider] = cached.version
                continue
            }
            entries.removeValue(forKey: provider)
            guard let version = probe(path, command) else { continue }
            versions[provider] = version
            if let identity {
                entries[provider] = Entry(identity: identity, version: version, probedAt: now)
            }
        }
        return versions
    }
}
