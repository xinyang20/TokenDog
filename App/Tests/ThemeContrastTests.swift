import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class ThemeContrastTests: XCTestCase {
    func testOpenSurfaceRecolorsAndPreferencesPersist() async throws {
        struct Sample: View {
            var body: some View {
                HStack(spacing: 0) {
                    Theme.background
                    ForEach([0xFFFFFF, 0xFAF9F5, 0x262624, 0x111111, 0xF4EEE1, 0x0B0920, 0x0D1012, 0x000000], id: \.self) { rgb in
                        Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
                    }
                }
            }
        }
        let appearance = AppearanceSettings.shared
        let pack = appearance.pack, mode = appearance.mode
        defer { appearance.pack = pack; appearance.mode = mode }
        let host = NSHostingView(rootView: Sample())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 180, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        for (theme, style, swatch) in [(ThemePack.standard, DisplayAppearance.light, 1),
                                          (.absolutely, .light, 2), (.absolutely, .dark, 3), (.standard, .dark, 4),
                                          (.broadsheet, .light, 5), (.neon, .dark, 6), (.terminal, .dark, 7), (.minimal, .dark, 8)] {
            appearance.pack = theme
            appearance.mode = style
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            // Compare with a known sRGB swatch in the same backing bitmap and display profile.
            func pixel(_ index: Int) throws -> NSColor {
                try XCTUnwrap(bitmap.colorAt(x: (2 * index + 1) * bitmap.pixelsWide / 18,
                    y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            }
            let actual = try pixel(0), expected = try pixel(swatch)
            XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.005)
            XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.005)
            XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.005)
            XCTAssertEqual(DemoMode.defaults.string(forKey: "displayAppearance"), style.rawValue)
            XCTAssertEqual(DemoMode.defaults.string(forKey: "themePack"), theme.rawValue)
        }
    }

    func testFilterListRecolorsWhileOpenAndAppliesSelection() async throws {
        let appearance = AppearanceSettings.shared
        let pack = appearance.pack, mode = appearance.mode, accent = appearance.accentChoice
        defer { appearance.pack = pack; appearance.mode = mode; appearance.accentChoice = accent }
        let store = DesktopStore()
        let host = NSHostingView(rootView: WindowFilterBar(store: store))
        let window = NSWindow(contentRect: .init(x: 200, y: 300, width: 540, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func openPopup(_ action: () throws -> Void) async throws -> NSWindow {
            let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            try action()
            try await Task.sleep(for: .milliseconds(300))
            return try XCTUnwrap(NSApp.windows.first { $0.isVisible && !previous.contains(ObjectIdentifier($0)) })
        }
        func clickLabel(_ text: String, in popup: NSWindow) throws {
            let labels = try visibleLabels(in: XCTUnwrap(popup.contentView))
            let point = try XCTUnwrap(labels.first { $0.0.contains(text) }?.1, "\(labels.map(\.0))")
            try click(point, in: popup)
        }
        try await Task.sleep(for: .milliseconds(150))
        let panel = try await openPopup { store.filter.preset = .custom }
        let list = try await openPopup { try clickLabel("所有工具", in: panel) }
        let view = try XCTUnwrap(list.contentView)
        for (style, mode, choice) in [(ThemePack.standard, DisplayAppearance.light, AccentChoice.automatic),
                                       (.absolutely, .dark, .automatic), (.absolutely, .light, .teal)] {
            appearance.pack = style
            appearance.mode = mode
            appearance.accentChoice = choice
            try await Task.sleep(for: .milliseconds(150))
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            // Inspect the hue instead of exact RGB values, which depend on the display profile.
            var matches = 0
            for x in stride(from: 10, to: bitmap.pixelsWide, by: 8) {
                for y in stride(from: 10, to: bitmap.pixelsHigh, by: 8) {
                    guard let rgb = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let r = rgb.redComponent, g = rgb.greenComponent, b = rgb.blueComponent
                    let isHighlight: Bool
                    if choice == .teal {
                        isHighlight = g - r > 0.04 && b - r > 0.025 && g > 0.85
                    } else if style == .absolutely {
                        isHighlight = r - g > 0.07 && r > b && r < 0.5
                    } else {
                        isHighlight = b - r > 0.05 && b > g && r > 0.8
                    }
                    if isHighlight { matches += 1 }
                }
            }
            XCTAssertGreaterThan(matches, 40, "选中行背景应跟随 \(style) / \(mode) / \(choice)")
        }
        try clickLabel("Codex", in: list)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(store.filter.source, .codex)
        XCTAssertFalse(list.isVisible)
        XCTAssertTrue(panel.isVisible)
    }

    func testContrastForEveryPackAndAppearance() {
        let appearance = AppearanceSettings.shared, previous = appearance.pack
        let previousAccent = appearance.accentChoice
        defer { appearance.pack = previous; appearance.accentChoice = previousAccent }
        for pack in ThemePack.allCases {
            appearance.pack = pack
            for scheme in [ColorScheme.light, .dark] {
                var env = EnvironmentValues()
                env.colorScheme = scheme
                func luminance(_ color: Color) -> Double {
                    let rgb = color.resolve(in: env)
                    return 0.2126 * Double(rgb.linearRed) + 0.7152 * Double(rgb.linearGreen) + 0.0722 * Double(rgb.linearBlue)
                }
                func contrast(_ foreground: Color, _ background: Color) -> Double {
                    let a = luminance(foreground), b = luminance(background)
                    return (max(a,b) + 0.05) / (min(a,b) + 0.05)
                }
                func check(_ name: String, _ foreground: Color, _ minimum: Double, _ surfaces: [Color]) {
                    let ratio = surfaces.map { contrast(foreground, $0) }.min()!
                    print("R3contrast|\(pack.rawValue)|\(scheme == .light ? "浅色" : "深色")|\(name)|\(String(format: "%.2f", ratio))")
                    XCTAssertGreaterThanOrEqual(ratio, minimum, name)
                }
                for choice in AccentChoice.allCases {
                    appearance.accentChoice = choice
                    check(choice.label, Theme.accent, 4.5, [Theme.background, Theme.surface, Theme.layer, Theme.rail, Theme.selection])
                    check(choice.label + "总览", Theme.heroAccent, 4.5, [Theme.heroStart, Theme.heroEnd])
                }
                appearance.accentChoice = .automatic
                for (label, color, minimum) in [("正文", Theme.ink, 4.5), ("次要", Theme.muted, 3.0), ("强调", Theme.accent, 4.5)] {
                    check(label, color, minimum, [Theme.surface, Theme.background, Theme.layer, Theme.rail])
                }
                for source in SourceKind.allCases {
                    check(source.rawValue, Theme.toolColor(source), 3, [Theme.surface, Theme.background])
                }
                check("Anthropic", Theme.reservedAnthropicColor, 3, [Theme.surface, Theme.background])
            }
        }
    }
}
