import Foundation
import Security
import Testing
@testable import TokenDogCore

struct QuotaKeychainTests {
    private enum FixtureError: Error { case denied }

    private static func interaction() throws -> Bool {
        var allowed: DarwinBoolean = false
        try #require(SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess)
        return allowed.boolValue
    }

    @Test func overlappingPassiveAndManualReadsRestoreTheOriginalProcessPolicy() async throws {
        let original = try Self.interaction()
        defer { _ = SecKeychainSetUserInteractionAllowed(original) }
        for initial in [true, false] {
            try #require(SecKeychainSetUserInteractionAllowed(initial) == errSecSuccess)
            for fails in [false, true] {
                let (entered, signal) = AsyncStream<Void>.makeStream()
                let release = DispatchSemaphore(value: 0)
                let passive = Task {
                    defer { signal.finish() }
                    try await QuotaKeychain.withInteraction(allowed: false) {
                        signal.yield(())
                        #expect(release.wait(timeout: .now() + 5) == .success)
                        #expect(try Self.interaction() == false)
                        if fails { throw FixtureError.denied }
                    }
                }
                for await _ in entered { break }
                let manual = Task {
                    release.signal()
                    return try await QuotaKeychain.withInteraction(allowed: true) { try Self.interaction() }
                }
                do { try await passive.value; #expect(!fails) }
                catch FixtureError.denied { #expect(fails) }
                #expect(try await manual.value == initial)
                #expect(try Self.interaction() == initial)
            }
        }
    }
}
