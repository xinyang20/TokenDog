import AppKit
import SwiftUI
import TokenDogCore

struct SourceBrandMark: View {
    let source: SourceKind?
    var wordmark = ""
    var size: CGFloat = 22

    @MainActor private static var images: [SourceKind: NSImage] = [:]
    @MainActor private static var missing = Set<SourceKind>()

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
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) ?? Self.applicationOnDisk(bundle) else {
            Self.missing.insert(source)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        Self.images[source] = icon
        return icon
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
