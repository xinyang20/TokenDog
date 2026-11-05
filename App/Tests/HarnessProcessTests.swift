import Foundation
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class HarnessProcessTests: XCTestCase {
    func testLiveDisplayFollowsLocalProcessMeteringAndExit() async throws {
        let suite = "TokenDog-process-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scans = ScanCoordinator(defaults: defaults)
        let monitor = scans.harnessMonitor
        monitor.configure(watching: true, sources: [.zcode])
        defer { monitor.configure(watching: false, sources: []) }
        try XCTSkipIf(scans.live != .idle, "已有 Zcode 进程，跳过以隔离用户工作。")

        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appending(path: "zcode")
        // Recent macOS versions kill a copied Apple platform binary outside its signed system location.
        let source = directory.appending(path: "probe.c")
        try "#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(filePath: "/usr/bin/xcrun")
        compiler.arguments = ["--sdk", "macosx", "clang", source.path, "-o", executable.path]
        try compiler.run()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { return XCTFail("无法构建临时测试进程。") }

        // The monitor intentionally excludes TokenDog's own direct children.
        // This shell owns the probe and reaps it when the test closes stdin.
        let input = Pipe()
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", #"""
        "$1" &
        probe=$!
        read -r line
        kill "$probe" 2>/dev/null
        wait "$probe" 2>/dev/null
        exit 0
        """#, "test-harness", executable.path]
        shell.standardInput = input
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        try shell.run()
        defer {
            try? input.fileHandleForWriting.close()
            shell.waitUntilExit()
        }

        let clock = ContinuousClock()
        let discoveryDeadline = clock.now.advanced(by: .seconds(5))
        while scans.live == .idle && clock.now < discoveryDeadline {
            try await Task.sleep(for: .milliseconds(50))
            monitor.refreshProcesses()
        }
        XCTAssertEqual(scans.live.headline, SourceKind.zcode.label + " · 已打开")
        XCTAssertEqual(scans.live.compactValue, "已打开")

        let sample = HarnessActivity(source: .zcode, sessionID: "fixture", observedAt: .now,
                                     phase: .request, speed: 42)
        monitor.receive(["fixture": sample], source: .zcode)
        XCTAssertEqual(scans.live.headline, SourceKind.zcode.label + " · 刚更新用量")
        XCTAssertEqual(scans.live.detail, "最近请求 42 tok/s")
        XCTAssertEqual(scans.live.compactValue, "42 tok/s")

        try input.fileHandleForWriting.write(contentsOf: Data([0x0a]))
        // Do not refresh the process list here: the native exit notification must update the display itself.
        let exitDeadline = clock.now.advanced(by: .seconds(5))
        while scans.live != .idle && clock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(scans.live, .idle)
    }
}
