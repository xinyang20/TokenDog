import Foundation

/// The desktop application's `desktop.projectlessWorkspaceRoot` TOML setting.
/// Nothing in the global JSON state is needed. Other TOML values are never decoded or stored.
enum CodexProjectlessConfig {
  static func root(in config: URL) throws -> String? {
    if (try? config.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return nil }
    let handle: FileHandle
    do { handle = try FileHandle(forReadingFrom: config) } catch let error as NSError
      where [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
    { return nil }
    defer { try? handle.close() }
    var section = ""
    var multiline: UInt8?
    var line = Data()
    var result: String?

    func consume() {
      defer { line.removeAll(keepingCapacity: true) }
      let bytes = [UInt8](line)
      let insideAtStart = multiline != nil
      var index = 0
      var end = bytes.count
      var quote: UInt8?
      while index < bytes.count {
        let byte = bytes[index]
        if let active = multiline {
          if active == 34, byte == 92 {
            index += 2
            continue
          }
          if byte == active, index + 2 < bytes.count, bytes[index + 1] == active,
            bytes[index + 2] == active
          {
            multiline = nil
            index += 3
          } else {
            index += 1
          }
          continue
        }
        if let active = quote {
          if active == 34, byte == 92 {
            index += 2
            continue
          }
          if byte == active { quote = nil }
        } else if byte == 35 {
          end = index
          break
        } else if byte == 34 || byte == 39 {
          if index + 2 < bytes.count, bytes[index + 1] == byte, bytes[index + 2] == byte {
            multiline = byte
            index += 3
            continue
          }
          quote = byte
        }
        index += 1
      }
      guard !insideAtStart, multiline == nil else { return }
      func trimmed(_ input: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var value = input
        while let first = value.first, [9, 13, 32].contains(first) { value = value.dropFirst() }
        while let last = value.last, [9, 13, 32].contains(last) { value = value.dropLast() }
        return value
      }
      let content = trimmed(bytes[..<end])
      if content.first == 91 {
        let desktopHeaders = ["[desktop]", #"["desktop"]"#, "['desktop']"]
        section = desktopHeaders.contains { content.elementsEqual($0.utf8) } ? "desktop" : "other"
        return
      }
      guard let equals = content.firstIndex(of: 61) else { return }
      let key = trimmed(content[..<equals])
      let allowed =
        section == "desktop"
        ? [
          "projectlessWorkspaceRoot", #""projectlessWorkspaceRoot""#, "'projectlessWorkspaceRoot'",
        ]
        : section.isEmpty ? ["desktop.projectlessWorkspaceRoot"] : []
      guard allowed.contains(where: { key.elementsEqual($0.utf8) }) else { return }
      let value = String(decoding: trimmed(content[(equals + 1)...]), as: UTF8.self)
      let path: String?
      if value.first == "'", value.last == "'", value.count >= 2 {
        path = String(value.dropFirst().dropLast())
      } else {
        path = try? JSONDecoder().decode(String.self, from: Data(value.utf8))
      }
      result = path.flatMap {
        $0.hasPrefix("/") && !$0.contains("\0")
          ? URL(fileURLWithPath: $0).standardizedFileURL.path : nil
      }
    }
    while let chunk = try handle.read(upToCount: 4096), !chunk.isEmpty {
      for byte in chunk {
        if byte == 10 {
          consume()
        } else {
          if line.count >= 64 * 1024 { return nil }
          line.append(byte)
        }
      }
    }
    if !line.isEmpty { consume() }
    return result
  }
}
