import Foundation

/// A small program inside Tidy. It reads one job, answers with a line for each file, and quits.
@main enum Helper {
    static func main() {
        // Without this, writing after Tidy quit would end in a crash report.
        signal(SIGPIPE, SIG_IGN)
        guard let job = try? JSONDecoder().decode(ConvertJob.self, from: FileHandle.standardInput.readDataToEndOfFile()) else { exit(2) }
        Engine.run(job) { r in
            guard var d = try? JSONEncoder().encode(r) else { return }
            d.append(10)
            do { try FileHandle.standardOutput.write(contentsOf: d) } catch { job.clean(); exit(3) }
        }
        try? FileManager.default.removeItem(atPath: job.scratch)
        exit(0)
    }
}
