import Foundation

/// Selected source metadata only; titles never fall back to message text or previews.
public struct SessionMetadata: Codable, Equatable, Sendable {
  public let source: SourceKind
  public let id: String
  public let title: String?
  public let titleUpdatedAt: Date?
  public let project: String?
  public let projectName: String?
  public let projectRoot: String?
  public var isSubagent: Bool {
    if parentID != nil && parentID != id { return true }
    return ["subagent", "subagent_child", "workflow_child", "guardian_review", "agent_created_thread"].contains(role?.lowercased() ?? "")
  }
  public let directory: String?
  public let startedAt: Date?
  public let updatedAt: Date?
  public let parentID: String?
  public let role: String?
  public let model: String?
  public let gitOrigin: String?
  public let gitBranch: String?

  public init(
    source: SourceKind, id: String, title: String? = nil, project: String? = nil,
    projectName: String? = nil,
    directory: String? = nil, startedAt: Date? = nil, updatedAt: Date? = nil,
    parentID: String? = nil,
    role: String? = nil, model: String? = nil, gitOrigin: String? = nil, gitBranch: String? = nil,
    titleUpdatedAt: Date? = nil, projectRoot: String? = nil
  ) {
    self.projectRoot = projectRoot
    self.source = source
    self.id = id
    self.title = title
    self.titleUpdatedAt = titleUpdatedAt
    self.project = project
    self.projectName = projectName
    self.directory = directory
    self.startedAt = startedAt
    self.updatedAt = updatedAt
    self.parentID = parentID
    self.role = role
    self.model = model
    self.gitOrigin = gitOrigin
    self.gitBranch = gitBranch
  }
}

struct ProjectIdentity {
  let key: String?
  let name: String?
  let origin: String?
  var registeredPath: String? = nil
}

/// Per-read caches keep repository discovery proportional to directories, not thread count.
struct ProjectResolver {
  struct Root {
    let id: String
    let name: String?
    let path: String
  }
  let roots: [Root]
  let temporaryRoot: String?
  private var directories: [String: (root: String?, origin: String?)] = [:]
  private var origins: [String: String] = [:]

  init(roots: [Root] = [], temporaryRoot: String? = nil) {
    self.roots = roots.sorted { ($0.path.count, $0.id) > ($1.path.count, $1.id) }
    self.temporaryRoot = temporaryRoot
  }

  static func normalizedOrigin(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw.count <= 4096 else { return nil }
    let host: String
    let path: String
    if raw.contains("://") {
      guard let parts = URLComponents(string: raw), let hostname = parts.host,
        let scheme = parts.scheme?.lowercased(), ["ssh", "https", "http", "git"].contains(scheme)
      else { return nil }
      let defaultPort = ["https": 443, "http": 80, "ssh": 22, "git": 9418][scheme]
      host =
        hostname.lowercased() + (parts.port.flatMap { $0 == defaultPort ? nil : ":\($0)" } ?? "")
      path = parts.path
    } else {
      // SCP transport: [user@]host:owner/repo.git.
      guard let colon = raw.firstIndex(of: ":"), !raw[..<colon].contains("/") else { return nil }
      let server = raw[..<colon].split(separator: "@").last.map(String.init) ?? ""
      guard !server.isEmpty, !server.contains(where: \.isWhitespace) else { return nil }
      host = server.lowercased()
      path = String(raw[raw.index(after: colon)...].prefix { $0 != "?" && $0 != "#" })
    }
    var repo = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if repo.hasSuffix(".git") { repo.removeLast(4) }
    guard !repo.isEmpty, !repo.components(separatedBy: "/").contains("..") else { return nil }
    return "\(host)/\(repo)"
  }

  mutating func resolve(directory: String?, recordedOrigin: String? = nil) -> ProjectIdentity {
    let normalized = directory.flatMap {
      $0.hasPrefix("/") ? URL(fileURLWithPath: $0).standardizedFileURL.path : nil
    }
    let registered = normalized.flatMap { path in roots.first { Self.contains($0.path, path) } }
    let authoritativeOrigin = Self.normalizedOrigin(recordedOrigin)
    let local = authoritativeOrigin == nil ? normalized.map { localRepository($0) } : nil
    if let origin = authoritativeOrigin ?? local?.origin {
      let name = registered?.name ?? origin.split(separator: "/").last.map(String.init)
      return ProjectIdentity(key: "git:\(origin)", name: name, origin: origin)
    }
    if let registered {
      return ProjectIdentity(
        key: "codex-project:\(registered.id)",
        name: registered.name ?? URL(fileURLWithPath: registered.path).lastPathComponent,
        origin: nil, registeredPath: registered.path)
    }
    if let path = normalized, let temporaryRoot, Self.contains(temporaryRoot, path) {
      return ProjectIdentity(key: "codex:projectless", name: "Codex 临时任务", origin: nil)
    }
    let path = local?.root ?? normalized ?? directory
    return ProjectIdentity(
      key: path, name: path.map { URL(fileURLWithPath: $0).lastPathComponent }, origin: nil)
  }

  private static func contains(_ root: String, _ path: String) -> Bool {
    path == root || (root == "/" ? path.hasPrefix("/") : path.hasPrefix(root + "/"))
  }

  private mutating func localRepository(_ path: String) -> (root: String?, origin: String?) {
    if let prior = directories[path] { return prior }
    var cursor = URL(fileURLWithPath: path, isDirectory: true)
    var visited: [String] = []
    var found: (root: String?, origin: String?) = (nil, nil)
    while cursor.path != "/" {
      if let prior = directories[cursor.path] {
        found = prior
        break
      }
      visited.append(cursor.path)
      if FileManager.default.fileExists(atPath: cursor.appending(path: ".git").path) {
        let root = cursor.path
        if origins[root] == nil { origins[root] = Self.gitOrigin(root) ?? "" }
        let remote = origins[root].flatMap { $0.isEmpty ? nil : $0 }
        found = (root, remote)
        break
      }
      cursor.deleteLastPathComponent()
    }
    for parent in visited { directories[parent] = found }
    return found
  }

  private static func gitOrigin(_ root: String) -> String? {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    command.arguments = [
      "-C", root, "config", "--local", "--no-includes", "--get", "remote.origin.url",
    ]
    command.environment = [
      "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_OPTIONAL_LOCKS": "0",
    ]
    guard let pipe = try? SubprocessPipe() else { return nil }
    command.standardOutput = pipe.writer
    command.standardError = FileHandle.nullDevice
    do { try command.run() } catch { return nil }
    try? pipe.writer.close()
    let output = pipe.reader.readDataToEndOfFile()
    command.waitUntilExit()
    guard command.terminationStatus == 0, output.count < 4096 else { return nil }
    return normalizedOrigin(
      String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
  }
}
