import SwiftUI

enum SettingsMetrics {
    static let switchSize = CGSize(width: 36, height: 21)
    static let rowInset: CGFloat = 16
}

struct ThemedSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { ThemedSwitch(configuration: configuration) }
}

private struct ThemedSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let on = configuration.isOn
        Button {
            withAnimation(reduceMotion ? nil : Theme.animation) { configuration.isOn.toggle() }
        } label: {
            Capsule().fill(on ? Theme.accent : Theme.muted.opacity(0.35))
                .overlay(alignment: on ? .trailing : .leading) { Circle().fill(Theme.surface).padding(2.5) }
                .frame(width: SettingsMetrics.switchSize.width, height: SettingsMetrics.switchSize.height)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.45)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

private struct SettingsRule: ViewModifier {
    @Environment(\.displayScale) private var scale
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            Rectangle().fill(Theme.border).frame(height: 1 / max(1, scale)).padding(.horizontal, SettingsMetrics.rowInset)
        }
    }
}

/// A bordered card of rows. Every row draws a rule along its top edge and the card hides the first one.
struct SettingsGroup<Content: View>: View {
    private let title: String?
    private let footer: String?
    private let content: Content
    @Environment(\.displayScale) private var scale
    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius)
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title).font(Theme.label.weight(.semibold)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.top, -1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface)
                .clipShape(shape)
                .overlay { shape.strokeBorder(Theme.border, lineWidth: 1 / max(1, scale)) }
            if let footer {
                Text(footer).font(Theme.small).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsLine<Label: View, Control: View>: View {
    private let label: Label
    private let control: Control
    init(@ViewBuilder label: () -> Label, @ViewBuilder control: () -> Control) {
        self.label = label()
        self.control = control()
    }
    var body: some View {
        HStack(spacing: 12) {
            label.frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, SettingsMetrics.rowInset).padding(.vertical, 10)
        .frame(minHeight: 46)
        .modifier(SettingsRule())
    }
}

struct SettingsRow<Control: View>: View {
    private let title: String
    private let detail: String?
    private let warning: Bool
    private let control: Control
    init(_ title: String, detail: String? = nil, warning: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.warning = warning
        self.control = control()
    }
    var body: some View {
        SettingsLine {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.body).foregroundStyle(Theme.ink)
                if let detail, !detail.isEmpty {
                    Text(detail).font(Theme.small).foregroundStyle(warning ? Theme.warning : Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } control: { control }
    }
}

struct SettingsToggle: View {
    private let title: String
    private let detail: String?
    private let warning: Bool
    @Binding private var isOn: Bool
    init(_ title: String, detail: String? = nil, warning: Bool = false, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self.warning = warning
        _isOn = isOn
    }
    var body: some View {
        SettingsRow(title, detail: detail, warning: warning) {
            Toggle(title, isOn: $isOn).toggleStyle(ThemedSwitchStyle())
        }
    }
}

struct SettingsBlock<Content: View>: View {
    private let title: String?
    private let content: Content
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(Theme.body).foregroundStyle(Theme.ink) }
            content
        }
        .padding(.horizontal, SettingsMetrics.rowInset).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsRule())
    }
}

private struct ThemedField: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        content.textFieldStyle(.plain).font(Theme.label).foregroundStyle(Theme.ink).focused($focused)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Theme.surface, in: shape)
            .overlay { shape.strokeBorder(focused ? Theme.accent : Theme.border, lineWidth: focused ? 1.3 : 1) }
    }
}

extension View {
    func themedField() -> some View { modifier(ThemedField()) }
}

/// A scrolling list inside a sheet, drawn like the ledger tables.
struct SheetList<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }.padding(.top, -1)
        }
        .background(Theme.surface).clipShape(shape)
        .overlay { shape.strokeBorder(Theme.border, lineWidth: 0.7).allowsHitTesting(false) }
    }
}

struct SheetListRow<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) { content }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SettingsRule())
    }
}

struct SheetScaffold<Content: View, Actions: View>: View {
    private let title: String
    private let subtitle: String
    private let content: Content
    private let actions: Actions
    init(title: String, subtitle: String = "", @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
        self.actions = actions()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Theme.sheetTitle).foregroundStyle(Theme.ink)
                if !subtitle.isEmpty {
                    Text(subtitle).font(Theme.label).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            content
            HStack(spacing: 8) { actions }
        }
        .font(Theme.body).foregroundStyle(Theme.ink)
        .padding(22)
        .background(Theme.background)
        .tint(Theme.accent).buttonStyle(DashboardButton())
    }
}
