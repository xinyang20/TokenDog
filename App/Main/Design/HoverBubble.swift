import SwiftUI

struct HoverBubble<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        let corner = min(Theme.radius, 10)
        VStack(alignment: .leading, spacing: 5) { content() }
            .font(Theme.small).foregroundStyle(Theme.ink)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: corner))
            .overlay { RoundedRectangle(cornerRadius: corner).strokeBorder(Theme.border, lineWidth: 0.8) }
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .fixedSize()
    }
}

struct BubbleRow: View {
    let color: Color?
    let title: String
    let value: String
    var detail: String?
    var body: some View {
        HStack(spacing: 6) {
            if let color { Circle().fill(color).frame(width: 7, height: 7) }
            Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 210, alignment: .leading)
            Spacer(minLength: 12)
            Text(value).monospacedDigit().lineLimit(1).fixedSize()
            if let detail { Text(detail).monospacedDigit().foregroundStyle(Theme.muted).lineLimit(1).fixedSize().frame(minWidth: 40, alignment: .trailing) }
        }
    }
}

private struct BubblePlacement<Bubble: View>: ViewModifier {
    let anchor: CGRect?
    let bubble: () -> Bubble
    @State private var size = CGSize.zero
    private let gap: CGFloat = 8, overflow: CGFloat = 28

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if let anchor {
                GeometryReader { area in
                    let x = min(max(anchor.midX - size.width / 2, -overflow), area.size.width - size.width + overflow)
                    let above = anchor.minY - size.height - gap >= -overflow - 40
                    HoverBubble(content: bubble)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                        .opacity(size == .zero ? 0 : 1)
                        .offset(x: x, y: above ? anchor.minY - size.height - gap : anchor.maxY + gap)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func hoverBubble<Bubble: View>(at anchor: CGRect?, @ViewBuilder _ bubble: @escaping () -> Bubble) -> some View {
        modifier(BubblePlacement(anchor: anchor, bubble: bubble))
    }
}
