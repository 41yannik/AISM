import Darwin
import Dispatch
import Foundation

/// Watches directories for changes without polling them.
///
/// An armed vnode source costs zero CPU while nothing happens, which is what
/// lets the local-source pump stop its timer entirely when the machine is
/// idle. This is the first use of vnode sources in this codebase, so it is
/// deliberately isolated in one small type with an explicit `stop()` and a
/// deinit that closes every descriptor.
public final class DirectoryWatcher: @unchecked Sendable {

    private let lock = NSLock()
    private var sources: [DispatchSourceFileSystemObject] = []
    private var descriptors: [Int32] = []
    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void

    public init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.onChange = onChange
    }

    deinit { stop() }

    /// Arms a watcher per readable path. Unreadable or missing paths are
    /// skipped silently: the periodic safety tick still covers them, so a
    /// missing watcher delays detection but never loses it.
    public func watch(_ urls: [URL]) {
        for url in urls {
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .extend, .delete, .rename],
                queue: queue)
            let handler = onChange
            source.setEventHandler { handler() }
            source.setCancelHandler { close(descriptor) }
            lock.lock()
            sources.append(source)
            descriptors.append(descriptor)
            lock.unlock()
            source.resume()
        }
    }

    public func stop() {
        lock.lock()
        let cancelled = sources
        sources = []
        descriptors = []
        lock.unlock()
        for source in cancelled { source.cancel() }
    }

    public var watchedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sources.count
    }
}
