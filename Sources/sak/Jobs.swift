// Servers in the background (from rak, sak's Rust sibling). run_shell starts
// a dev server with `background: true` (or on its own, for the usual server
// commands) and returns while it keeps running. sak notes each one here, so
// /jobs can list and stop them, and a chat that ends with some still running
// asks first: left alone they keep going after sak quits, holding their port.

import Foundation
import SwiftAgentKitTools

final class Jobs: @unchecked Sendable {
    struct Job: Equatable {
        var pid: Int32
        var command: String
        var log: String
        var started: Date
    }

    struct Info: Equatable {
        var job: Job
        var running: Bool
    }

    private let lock = NSLock()
    private var jobs: [Job] = []

    /// After a run_shell call: a background start, if that is what it was.
    func record(command: String, result: String, at date: Date = Date()) {
        guard let (pid, log) = Self.started(result) else { return }
        lock.withLock {
            if !jobs.contains(where: { $0.pid == pid }) { jobs.append(Job(pid: pid, command: command, log: log, started: date)) }
        }
    }

    func list() -> [Info] {
        lock.withLock { jobs }.map { Info(job: $0, running: BackgroundProcess.isAlive(pid: $0.pid)) }
    }

    func running() -> [Info] { list().filter(\.running) }

    /// Stops the job and whatever it started (its whole process group).
    @discardableResult
    func stop(_ pid: Int32) async -> Bool { await BackgroundProcess.stop(pid: pid) }

    // MARK: - Pure (unit-tested)

    /// The pid and log file from run_shell's "started in background (pid N);
    /// still running. Full output: PATH".
    static func started(_ result: String) -> (Int32, String)? {
        guard let range = result.range(of: "started in background (pid ") else { return nil }
        let digits = result[range.upperBound...].prefix { $0.isNumber }
        guard let pid = Int32(digits), pid > 0 else { return nil }
        var log = ""
        if let at = result.range(of: "Full output: ") {
            log = String(result[at.upperBound...].prefix { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
        }
        return (pid, log)
    }

    /// The jobs as /jobs lists them, numbered, two lines each.
    static func lines(_ infos: [Info], now: Date = Date(), home: String = NSHomeDirectory()) -> [String] {
        infos.enumerated().flatMap { i, info -> [String] in
            let minutes = Int(now.timeIntervalSince(info.job.started) / 60)
            let state = info.running ? "running \(minutes) min" : "ended"
            var out = ["  \(i + 1). \(state) · pid \(info.job.pid) · \(oneLine(info.job.command, max: 70))"]
            if !info.job.log.isEmpty {
                let log = info.job.log.hasPrefix(home) ? "~" + info.job.log.dropFirst(home.count) : info.job.log
                out.append("     log: \(log)")
            }
            return out
        }
    }
}
