import Darwin
import Foundation

/// One bounded stdio exchange. A dedicated process group also owns descendants
/// of launcher scripts, so no helper survives a cancelled or timed-out probe.
final class CodexQuotaRPC {
  private let input: SubprocessPipe, output: SubprocessPipe
  private let processID: pid_t
  private var buffer = Data()

  init(executable: URL, environment: [String: String]) throws {
    do {
      input = try SubprocessPipe()
      output = try SubprocessPipe()
    } catch { throw CodexRPCFailure.unavailable }
    var actions: posix_spawn_file_actions_t?
    var attrs: posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw CodexRPCFailure.unavailable }
    defer { posix_spawn_file_actions_destroy(&actions) }
    guard posix_spawnattr_init(&attrs) == 0 else { throw CodexRPCFailure.unavailable }
    defer { posix_spawnattr_destroy(&attrs) }
    guard
      posix_spawn_file_actions_adddup2(
        &actions, input.reader.fileDescriptor, STDIN_FILENO) == 0,
      posix_spawn_file_actions_adddup2(
        &actions, output.writer.fileDescriptor, STDOUT_FILENO) == 0,
      posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
      posix_spawnattr_setpgroup(&attrs, 0) == 0,
      posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        == 0,
      fcntl(input.writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0
    else { throw CodexRPCFailure.unavailable }

    let arguments = [executable.path, "-s", "read-only", "-a", "never", "app-server"]
    let args = arguments.map { argument in argument.withCString { strdup($0) } } + [nil]
    let env = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
    defer { for ptr in args + env { free(ptr) } }
    var pid: pid_t = 0
    let status = posix_spawn(&pid, executable.path, &actions, &attrs, args, env)
    guard status == 0 else {
      throw status == ENOENT ? CodexRPCFailure.missingExecutable : .unavailable
    }
    processID = pid
    try? input.reader.close()
    try? output.writer.close()
  }

  func shutdown() {
    // Keep the direct child unreaped until signalling is complete so its
    // process-group ID cannot be reused, even if a launcher exits first.
    try? input.writer.close()
    try? output.reader.close()
    usleep(90_000)
    _ = kill(-processID, SIGTERM)
    usleep(120_000)
    _ = kill(-processID, SIGKILL)
    var status: Int32 = 0
    while waitpid(processID, &status, 0) < 0 && errno == EINTR {}
  }

  func rateLimits(timeout: TimeInterval) throws -> Data {
    let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
    try send([
      "id": 1, "method": "initialize",
      "params": ["clientInfo": ["name": "TokenDog", "version": "1"]],
    ])
    _ = try response(id: 1, deadline: deadline)
    try send(["method": "initialized", "params": [:]])
    try send(["id": 2, "method": "account/rateLimits/read", "params": [:]])
    return try response(id: 2, deadline: deadline)
  }

  private func send(_ message: [String: Any]) throws {
    try Task.checkCancellation()
    let bytes =
      try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
      + Data([10])
    do { try input.writer.write(contentsOf: bytes) } catch {
      throw CodexRPCFailure.unavailable
    }
  }

  private func response(id: Int, deadline: ContinuousClock.Instant) throws -> Data {
    let descriptor = output.reader.fileDescriptor
    var chunk = [UInt8](repeating: 0, count: 8192)
    while true {
      try Task.checkCancellation()
      guard .now < deadline else { throw CodexRPCFailure.timedOut }
      if let newline = buffer.firstIndex(of: 10) {
        let line = Data(buffer[..<newline])
        buffer.removeSubrange(...newline)
        if line.isEmpty { continue }
        guard let row = try? JSONSerialization.jsonObject(with: line) as? LogFields else {
          throw CodexRPCFailure.incompatible
        }
        if row.count("id") != id { continue }
        if let failure = row.field("error") {
          let message = (failure.string("message") ?? "").lowercased()
          let code = (failure["code"] as? NSNumber)?.intValue
          if code == 401 || code == 403
            || [
              "not logged in", "login required", "log in", "not authenticated", "unauthorized",
              "authentication required", "requires chatgpt", "requires a chatgpt",
              "401 unauthorized",
            ].contains(where: message.contains)
          {
            throw CodexRPCFailure.notLoggedIn
          }
          if [-32600, -32601, -32602].contains(code) { throw CodexRPCFailure.incompatible }
          throw CodexRPCFailure.unavailable
        }
        guard row.field("result") != nil else { throw CodexRPCFailure.incompatible }
        return line
      }
      guard buffer.count < 1_048_576 else { throw CodexRPCFailure.incompatible }
      var fd = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let ready = poll(&fd, 1, 50)
      if ready == 0 || (ready < 0 && errno == EINTR) { continue }
      guard ready > 0 else { throw CodexRPCFailure.unavailable }
      let size = Darwin.read(descriptor, &chunk, chunk.count)
      if size < 0, errno == EINTR { continue }
      guard size > 0 else { throw CodexRPCFailure.incompatible }
      buffer.append(contentsOf: chunk.prefix(size))
    }
  }
}
