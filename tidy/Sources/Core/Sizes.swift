import Foundation

/// Folder sizes, measured in the background three at a time and remembered until the folder is refreshed.
/// Each pane says which folders it wants. A folder nobody wants any more stops being measured.
@MainActor final class Sizes {
    static let shared = Sizes()
    private(set) var known: [String: Int64] = [:]
    private struct Wish { weak var owner: AnyObject?; let paths: Set<String>; let done: () -> Void }
    private var wishes: [Wish] = []
    private var jobs: [String: Operation] = [:]
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .utility
        return q
    }()

    /// Replaces what this owner asked for before. `done` runs each time one of the folders is ready.
    func want(_ paths: [String], for owner: AnyObject, _ done: @escaping () -> Void) {
        wishes.removeAll { $0.owner == nil || $0.owner === owner }
        let missing = paths.filter { known[$0] == nil }
        if !missing.isEmpty { wishes.append(Wish(owner: owner, paths: Set(missing), done: done)) }
        dropUnwanted()
        for p in missing where jobs[p] == nil { start(p) }
    }
    func stop(for owner: AnyObject) {
        wishes.removeAll { $0.owner == nil || $0.owner === owner }
        dropUnwanted()
    }
    /// A stopped folder leaves the list at once, so asking again always starts again.
    private func dropUnwanted() {
        for (p, job) in jobs where !wishes.contains(where: { $0.paths.contains(p) }) { job.cancel(); jobs[p] = nil }
    }
    private func start(_ path: String) {
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            let found = Scan.sizes(path, cancelled: { op?.isCancelled ?? true })
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, let op, self.jobs[path] === op else { return }
                self.jobs[path] = nil
                if let found { self.known.merge(found) { $1 } } else { self.known[path] = 0 }
                self.wishes.filter { $0.paths.contains(path) }.forEach { $0.done() }
            } }
        }
        jobs[path] = op
        queue.addOperation(op)
    }
    func forget(under path: String) { known = known.filter { !Paths.isInside($0.key, path) && !Paths.isInside(path, $0.key) } }
}
