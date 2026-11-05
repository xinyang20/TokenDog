import CryptoKit
import Darwin
import Foundation

/// Only installation-random key material is stored. Neither the JWT nor its claims are written.
struct CursorQuotaScope {
  private let keyDirectory: URL?
  private let processKey = SymmetricKey(size: .bits256)
  init(directory: URL?) { keyDirectory = directory }

  func id(for subject: String?) throws -> String {
    guard let subject else { return UUID().uuidString }
    let key = try keyDirectory.map { try InstallationKey.load(in: $0, filename: "cursor-scope.key") } ?? processKey
    var bytes = Array(
      HMAC<SHA256>.authenticationCode(for: Data(subject.utf8), using: key).prefix(16))
    bytes[6] = (bytes[6] & 0x0f) | 0x80
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)).uuidString }
  }

}

enum InstallationKey {
  static func load(in directory: URL, filename: String) throws -> SymmetricKey {
    let fm = FileManager.default
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = directory.appending(path: filename)
    func read() throws -> SymmetricKey? {
      let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else {
        if errno == ENOENT { return nil }
        throw CursorQuotaIssue.accessDenied
      }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      var meta = stat()
      guard fstat(fd, &meta) == 0, meta.st_uid == getuid(), meta.st_mode & S_IFMT == S_IFREG,
        meta.st_mode & 0o077 == 0, meta.st_size == 32,
        let data = try handle.read(upToCount: 33), data.count == 32
      else { throw CursorQuotaIssue.accessDenied }
      return SymmetricKey(data: data)
    }
    if let existing = try read() { return existing }
    let temp = directory.appending(path: ".scope-" + UUID().uuidString)
    let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CursorQuotaIssue.accessDenied }
    defer { unlink(temp.path) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    let fresh = SymmetricKey(size: .bits256)
    try fresh.withUnsafeBytes { try file.write(contentsOf: Data($0)) }
    try file.synchronize()
    try file.close()
    // Publish a complete key in one step. A concurrent process may have already won.
    if link(temp.path, url.path) == 0 { return fresh }
    guard errno == EEXIST, let winner = try read() else { throw CursorQuotaIssue.accessDenied }
    return winner
  }
}
