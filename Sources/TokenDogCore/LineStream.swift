import Foundation
import CZstd

/// Reads complete JSONL records without materializing the transcript or its decompressed copy.
enum LineStream {
    static func read(_ url: URL, onLine: (Data, Bool) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = 64 * 1024
        func nextChunk() throws -> Data {
            try autoreleasepool { try handle.read(upToCount: size) ?? Data() }
        }
        var pending = Data()
        func consume(_ bytes: UnsafeRawBufferPointer) throws {
            var start = 0
            for index in bytes.indices where bytes[index] == 10 {
                pending.append(contentsOf: bytes[start..<index])
                if !pending.isEmpty { try onLine(pending, true) }
                pending.removeAll(keepingCapacity: true)
                start = index + 1
            }
            pending.append(contentsOf: bytes[start..<bytes.count])
            if pending.count > 64 * 1024 * 1024 { throw ImportError.incompatibleFormat }
        }

        var chunk = try nextChunk()
        guard !chunk.isEmpty else { return }
        let magic = Array(chunk.prefix(4))
        let compressed = magic == [0x28, 0xb5, 0x2f, 0xfd]
            || (magic.count == 4 && (0x50...0x5f).contains(magic[0]) && Array(magic.dropFirst()) == [0x2a, 0x4d, 0x18])
        if compressed {
            guard let decoder = ZSTD_createDStream() else { throw ImportError.unreadable }
            defer { ZSTD_freeDStream(decoder) }
            guard ZSTD_isError(ZSTD_initDStream(decoder)) == 0,
                  ZSTD_isError(ZSTD_DCtx_setParameter(decoder, ZSTD_d_windowLogMax, 27)) == 0
            else { throw ImportError.unreadable }
            var output = [UInt8](repeating: 0, count: Int(ZSTD_DStreamOutSize()))
            var remaining = 1
            repeat {
                try Task.checkCancellation()
                // FileHandle and Foundation decoding can retain autoreleased buffers
                // until the entire synchronous scan finishes unless drained per chunk.
                try autoreleasepool {
                    try chunk.withUnsafeBytes { inputBytes in
                        var input = ZSTD_inBuffer(src: inputBytes.baseAddress, size: inputBytes.count, pos: 0)
                        var full = false
                        repeat {
                            try output.withUnsafeMutableBytes { outputBytes in
                                var dest = ZSTD_outBuffer(dst: outputBytes.baseAddress, size: outputBytes.count, pos: 0)
                                remaining = ZSTD_decompressStream(decoder, &dest, &input)
                                guard ZSTD_isError(remaining) == 0 else { throw ImportError.incompatibleFormat }
                                full = dest.pos == dest.size && remaining != 0
                                try consume(UnsafeRawBufferPointer(rebasing: outputBytes[..<dest.pos]))
                            }
                        } while input.pos < input.size || full
                    }
                }
                chunk = try nextChunk()
            } while !chunk.isEmpty
            guard remaining == 0 else { throw ImportError.sourceChanged }
        } else {
            repeat {
                try Task.checkCancellation()
                try autoreleasepool { try chunk.withUnsafeBytes { try consume($0) } }
                chunk = try nextChunk()
            } while !chunk.isEmpty
        }
        if !pending.isEmpty { try onLine(pending, false) }
    }
}
