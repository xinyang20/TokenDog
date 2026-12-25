import AppKit
import SwiftUI
@testable import TokenDogCore
import XCTest
@testable import TokenDog

private actor FeedStub {
    var result: Result<Data, AppUpdateError>
    init(_ result: Result<Data, AppUpdateError>) { self.result = result }
    func set(_ value: Result<Data, AppUpdateError>) { result = value }
    func read() throws -> Data { try result.get() }
}

@MainActor final class UpdateCenterTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "TokenDog.test.updates." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func manifest(_ version: String, minimum: String = "0.0.1", system: String = "14.0") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schema": 1, "version": version, "minimumVersion": minimum, "minimumSystem": system,
            "download": "https://github.com/xinyang20/TokenDog/releases/download/v\(version)/TokenDog.dmg",
            "releases": ["0.0.4", "0.0.3"].map { ["version": $0, "notes": ["zh-Hans": ["更新内容 \($0)，这一条较长，用来确认说明文字会自动换行而不会被截断。", "第二条"],
                                                                            "en": ["Changes in \($0), long enough to confirm that the notes wrap instead of being cut off.", "Second"]]] },
        ])
    }
    private func center(_ feed: FeedStub, current: String = "0.0.2") -> UpdateCenter {
        UpdateCenter(defaults: defaults, current: ReleaseVersion(current), fetch: { try await feed.read() })
    }

    func testOptionalUpdatePromptsOncePerVersion() async throws {
        let feed = FeedStub(.success(try manifest("0.0.3")))
        let first = center(feed)
        XCTAssertFalse(first.showsDetails)
        await first.check()
        XCTAssertEqual(first.status, .optional)
        XCTAssertTrue(first.showsDetails)
        // Not shown yet, for example because the main window was closed.
        XCTAssertTrue(center(feed).showsDetails)
        first.markOffered(); first.showsDetails = false
        await first.check()
        XCTAssertFalse(first.showsDetails)
        let relaunched = center(feed)
        XCTAssertFalse(relaunched.showsDetails)
        XCTAssertEqual(relaunched.available?.version.description, "0.0.3")
        await feed.set(.success(try manifest("0.0.4")))
        await relaunched.check()
        XCTAssertTrue(relaunched.showsDetails)
        XCTAssertEqual(relaunched.notes.map(\.version.description), ["0.0.4", "0.0.3"])
    }

    func testRequirementSurvivesOfflineRelaunchAndCanBeWithdrawn() async throws {
        let feed = FeedStub(.success(try manifest("0.0.3", minimum: "0.0.3")))
        let online = center(feed)
        await online.check()
        XCTAssertTrue(online.isRequired)
        XCTAssertFalse(online.showsDetails)
        await feed.set(.failure(.unreachable))
        let offline = center(feed)
        offline.automatic = false
        XCTAssertTrue(offline.isRequired)
        await offline.check(manual: true)
        XCTAssertTrue(offline.isRequired)
        XCTAssertNotNil(offline.problem)
        await feed.set(.success(try manifest("0.0.3")))
        await offline.check(manual: true)
        XCTAssertFalse(offline.isRequired)
        XCTAssertNil(offline.problem)
        XCTAssertFalse(center(feed, current: "0.0.3").isRequired)
    }

    func testFailuresStayQuietUnlessRequestedAndNeverLock() async throws {
        let feed = FeedStub(.failure(.unpublished))
        let center = center(feed)
        XCTAssertTrue(center.isDue())
        await center.check()
        XCTAssertNil(center.problem)
        XCTAssertEqual(center.status, .current)
        XCTAssertFalse(center.isDue(now: .now.addingTimeInterval(5 * 3600)))
        XCTAssertTrue(center.isDue(now: .now.addingTimeInterval(7 * 3600)))
        await center.check(manual: true)
        XCTAssertNotNil(center.problem)
        await feed.set(.success(Data("{}".utf8)))
        await center.check()
        XCTAssertEqual(center.status, .current)
        await feed.set(.success(try manifest("0.0.3", minimum: "0.0.3", system: "99.0")))
        await center.check()
        XCTAssertEqual(center.status, .unsupported)
        XCTAssertFalse(center.isDue(now: .now.addingTimeInterval(23 * 3600)))
        XCTAssertTrue(center.isDue(now: .now.addingTimeInterval(25 * 3600)))
        XCTAssertTrue(center.isDue(now: .now.addingTimeInterval(-3600)))
    }

    func testRequiredUpdateStopsBackgroundWork() async throws {
        let store = DesktopStore()
        store.suspend()
        await store.bootstrap()
        XCTAssertNil(store.queryService)
        await store.resume()
        XCTAssertFalse(store.suspended)
    }

    func testUpdateScreens() async throws {
        let feed = FeedStub(.success(try manifest("0.0.4")))
        let optional = center(feed)
        await optional.check()
        let store = DesktopStore()
        try capture(UpdateSheet(center: optional), CGSize(width: 480, height: 470), "optional")
        try capture(MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty), updates: optional), CGSize(width: 1000, height: 640), "sidebar")
        try capture(StatusPanel(store: store, quotas: QuotaCenter(demoState: .empty), updates: optional), CGSize(width: 332, height: 420), "menu")
        try capture(VStack(alignment: .leading) { UpdateSettings(center: optional) }.buttonStyle(DashboardButton()).padding().background(Theme.background),
                    CGSize(width: 640, height: 190), "settings")
        await feed.set(.success(try manifest("0.0.4", minimum: "0.0.4")))
        let required = center(feed)
        await required.check()
        try capture(MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty), updates: required), CGSize(width: 1000, height: 640), "required")
        try capture(StatusPanel(store: store, quotas: QuotaCenter(demoState: .empty), updates: required), CGSize(width: 332, height: 130), "required-menu")
    }

    private func capture(_ view: some View, _ size: CGSize, _ name: String) throws {
        let host = NSHostingView(rootView: view.environment(\.locale, AppLanguage.locale))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.frame = CGRect(origin: .zero, size: size)
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: .now + 0.1) }
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = "update-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
