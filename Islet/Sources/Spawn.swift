import Foundation

/// A child process on plain posix_spawn. Work that would drag big frameworks into this process
/// (thumbnails, AirDrop, OCR, colour picking, media metadata) runs in children that exit when done.
final class Child {
    private(set) var pid: pid_t = 0
    private var input: Int32 = -1
    private var source: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?

    static let me = Bundle.main.executablePath ?? CommandLine.arguments[0]

    /// Runs one of the jobs in Helper/main.swift.
    @discardableResult
    static func helper(_ args: [String], done: ((String) -> Void)? = nil) -> Child? { run((me as NSString).deletingLastPathComponent + "/IsletHelper", args, done: done) }

    @discardableResult
    static func run(_ path: String, _ args: [String], done: ((String) -> Void)? = nil) -> Child? {
        var collected = Data()
        let c = Child()
        guard c.start(path, args, data: { collected.append($0) }, end: { done?(String(decoding: collected, as: UTF8.self)) }) else { return nil }
        return c
    }

    func start(_ path: String, _ args: [String], wantsInput: Bool = false, data: @escaping (Data) -> Void, end: @escaping () -> Void) -> Bool {
        var out: [Int32] = [0, 0], inp: [Int32] = [-1, -1]
        guard pipe(&out) == 0 else { return false }
        if wantsInput, pipe(&inp) != 0 { close(out[0]); close(out[1]); return false }
        var fa: posix_spawn_file_actions_t?, attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&fa); posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        if wantsInput { posix_spawn_file_actions_adddup2(&fa, inp[0], 0) } else { posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0) }
        posix_spawn_file_actions_adddup2(&fa, out[1], 1)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + args).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        // The long-lived reader gets the compact allocator too (see main.swift).
        if wantsInput { setenv("MallocSpaceEfficient", "1", 1) }
        let rc = posix_spawn(&pid, path, &fa, &attr, argv, environ)
        if wantsInput { unsetenv("MallocSpaceEfficient") }
        close(out[1])
        if wantsInput { close(inp[0]) }
        guard rc == 0 else { close(out[0]); if wantsInput { close(inp[1]) }; pid = 0; return false }
        input = inp[1]
        if input >= 0 { _ = fcntl(input, F_SETNOSIGPIPE, 1) }
        let fd = out[0]
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        // The source keeps the child alive until EOF.
        s.setEventHandler { [self] in
            var buf = Data(count: max(4096, min(Int(s.data), 1 << 18)))
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 { data(buf.prefix(n)) } else {
                s.cancel()
                source = nil
                if input >= 0 { close(input); input = -1 }
                reap()
                end()
            }
        }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
        return true
    }

    private func reap() {
        guard pid > 0 else { return }
        var st: Int32 = 0
        if waitpid(pid, &st, WNOHANG) == 0 {
            let p = pid
            let s = DispatchSource.makeProcessSource(identifier: p, eventMask: .exit, queue: .main)
            s.setEventHandler { [self] in var st: Int32 = 0; waitpid(p, &st, 0); s.cancel(); exitSource = nil }
            exitSource = s
            s.resume()
            // It may have exited between the two calls.
            if waitpid(p, &st, WNOHANG) != 0 { s.cancel(); exitSource = nil }
        }
        pid = 0
    }

    func send(_ line: String) {
        guard input >= 0 else { return }
        _ = (line + "\n").withCString { write(input, $0, strlen($0)) }
    }

    /// Closing stdin asks a streaming helper to exit.
    func stop() {
        if input >= 0 { close(input); input = -1 }
    }
}
