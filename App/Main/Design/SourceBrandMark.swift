import AppKit
import SwiftUI
import TokenDogCore

struct SourceBrandMark: View {
    let source: SourceKind?
    var wordmark = ""
    var size: CGFloat = 22

    @MainActor private static var images: [SourceKind: NSImage] = [:]
    @MainActor private static var missing = Set<SourceKind>()
    @MainActor static let geminiImage = applicationIcon("com.google.GeminiMacOS") ?? Bundle.main.image(forResource: "GeminiMark")

    @MainActor static func installedImage(for source: SourceKind) -> NSImage? {
        if source == .claude { return AnthropicMark.image }
        if let cached = Self.images[source] { return cached }
        if Self.missing.contains(source) { return nil }
        let bundle: String = switch source {
        case .codex: "com.openai.codex"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .droid: "com.electron.factory"
        case .devinCLI, .devinDesktop: "com.exafunction.windsurf"
        case .openCode: "ai.opencode.desktop"
        case .zcode: "dev.zcode.app"
        case .dsh: "com.deepseek.dsh"
        case .antigravity: "com.google.antigravity"
        case .claude: ""
        }
        let bundled: String? = switch source {
        case .antigravity: "AntigravityMark"
        case .cursor: "CursorMark"
        case .devinCLI, .devinDesktop: "WindsurfMark"
        case .openCode: "OpenCodeMark"
        case .zcode: "ZaiMark"
        case .dsh: "DeepSeekMark"
        case .codex, .droid, .claude: nil
        }
        guard let icon = applicationIcon(bundle) ?? bundled.flatMap(Bundle.main.image(forResource:)) else {
            Self.missing.insert(source)
            return nil
        }
        Self.images[source] = icon
        return icon
    }

    /// The icon of an installed client, or the copy saved the last time it was installed.
    @MainActor private static func applicationIcon(_ bundle: String) -> NSImage? {
        let saved = iconFolder?.appending(path: bundle + ".png")
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) ?? applicationOnDisk(bundle) else {
            return saved.flatMap(NSImage.init(contentsOf:))
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        if let saved { save(icon, to: saved) }
        return icon
    }

    private static var iconFolder: URL? {
        DemoMode.isEnabled || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ? nil
            : URL.applicationSupportDirectory.appending(path: "TokenDog/Icons")
    }

    @MainActor private static func save(_ icon: NSImage, to file: URL) {
        let side = 128
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]), (try? Data(contentsOf: file)) != data else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private static func applicationOnDisk(_ bundle: String) -> URL? {
        let folders = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")]
        return folders.lazy.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .first { $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == bundle }
    }

    var body: some View {
        Group {
            if let source, let icon = Self.installedImage(for: source) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Text(wordmark.isEmpty ? String((source?.label ?? "").prefix(3)) : wordmark)
                    .font(.system(size: size * 0.41, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.6).lineLimit(1).foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.layer, in: RoundedRectangle(cornerRadius: size * 0.22))
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
