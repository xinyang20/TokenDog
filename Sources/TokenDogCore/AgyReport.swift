import Foundation
import Darwin

public enum AgyReportFailure: Error {
    case missingExecutable, unsupportedVersion, signInRequired, commandFailed
}

public enum AgyReport {
    public static func decode(_ data: Data, at time: Date = .now) throws -> (key: String, snapshot: QuotaSnapshot) {
        guard data.count <= 1_048_576, let row = (try? JSONSerialization.jsonObject(with: data)) as? LogFields,
              row.string("status") == "SUCCESS", (row.count("num_turns") ?? 0) == 0,
              let command = row.field("command"), let body = command.field("data") else { throw QuotaFailure.invalidFormat }
        if command.string("name") == "credits" {
            guard let value = QuotaDecoder.number(body["remaining_credits"]), value >= 0 else { throw QuotaFailure.unavailable }
            return ("googleCredits", .init(observedAt: time, metrics: [.init("Google AI credits", value, "credits")]))
        }
        guard ["quota", "usage"].contains(command.string("name")), let groups = body["groups"] as? [LogFields] else {
            throw QuotaFailure.invalidFormat
        }
        var samples = [SubscriptionWindowSample]()
        var keys = Set<String>()
        for group in groups {
            guard let name = group.string("name"), let buckets = group["buckets"] as? [LogFields] else { continue }
            let first = samples.count
            for bucket in buckets {
                guard bucket["disabled"] as? Bool != true, let id = bucket.string("id"),
                      let window = bucket.string("window") else { continue }
                let fraction = QuotaDecoder.number(bucket["remaining_fraction"]).flatMap { (0...1).contains($0) ? $0 : nil }
                let remaining = QuotaDecoder.number(bucket["remaining_amount"]).flatMap { $0 >= 0 ? $0 : nil }
                let unit = bucket.string("unit")
                guard fraction != nil || (remaining != nil && unit != nil) else { continue }
                guard keys.insert(id).inserted else { throw QuotaFailure.invalidFormat }
                let cycle: SubscriptionCycle = window == "weekly" ? .weekly : window == "5h" ? .fiveHours : .reported
                samples.append(.init(plan: .googleAI, pool: .plan, scope: "", windowKey: id,
                                     label: name + " · " + (window == "5h" ? "5h" : window), cycle: cycle,
                                     observedAt: time, resetsAt: QuotaDecoder.reset(bucket["reset_time"]),
                                     durationMinutes: cycle == .weekly ? 10080 : cycle == .fiveHours ? 300 : nil,
                                     percentUsed: fraction.map { (1 - $0) * 100 }, remaining: remaining, unit: unit))
            }
            let ordered = samples[first...].enumerated().sorted { ($0.element.durationMinutes ?? .max, $0.offset) < ($1.element.durationMinutes ?? .max, $1.offset) }
            samples.replaceSubrange(first..., with: ordered.map(\.element))
        }
        guard !samples.isEmpty else { throw QuotaFailure.unavailable }
        return ("antigravity", GoogleQuota.snapshot(samples, time: time))
    }

    public static func readFile(_ file: URL) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 1_048_576 else {
            throw QuotaFailure.invalidFormat
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1_048_577) ?? Data()
        guard data.count <= 1_048_576 else { throw QuotaFailure.invalidFormat }
        return data
    }

    public static func projection(_ data: Data, now: Date = .now) throws -> QuotaSnapshot {
        guard data.count <= 1_048_576, let row = (try? JSONSerialization.jsonObject(with: data)) as? LogFields,
              Set(row.keys).isSubset(of: ["product", "plan_tier", "quota", "observed_at"]),
              row.string("product") == "antigravity", let observed = QuotaDecoder.reset(row["observed_at"]),
              observed <= now, let buckets = row.field("quota") else { throw QuotaFailure.invalidFormat }
        var windows = [SubscriptionWindowSample]()
        for id in buckets.keys.sorted() {
            guard let bucket = buckets.field(id), bucket["disabled"] as? Bool != true,
                  let fraction = QuotaDecoder.number(bucket["remaining_fraction"]), (0...1).contains(fraction) else { continue }
            let cycle: SubscriptionCycle = id.hasSuffix("-weekly") ? .weekly : id.hasSuffix("-5h") ? .fiveHours : .reported
            windows.append(.init(plan: .googleAI, pool: .plan, scope: "", windowKey: id, label: id, cycle: cycle,
                                 observedAt: observed, resetsAt: QuotaDecoder.reset(bucket["reset_time"]),
                                 durationMinutes: cycle == .weekly ? 10080 : cycle == .fiveHours ? 300 : nil,
                                 percentUsed: (1 - fraction) * 100))
        }
        let plan = row.string("plan_tier")
        guard !windows.isEmpty || plan != nil else { throw QuotaFailure.unavailable }
        return GoogleQuota.snapshot(windows, time: observed, plan: plan)
    }

    static func supportsReports(_ version: String) -> Bool {
        let pieces = version.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3 else { return false }
        let numbers = pieces.compactMap { Int($0) }
        return numbers.count == 3 && numbers.allSatisfy { $0 >= 0 } && !numbers.lexicographicallyPrecedes([1, 1, 11])
    }

    public static func fetch(credits: Bool) async throws -> QuotaSnapshot {
        let env = ProcessInfo.processInfo.environment
        let paths = (env["PATH"] ?? "").split(separator: ":").filter { $0.first == "/" }.map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin").path]
        guard let executable = paths.map({ URL(fileURLWithPath: $0).appending(path: "agy") }).first(where: {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }) else { throw AgyReportFailure.missingExecutable }
        return try await fetch(credits: credits, executable: executable, environment: env)
    }

    static func fetch(credits: Bool, executable: URL, environment inherited: [String: String]) async throws -> QuotaSnapshot {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appending(path: "TokenDog-agy-" + UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let opener = directory.appending(path: "open")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: opener)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: opener.path)
        var environment = inherited
        environment["PATH"] = directory.path + ":" + (inherited["PATH"] ?? "/usr/bin:/bin")
        environment["BROWSER"] = opener.path
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"

        func run(_ arguments: [String], timeout: Duration) async throws -> Data {
            try Task.checkCancellation()
            guard let pipe = try? SubprocessPipe() else { throw QuotaFailure.unavailable }
            defer { try? pipe.reader.close() }
            let fd = pipe.reader.fileDescriptor
            var actions: posix_spawn_file_actions_t?
            var attributes: posix_spawnattr_t?
            guard posix_spawn_file_actions_init(&actions) == 0 else { throw QuotaFailure.unavailable }
            defer { posix_spawn_file_actions_destroy(&actions) }
            guard posix_spawnattr_init(&attributes) == 0 else { throw QuotaFailure.unavailable }
            defer { posix_spawnattr_destroy(&attributes) }
            guard posix_spawn_file_actions_addchdir_np(&actions, directory.path) == 0,
                  posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
                  posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
                  posix_spawn_file_actions_adddup2(&actions, pipe.writer.fileDescriptor, STDOUT_FILENO) == 0,
                  posix_spawnattr_setpgroup(&attributes, 0) == 0,
                  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw QuotaFailure.unavailable }
            let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
            let envp = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
            defer { for pointer in argv + envp { free(pointer) } }
            var pid: pid_t = 0
            guard posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp) == 0 else { throw QuotaFailure.unavailable }
            var reaped = false
            defer {
                if !reaped {
                    kill(-pid, SIGKILL)
                    var status: Int32 = 0
                    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                }
            }
            try pipe.writer.close()
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var output = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    guard output.count + count <= 1_048_576 else { throw QuotaFailure.invalidFormat }
                    output.append(buffer, count: count)
                } else if count == 0 {
                    // Observe exit without reaping so the group ID remains owned during cleanup.
                    var info = siginfo_t()
                    guard waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 else {
                        if errno == EINTR { continue }
                        throw QuotaFailure.unavailable
                    }
                    if info.si_pid != 0 {
                        kill(-pid, SIGKILL)
                        var status: Int32 = 0
                        var result: pid_t
                        repeat { result = waitpid(pid, &status, 0) } while result < 0 && errno == EINTR
                        reaped = result == pid
                        guard reaped else { throw AgyReportFailure.commandFailed }
                        if status != 0 { throw reportFailure(output) }
                        return output
                    }
                    try await Task.sleep(for: .milliseconds(50))
                } else if count < 0 && errno != EAGAIN && errno != EINTR { throw QuotaFailure.unavailable }
                else { try await Task.sleep(for: .milliseconds(50)) }
            }
        }
        let version = try await run(["--version"], timeout: .seconds(4))
        guard supportsReports(String(decoding: version, as: UTF8.self)) else { throw AgyReportFailure.unsupportedVersion }
        let report = try await run(["-p", credits ? "/credits" : "/usage", "--output-format", "json"], timeout: .seconds(45))
        if let envelope = (try? JSONSerialization.jsonObject(with: report)) as? LogFields,
           let status = envelope.string("status"), status != "SUCCESS" { throw reportFailure(report) }
        let result = try decode(report)
        guard result.key == (credits ? "googleCredits" : "antigravity") else { throw QuotaFailure.invalidFormat }
        return result.snapshot
    }

    private static func reportFailure(_ data: Data) -> Error {
        let message = String(decoding: data.prefix(16_384), as: UTF8.self).lowercased()
        if ["unauthenticated", "not logged in", "login required", "please sign in"].contains(where: message.contains) {
            return AgyReportFailure.signInRequired
        }
        if ["resource_exhausted", "too many requests", "rate limited"].contains(where: message.contains) {
            return QuotaFailure.rateLimited(until: nil)
        }
        return AgyReportFailure.commandFailed
    }
}
