import AppKit

/// Anthropic mark from Simple Icons (CC0-1.0, `icons/anthropic.svg`, 24×24 view box).
/// The mark is a trademark of Anthropic; it identifies the Claude Code source only.
enum AnthropicMark {
    private static let outlines: [[CGPoint]] = [
        [.init(x: 17.3041, y: 3.541), .init(x: 13.6323, y: 3.541), .init(x: 20.3283, y: 20.459), .init(x: 24, y: 20.459)],
        [.init(x: 6.6959, y: 3.541), .init(x: 0, y: 20.459), .init(x: 3.7442, y: 20.459), .init(x: 5.1135, y: 16.9063),
         .init(x: 12.1187, y: 16.9063), .init(x: 13.488, y: 20.4591), .init(x: 17.2322, y: 20.4591), .init(x: 10.5363, y: 3.5409)],
        [.init(x: 6.3247, y: 13.7642), .init(x: 8.6161, y: 7.8186), .init(x: 10.9075, y: 13.7642)],
    ]

    /// Anthropic's ivory and near-black brand tones, independent of the app theme.
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: true) { bounds in
            NSColor(srgbRed: 0xF0 / 255, green: 0xEE / 255, blue: 0xE6 / 255, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
            let scale = bounds.width * 0.62 / 24
            let origin = CGPoint(x: (bounds.width - 24 * scale) / 2, y: (bounds.height - 24 * scale) / 2)
            let path = NSBezierPath()
            path.windingRule = .evenOdd
            for outline in outlines {
                for (index, point) in outline.enumerated() {
                    let mapped = CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
                    if index == 0 { path.move(to: mapped) } else { path.line(to: mapped) }
                }
                path.close()
            }
            NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x13 / 255, alpha: 1).setFill()
            path.fill()
            return true
        }
        image.accessibilityDescription = "Anthropic"
        return image
    }()
}
