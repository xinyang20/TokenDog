import Foundation
import Security

/// All quota keychain operations share this executor because the legacy ACL switch is process-wide.
@globalActor public actor QuotaKeychain {
    public static let shared = QuotaKeychain()

    /// Keep the body synchronous: no other vault operation can run while the flag is overridden.
    @QuotaKeychain public static func withInteraction<T>(allowed: Bool, _ body: () throws -> T) throws -> T {
        guard !allowed else { return try body() }
        var previous: DarwinBoolean = false
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed))
        }
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return try body()
    }
}
