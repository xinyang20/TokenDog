import SwiftUI

enum SelectorGlassMode: String, CaseIterable {
    case system, custom, off
    var title: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .custom: String(localized: "应用内设置")
        case .off: String(localized: "关闭")
        }
    }
}

struct GlassSelectorSurface: ViewModifier {
    @AppStorage("selectorGlassMode", store: DemoMode.defaults) private var mode = SelectorGlassMode.system
    @AppStorage("selectorTransparency", store: DemoMode.defaults) private var transparency = 0.65
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        let capsule = Capsule()
        if reduceTransparency || mode == .off {
            content.background(Theme.layer, in: capsule)
                .overlay { capsule.strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false) }
        } else if #available(macOS 26, *) {
            if mode == .system { content.glassEffect(.regular, in: capsule) }
            else {
                content.background(Theme.surface.opacity(1 - min(1,max(0,transparency))), in: capsule)
                    .glassEffect(.clear, in: capsule)
            }
        } else {
            content.background(Theme.surface.opacity(mode == .custom ? 1 - min(1,max(0,transparency)) : 0), in: capsule)
                .background(.regularMaterial, in: capsule)
        }
    }
}

private struct SelectorHighlight: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct SelectorTrack: ViewModifier {
    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(SelectorHighlight.self) { selected in
            GeometryReader { geometry in
                if let selected {
                    let bounds = geometry[selected]
                    Capsule().fill(Theme.surface).frame(width: bounds.width, height: bounds.height)
                        .position(x: bounds.midX, y: bounds.midY)
                }
            }.allowsHitTesting(false)
        }.modifier(GlassSelectorSurface())
    }
}

struct SelectorItem: View {
    let title: String
    let active: Bool
    var widthTitle: String? = nil
    let select: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { select() }
        } label: {
            Text(widthTitle ?? title).hidden().overlay { Text(title).fixedSize() }
                .padding(.horizontal, 10).frame(height: 25)
                .foregroundStyle(active ? Theme.accent : Theme.muted)
                .anchorPreference(key: SelectorHighlight.self, value: .bounds) { active ? $0 : nil }
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : [])
    }
}
