import Foundation
import Testing
@testable import TokenDogCore

@Test func knownUsageIsValuedOnceAndUndatedRecordsCarryTheEarliestRate() throws {
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    let rate = PriceRow(models: ["fixture"], currency: "USD", source: URL(string: "https://example.org/price")!,
                        since: time, input: 1, output: 2, read: 0.1, write: nil, rule: nil)
    func row(at stamp: Date?, write: Int = 0) -> UsageEvent {
        UsageEvent(id: "example", source: .codex, sessionID: "synthetic", model: "fixture", timestamp: stamp,
                   input: 800_000, output: 100_000, cacheRead: 200_000, cacheWrite: write, reasoning: 8_000)
    }
    #expect(PriceBook.estimate(row(at: time), using: [rate])?.amount == Decimal(string: "1.02"))
    #expect(PriceBook.estimate(row(at: time.addingTimeInterval(-1)), using: [rate])?.isCarriedForward == true)
    #expect(PriceBook.estimate(row(at: time), using: [rate])?.isCarriedForward == false)
    let undated = try #require(PriceBook.estimate(row(at: nil), using: [rate]))
    #expect(undated.amount == Decimal(string: "1.02") && undated.isCarriedForward)
    #expect(PriceBook.estimate(row(at: time, write: 1), using: [rate]) == nil)
}

@Test func groupedProjectsUseNearestGitRootAndKeepWorktreesDistinct() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let main = root.appending(path: "A/shared"), worktree = root.appending(path: "B/shared")
    try fm.createDirectory(at: main.appending(path: ".git"), withIntermediateDirectories: true)
    try fm.createDirectory(at: worktree, withIntermediateDirectories: true)
    try Data("gitdir: synthetic".utf8).write(to: worktree.appending(path: ".git"))
    let src = main.appending(path: "src/lib").path
    let nested = worktree.appending(path: "src").path
    let names = ProjectGrouping.displayNames(for: [src, nested], aliases: [main.path: "自定义项目"])
    #expect(names[src] == "自定义项目")
    #expect(names[nested] == worktree.path)
}
