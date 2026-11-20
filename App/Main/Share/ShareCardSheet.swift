import SwiftUI
import TokenDogCore

extension DesktopStore {
    func shareCardData(now: Date = .now) -> ShareCardData? {
        guard let dashboard = query.dashboard, query.phase == .ready else { return nil }
        return ShareCardBuilder.make(dashboard: dashboard, filter: filter, daily: query.daily,
                                     earliest: shareEarliest, projectName: shareProjectName, now: now)
    }

    func loadShareCardData(now: Date = .now) async -> ShareCardData? {
        guard let dashboard = query.dashboard, query.phase == .ready else { return nil }
        let (filter, daily, earliest, project) = (self.filter, query.daily, shareEarliest, shareProjectName)
        var toolModels: [String: [LedgerGroup]] = [:]
        var outcomes: LedgerOutcomeCounts?
        if let service = queryService {
            let base = filter.ledger(now: now)
            let ranked = ShareRankBasis.allCases.map { basis in
                ShareCardBuilder.rank(dashboard.sources, total: dashboard.totals, by: basis, name: { $0.key }).items.map(\.id)
            }
            for key in Set(ranked.joined()) {
                guard let source = SourceKind(rawValue: key) else { continue }
                var scoped = base
                scoped.source = source
                toolModels[key] = try? await service.groups(.model, filter: scoped)
            }
            outcomes = try? await service.outcomes(base)
        }
        return ShareCardBuilder.make(dashboard: dashboard, filter: filter, daily: daily, earliest: earliest, projectName: project,
                                     toolModels: toolModels, outcomes: outcomes, now: now)
    }

    private var shareEarliest: Date? {
        filter.source.map { $0.toolSources.compactMap { sourceStats[$0]?.first }.min() } ?? sourceStats.values.compactMap(\.first).min()
    }
    private var shareProjectName: String? {
        filter.project.flatMap { key in query.choices[.project]?.first { $0.key == key }?.displayName }
    }
}

struct ShareCardSheet: View {
    @ObservedObject var store: DesktopStore
    @Environment(\.dismiss) private var dismiss
    @State private var data: ShareCardData?
    @State private var loading = true
    @State private var options = ShareCardOptions.load(from: DemoMode.defaults)
    @State private var status: (text: String, ok: Bool)?
    private let previewWidth: CGFloat = 420

    var body: some View {
        HStack(spacing: 0) {
            preview.frame(width: previewWidth + 48).frame(maxHeight: .infinity).background(Theme.layer)
            Divider()
            controls.frame(width: 330)
        }
        .frame(height: 700)
        .background(Theme.surface)
        .tint(Theme.accent)
        .task {
            guard data == nil else { return }
            data = await store.loadShareCardData()
            loading = false
        }
        .onChange(of: options) { _, value in value.save(to: DemoMode.defaults) }
    }

    @ViewBuilder private var preview: some View {
        if let data {
            let size = options.size.points
            let scale = min(previewWidth / size.width, 640 / size.height)
            ShareCardView(data: data, options: options)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: previewWidth, height: size.height * scale, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "分享卡片预览"))
                .accessibilityIdentifier("share.preview")
        } else if loading {
            ProgressView(String(localized: "正在整理")).controlSize(.small)
        } else {
            Text("当前时段没有可分享的用量").font(Theme.label).foregroundStyle(Theme.muted)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("分享卡片").font(Theme.heading).foregroundStyle(Theme.ink)
                if let data {
                    Text("数据截至 \(data.generatedText) · 按当前时段与筛选").font(Theme.small).foregroundStyle(Theme.muted)
                }
            }
            labeled(String(localized: "风格")) {
                choices(ShareCardStyle.allCases, selection: $options.style, columns: 3) { $0.title }
            }
            labeled(String(localized: "尺寸")) {
                choices(ShareCardSize.allCases, selection: $options.size) { $0.title }
            }
            HStack {
                Text("排名依据").font(Theme.small.weight(.semibold)).foregroundStyle(Theme.muted)
                Spacer()
                SegmentStrip(options: ShareRankBasis.allCases, value: $options.rankBasis) { $0.title }
            }
            labeled(String(localized: "强调色")) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 7), alignment: .leading, spacing: 6) {
                    ForEach(ShareAccent.allCases, id: \.self) { accent in swatch(accent) }
                }
            }
            labeled(String(localized: "显示名称")) {
                TextField("可选，例如你的昵称", text: $options.name).textFieldStyle(.roundedBorder)
            }
            labeled(String(localized: "显示内容")) {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 5) {
                    Toggle("API 等价值", isOn: $options.showsCost)
                    Toggle("主要模型", isOn: $options.showsModels)
                    Toggle("主要工具", isOn: $options.showsTools)
                    Toggle("工具附主要模型", isOn: $options.showsToolModels)
                    Toggle("主要项目", isOn: $options.showsProjects)
                    Toggle("用量走势", isOn: $options.showsTrend)
                    Toggle("更多统计", isOn: $options.showsMoreStats)
                    Toggle("洞察", isOn: $options.showsInsight)
                }.toggleStyle(.checkbox).font(Theme.label)
            }
            if options.size == .square {
                Text("方形尺寸不显示主要项目").font(Theme.small).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            if let status {
                Label(status.text, systemImage: status.ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(Theme.small).foregroundStyle(status.ok ? Theme.good : Theme.danger)
            }
            HStack(spacing: 8) {
                Button { copy() } label: { Label("拷贝图片", systemImage: "doc.on.doc") }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("share.copy")
                Button { save() } label: { Label("存储为 PNG…", systemImage: "square.and.arrow.down") }
                    .accessibilityIdentifier("share.save")
            }.disabled(data == nil)
            HStack {
                if let data {
                    ShareLink(item: ShareCardImage(data: data, options: options),
                              preview: SharePreview(data.fileName, image: Image(nsImage: TokenDogMark.image))) {
                        Label("分享…", systemImage: "square.and.arrow.up")
                    }.accessibilityIdentifier("share.system")
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20)
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.small.weight(.semibold)).foregroundStyle(Theme.muted)
            content()
        }
    }

    private func choices<Value: Hashable>(_ values: [Value], selection: Binding<Value>, columns: Int = 2, title: @escaping (Value) -> String) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(values, id: \.self) { value in
                let active = selection.wrappedValue == value
                Button { selection.wrappedValue = value } label: {
                    Text(title(value)).font(Theme.label.weight(active ? .semibold : .regular)).lineLimit(1)
                        .frame(maxWidth: .infinity).frame(height: 27)
                        .foregroundStyle(active ? Theme.accent : Theme.ink)
                        .background(active ? Theme.selection : Theme.layer, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private func swatch(_ accent: ShareAccent) -> some View {
        let color = SharePalette.color(SharePalette(style: options.style, accent: accent).accent)
        let selected = options.accent == accent
        return Button { options.accent = accent } label: {
            ZStack {
                Circle().fill(color).frame(width: 22, height: 22)
                if accent == .style { Image(systemName: "sparkle").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) }
            }
            .padding(3)
            .overlay { Circle().strokeBorder(selected ? Theme.ink : .clear, lineWidth: 2) }
            .contentShape(Circle())
        }
        .buttonStyle(.plain).help(accent.title).accessibilityLabel(accent.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func copy() {
        guard let data else { return }
        do {
            try ShareCardExport.copy(data, options: options)
            status = (String(localized: "已拷贝到剪贴板"), true)
        } catch {
            status = (String(localized: "无法生成图片"), false)
        }
    }

    private func save() {
        guard let data else { return }
        do {
            if try ShareCardExport.save(data, options: options) { status = (String(localized: "已存储 PNG"), true) }
        } catch {
            status = (String(localized: "无法存储图片"), false)
        }
    }
}
