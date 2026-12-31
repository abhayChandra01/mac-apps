import Foundation
import CoreServices

/// Tells a pane when its folder changes on disk.
final class Watcher {
    private var stream: FSEventStreamRef?
    private let path: String
    private let changed: () -> Void

    init(_ path: String, _ changed: @escaping () -> Void) {
        self.path = Paths.real(path)
        self.changed = changed
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue()
            let list = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            for i in 0..<count {
                var p = String(cString: list[i])
                if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
                // Only this folder matters. Activity deeper down is ignored.
                if p == me.path || flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { me.changed(); return }
            }
        }
        stream = FSEventStreamCreate(nil, callback, &ctx, [self.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer))
        if let s = stream {
            FSEventStreamSetDispatchQueue(s, .main)
            FSEventStreamStart(s)
        }
    }
    deinit { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) } }
}

@MainActor enum Memory {
    /// Hands freed memory back to macOS instead of keeping it for later.
    private static var pending = false
    /// Runs shortly after things settle, at most once a second.
    static func tidy() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pending = false; _ = malloc_zone_pressure_relief(nil, 0) }
    }
    static func release() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { _ = malloc_zone_pressure_relief(nil, 0) } }
}

/// Folder sizes, measured in the background three at a time and remembered until the folder changes.
@MainActor final class Sizes {
    static let shared = Sizes()
    private(set) var known: [String: Int64] = [:]
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()
    private var pending: Set<String> = []

    func want(_ paths: [String], _ done: @escaping () -> Void) {
        for p in paths where known[p] == nil && !pending.contains(p) {
            pending.insert(p)
            let op = BlockOperation()
            op.addExecutionBlock { [weak self, weak op] in
                let r = Scan.measure(p, cancelled: { op?.isCancelled ?? true })
                let cancelled = op?.isCancelled ?? true
                DispatchQueue.main.async {
                    self?.pending.remove(p)
                    if cancelled { return }
                    self?.known[p] = r.bytes
                    done()
                }
            }
            queue.addOperation(op)
        }
    }
    func stop() { queue.cancelAllOperations() }
    func forget(under path: String) { known = known.filter { !Paths.isInside($0.key, path) && !Paths.isInside(path, $0.key) } }
}
