import Foundation

/// App preferences in one property-list file, outside CFPreferences.
///
/// Exists for isolated runs (`--preferences-file`): cfprefsd ignores `HOME`
/// and `CFFIXED_USER_HOME`, so every named suite became a real file in
/// `~/Library/Preferences`, and `removePersistentDomain` empties such a file
/// but leaves it behind. By 2026-10-10 test runs had left about 9,600 of them.
/// This store writes only the file it names.
///
/// Every read loads the file and every write is load, modify, atomic replace,
/// so a test process and the CLI it launches see each other's writes without
/// a cache. Writes hold an exclusive `flock` on the containing directory for
/// the whole load, modify, replace, so two processes (an unbundled app and the
/// CLI sharing one preferences file) cannot drop each other's change. The
/// directory, not a sidecar file, carries the lock, so nothing is left next to
/// the preferences file. A write waits while the other process holds the lock
/// (each holder keeps it for one load, modify, replace only); a write that
/// cannot open the directory or whose `flock` call fails is dropped.
///
/// A file that exists but is not a property-list dictionary is
/// fail-closed: every flag reads `.unreadable` and writes are dropped, so
/// `SettingsStore` reports the write as rejected instead of overwriting bytes
/// it could not read. A missing file is an empty store.
public final class PlistFileKeyValueStore: KeyValueStore {
    public let url: URL
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
    }

    private enum Snapshot {
        case values([String: Any])
        case unreadable
    }

    private func load() -> Snapshot {
        guard let data = try? Data(contentsOf: url) else {
            return FileManager.default.fileExists(atPath: url.path)
                ? .unreadable : .values([:])
        }
        guard
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil),
            let values = plist as? [String: Any]
        else { return .unreadable }
        return .values(values)
    }

    private func value(forKey key: String) -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return load()
    }

    public func string(forKey key: String) -> String? {
        guard case .values(let values) = value(forKey: key) else { return nil }
        return values[key] as? String
    }

    public func setString(_ value: String?, forKey key: String) {
        mutate { values in
            if let value { values[key] = value } else { values.removeValue(forKey: key) }
        }
    }

    public func bool(forKey key: String) -> Bool {
        if case .recorded(let flag) = storedFlag(forKey: key) { return flag }
        return false
    }

    public func setBool(_ value: Bool, forKey key: String) {
        mutate { $0[key] = value }
    }

    public func storedFlag(forKey key: String) -> StoredFlag {
        guard case .values(let values) = value(forKey: key) else { return .unreadable }
        return StoredFlag.parse(values[key])
    }

    private func mutate(_ change: (inout [String: Any]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        let descriptor = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { return }
        defer { flock(descriptor, LOCK_UN) }
        guard case .values(var values) = load() else { return }
        change(&values)
        guard
            let data = try? PropertyListSerialization.data(
                fromPropertyList: values, format: .binary, options: 0)
        else { return }
        write(data, in: directory)
    }

    /// Owner-only from the first byte: the temporary file is created 0600 and
    /// renamed over the target, so no reader ever sees a partial or wider file.
    /// The caller holds the directory lock and has created the directory.
    private func write(_ data: Data, in directory: URL) {
        let manager = FileManager.default
        let temporary = directory.appendingPathComponent(
            ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard
            manager.createFile(
                atPath: temporary.path, contents: data,
                attributes: [.posixPermissions: 0o600])
        else { return }
        if rename(temporary.path, url.path) != 0 {
            try? manager.removeItem(at: temporary)
        }
    }
}
