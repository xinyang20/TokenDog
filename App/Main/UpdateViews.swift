import SwiftUI
import TokenDogCore

private struct UpdateNotes: View {
    let notes: [AppUpdate.Notes]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(notes) { release in
                    VStack(alignment: .leading, spacing: 6) {
                        if notes.count > 1 { Text(verbatim: release.version.description).font(Theme.label.weight(.semibold)).foregroundStyle(Theme.muted) }
                        ForEach(Array(release.lines(for: AppLanguage.current).enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle().fill(Theme.accent).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                                Text(verbatim: line).font(Theme.body).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 230).fixedSize(horizontal: false, vertical: true)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay { RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.border, lineWidth: 1) }
    }
}

private struct UpdateBody: View {
    @ObservedObject var center: UpdateCenter
    let title: String
    let summary: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.title).foregroundStyle(Theme.ink)
            Text(summary).font(Theme.label).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        if !center.notes.isEmpty { UpdateNotes(notes: center.notes) }
        Text("下载后退出 TokenDog，把新版拖进「应用程序」替换旧版，用量数据和设置会保留。首次打开如被拦截，到「系统设置 → 隐私与安全性」点「仍要打开」。钥匙串可能会再次请求授权。")
            .font(Theme.small).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
}

struct UpdateSheet: View {
    @ObservedObject var center: UpdateCenter
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let update = center.available {
                UpdateBody(center: center, title: String(localized: "有新版本 \(update.version.description)"),
                           summary: String(localized: "当前版本 \(center.current.description)。关闭后可在侧栏、菜单栏面板或「设置 → 通用」中继续更新。"))
            }
            HStack {
                Button("在 GitHub 查看") { center.openReleases() }.buttonStyle(DashboardButton())
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(DashboardButton()).keyboardShortcut(.cancelAction)
                Button("下载新版本") { center.download(); dismiss() }.buttonStyle(DashboardButton(prominent: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 480).background(Theme.background).tint(Theme.accent)
        .onAppear { center.markOffered() }
    }
}

/// Replaces the whole app while the installed version is older than the oldest supported one.
struct RequiredUpdateView: View {
    @ObservedObject var center: UpdateCenter = .shared
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let update = center.available {
                UpdateBody(center: center, title: String(localized: "需要更新 TokenDog"),
                           summary: String(localized: "当前版本 \(center.current.description) 已停止使用，请更新到 \(update.version.description)。已有数据保留在本机。"))
            }
            if let problem = center.problem { Text(problem).font(Theme.label).foregroundStyle(Theme.warning) }
            HStack {
                Button("下载新版本") { center.download() }.buttonStyle(DashboardButton(prominent: true))
                Button(center.checking ? String(localized: "正在检查…") : String(localized: "重新检查")) { Task { await center.check(manual: true) } }
                    .buttonStyle(DashboardButton()).disabled(center.checking)
                Button("打开数据目录") { center.openDataFolder() }.buttonStyle(DashboardButton())
                Spacer(minLength: 0)
                Button("退出") { NSApp.terminate(nil) }.buttonStyle(DashboardButton())
            }
        }
        .padding(28).frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background).tint(Theme.accent)
    }
}

/// The entry that stays after an optional update is dismissed.
struct UpdateEntry: View {
    @ObservedObject var center: UpdateCenter = .shared
    let action: () -> Void
    var body: some View {
        if let update = center.available {
            Button(action: action) {
                Label(String(localized: "新版本 \(update.version.description)"), systemImage: "arrow.down.circle.fill")
                    .foregroundStyle(Theme.accent).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(DashboardButton()).accessibilityIdentifier("update.entry")
        }
    }
}

struct UpdateSettings: View {
    @ObservedObject var center: UpdateCenter = .shared
    @State private var showsDetails = false
    private var detail: String {
        if center.checking { return String(localized: "正在检查…") }
        if let problem = center.problem { return problem }
        if let update = center.update {
            switch center.status {
            case .optional, .required: return String(localized: "有新版本 \(update.version.description)")
            case .unsupported: return String(localized: "新版本 \(update.version.description) 需要更高版本的 macOS，当前版本可继续使用。")
            case .current: break
            }
        }
        guard let checked = center.checkedAt else { return String(localized: "尚未检查更新") }
        return String(localized: "已是最新版本") + " · " + checked.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale))
    }
    var body: some View {
        SettingsGroup(String(localized: "更新")) {
            SettingsRow(String(localized: "当前版本 \(center.current.description)"), detail: detail, warning: center.problem != nil) {
                if center.problem != nil { Button("在 GitHub 查看") { center.openReleases() } }
                if center.available != nil { Button("查看更新") { center.showsDetails = false; showsDetails = true } }
                Button("检查更新") { Task { await center.check(manual: true) } }.disabled(center.checking || DemoMode.isEnabled)
            }
            SettingsToggle(String(localized: "自动检查更新"),
                           detail: String(localized: "启动后和之后每 24 小时从 GitHub 读取版本信息，不发送使用数据。"), isOn: $center.automatic)
        }
        .sheet(isPresented: $showsDetails) { UpdateSheet(center: center) }
    }
}
