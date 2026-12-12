import SwiftUI
import XCTest
import TokenDogCore
@testable import TokenDog

@MainActor final class SourceColorTests: XCTestCase {
    func testBundledSourceMarksRenderWithoutInstalledApps() throws {
        for name in ["AntigravityMark", "CursorMark", "WindsurfMark", "DeepSeekMark", "OpenCodeMark", "ZaiMark"] {
            let image = try XCTUnwrap(NSImage(named: name))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
            let center = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(center.alphaComponent, 0.8, name)
            guard name == "AntigravityMark" else { continue }
            let channels = [center.redComponent, center.greenComponent, center.blueComponent]
            XCTAssertGreaterThan(try XCTUnwrap(channels.max()) - XCTUnwrap(channels.min()), 0.1, name)
        }
    }

    func testSourcePaletteInBothAppearances() {
        let expected: [SourceKind: [UInt32]] = [
            .codex: [0x236EA8, 0x79BEFF], .cursor: [0x191A1D, 0xF3F3F3],
            .devinCLI: [0x83858B, 0xC0C3C9], .devinDesktop: [0x83858B, 0xC0C3C9],
            .dsh: [0x193765, 0x6489C1], .zcode: [0x484C54, 0x858994],
            .openCode: [0x7952A5, 0xC3A1ED], .droid: [0x96471A, 0xF19859],
            .antigravity: [0x3161AE, 0x90B4F1], .claude: [0xAD5329, 0xF3A377]
        ]
        XCTAssertEqual(Set(expected.keys), Set(SourceKind.allCases))
        for (source, values) in expected {
            for (index, scheme) in [ColorScheme.light, .dark].enumerated() {
                var env = EnvironmentValues()
                env.colorScheme = scheme
                let rgb = Theme.toolColor(source).resolve(in: env)
                let parts = [rgb.red, rgb.green, rgb.blue].map { UInt32(($0 * 255).rounded()) }
                XCTAssertEqual(parts[0] << 16 | parts[1] << 8 | parts[2], values[index], source.label)
            }
        }
    }
}
