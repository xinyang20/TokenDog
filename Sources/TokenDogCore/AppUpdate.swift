import Foundation

public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let parts: [Int]

    public init?(_ text: String) {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        guard fields.count == 3, numbers.count == 3 else { return nil }
        parts = numbers
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }
    public static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

public enum AppUpdateError: Error, Equatable {
    case unreachable, unpublished, invalid
}

/// The `latest.json` attached to a GitHub Release. Everything in it is untrusted until `init(data:)` succeeds.
public struct AppUpdate: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case current, unsupported, optional, required }

    public struct Notes: Sendable, Equatable, Identifiable {
        public let version: ReleaseVersion
        let lines: [String: [String]]
        public var id: ReleaseVersion { version }

        public func lines(for language: String) -> [String] {
            let fallbacks = language.hasPrefix("zh") ? ["zh-Hans", "en"] : ["en", "zh-Hans"]
            return ([language] + fallbacks).lazy.compactMap { lines[$0] }.first { !$0.isEmpty } ?? []
        }
    }

    public static let feed = URL(string: "https://github.com/xinyang20/TokenDog/releases/latest/download/latest.json")!
    public static let releasesPage = URL(string: "https://github.com/xinyang20/TokenDog/releases")!
    static let sizeLimit = 256 * 1024

    public let version: ReleaseVersion
    public let publishedAt: Date?
    public let download: URL
    let minimumVersion: ReleaseVersion
    let minimumSystem: OperatingSystemVersion
    private let releases: [Notes]

    private struct Payload: Decodable {
        struct Release: Decodable { let version: String, notes: [String: [String]] }
        let schema: Int, version: String, publishedAt: String?, minimumVersion: String, minimumSystem: String
        let download: String, releases: [Release]
    }

    public init(data: Data) throws {
        guard data.count <= Self.sizeLimit, let payload = try? JSONDecoder().decode(Payload.self, from: data), payload.schema == 1,
              let version = ReleaseVersion(payload.version), let minimum = ReleaseVersion(payload.minimumVersion), minimum <= version,
              payload.download == Self.releasesPage.absoluteString + "/download/v\(version)/TokenDog.dmg",
              let download = URL(string: payload.download) else { throw AppUpdateError.invalid }
        let system = payload.minimumSystem.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(system.count), !system.contains(nil) else { throw AppUpdateError.invalid }
        let numbers = system.compactMap { $0 } + [0, 0]
        self.version = version
        self.download = download
        minimumVersion = minimum
        minimumSystem = OperatingSystemVersion(majorVersion: numbers[0], minorVersion: numbers[1], patchVersion: numbers[2])
        publishedAt = payload.publishedAt.flatMap { try? Date($0, strategy: .iso8601) }
        releases = payload.releases.compactMap { release in
            ReleaseVersion(release.version).map { Notes(version: $0, lines: release.notes) }
        }.sorted { $0.version > $1.version }
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.version == b.version && a.minimumVersion == b.minimumVersion && a.releases == b.releases
    }

    public func status(current: ReleaseVersion, system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Status {
        guard version > current else { return .current }
        let have = [system.majorVersion, system.minorVersion, system.patchVersion]
        let need = [minimumSystem.majorVersion, minimumSystem.minorVersion, minimumSystem.patchVersion]
        // A Mac that cannot run the new version must never be locked out of the installed one.
        guard !have.lexicographicallyPrecedes(need) else { return .unsupported }
        return current < minimumVersion ? .required : .optional
    }

    /// Changes from every release the user skipped, newest first.
    public func notes(since current: ReleaseVersion) -> [Notes] {
        releases.filter { $0.version > current && $0.version <= version }
    }

    public static func fetch(from url: URL = feed) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: GitHubRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let file: URL, response: URLResponse
        do { (file, response) = try await session.download(from: url) }
        catch { throw AppUpdateError.unreachable }
        defer { try? FileManager.default.removeItem(at: file) }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 404: throw AppUpdateError.unpublished
        default: throw AppUpdateError.unreachable
        }
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= sizeLimit,
              let data = try? Data(contentsOf: file) else { throw AppUpdateError.invalid }
        return data
    }
}

/// GitHub serves release attachments from its own download hosts.
final class GitHubRedirect: NSObject, URLSessionTaskDelegate {
    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allows(request.url) ? request : nil)
    }
}
