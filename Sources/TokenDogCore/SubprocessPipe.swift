import Darwin
import Foundation

/// Foundation's nonthrowing Pipe initializer can return unusable handles at the file limit.
struct SubprocessPipe {
  let reader: FileHandle
  let writer: FileHandle

  init() throws {
    var fds: [Int32] = [-1, -1]
    guard Darwin.pipe(&fds) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
    writer = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
    for fd in fds {
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
  }
}
