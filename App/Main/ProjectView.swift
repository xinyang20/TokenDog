import SwiftUI
import TokenDogCore

struct ProjectList: View {
    @ObservedObject var store: DesktopStore
    var body: some View {
        let projects = store.report.projects.sorted {
            $0.value.tokens != $1.value.tokens ? $0.value.tokens > $1.value.tokens : $0.key < $1.key
        }
        if projects.isEmpty {
            Text("当前筛选没有匹配的项目").foregroundStyle(.secondary).padding()
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(projects, id: \.key) { project, totals in
                    Button {
                        store.selectedProject = project
                        store.page = .projects
                    } label: {
                        HStack {
                            Image(systemName: "folder").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((project as NSString).lastPathComponent).fontWeight(.medium)
                                if project.contains("/") { Text(project).font(.caption2).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Text(totals.tokenText + " token").monospacedDigit()
                            Text(totals.costText).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption)
                        }.padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
            }.padding(.horizontal, 6)
        }
    }
}

private struct SessionKey: Hashable {
    let source: SourceKind
    let id: String
}

struct ProjectView: View {
    @ObservedObject var store: DesktopStore
    @State private var session: SessionKey?
    @State private var editing = false
    @State private var alias = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("项目与会话").font(.largeTitle.bold())
                FilterBar(store: store)
                if let selected = store.selectedProject {
                    Button("所有项目") { store.selectedProject = nil; session = nil }
                    HStack {
                        Text(selected).font(.title3.bold()).textSelection(.enabled)
                        if selected != "未归属" {
                            Button("更改归属…") { alias = selected; editing = true }
                        }
                    }
                    let records = store.report.matched.filter { $0.project == selected }
                    if let session {
                        Button("返回会话列表") { self.session = nil }
                        Text("\(session.source.label) · \(session.id)").font(.headline).textSelection(.enabled)
                        let events = records.filter { $0.event.source == session.source && $0.event.sessionID == session.id }
                        let totals = events.reduce(into: Totals()) { $0.add($1) }
                        HStack {
                            MetricCard("用量", totals.tokenText, "\(events.count) 条事件")
                            MetricCard("输出速度", speedLabel(totals.speed, "tok/s"), "\(totals.speedSamples) 条有有效计时")
                            MetricCard("总消耗速度", speedLabel(totals.tpm, "TPM"), "按请求时长")
                        }
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(events) { item in EventRow(item: item) }
                        }
                    } else {
                        let groups = Dictionary(grouping: records) { SessionKey(source: $0.event.source, id: $0.event.sessionID) }
                        ForEach(groups.keys.sorted { $0.source.label + $0.id < $1.source.label + $1.id }, id: \.self) { key in
                            let totals = (groups[key] ?? []).reduce(into: Totals()) { $0.add($1) }
                            Button {
                                session = key
                            } label: {
                                HStack {
                                    Image(systemName: "bubble.left")
                                    Text(key.source.label)
                                    if key.source == .cursor, store.overview.botSessions.contains(key.id) {
                                        Text("Grok Bot").font(.caption).foregroundStyle(.green)
                                    }
                                    Text(key.id).lineLimit(1).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(totals.tokenText + " token").monospacedDigit()
                                    Image(systemName: "chevron.right").font(.caption)
                                }.padding(.vertical, 6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                        if groups.isEmpty { Text("当前范围没有会话").foregroundStyle(.secondary) }
                    }
                } else { ProjectList(store: store) }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: store.selectedProject) { _, _ in session = nil }
        .navigationTitle("项目与会话")
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 14) {
                Text("更改项目归属").font(.title2.bold())
                Text("输入新的显示名，或输入已有项目名来合并统计。原始路径仍保留在用量事件里。")
                TextField("项目名", text: $alias)
                HStack {
                    Button("取消") { editing = false }
                    Button("恢复原始归属") { apply(nil) }
                    Spacer()
                    Button("保存") { apply(alias) }.keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 420)
        }
    }

    private func apply(_ name: String?) {
        guard let project = store.selectedProject else { return }
        editing = false
        Task { await store.renameProject(project, to: name) }
    }
}

private struct EventRow: View {
    let item: Entry
    var body: some View {
        let event = item.event
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(event.model ?? "模型未知").font(.headline)
                    Text(event.billingChannelLabel).foregroundStyle(.secondary)
                    Spacer()
                    Text(event.timestamp?.formatted() ?? "时间未知").font(.caption)
                }
                Text("未缓存输入 \(count(event.input))　输出 \(count(event.output))　缓存读 \(count(event.cacheRead))　缓存写 \(count(event.cacheWrite))　推理 \(count(event.reasoning))")
                Text("总量 \(count(event.total))　端到端耗时 \(event.durationMS.map { "\($0.formatted()) ms" } ?? "—")　首 token \(event.firstTokenMS.map { "\($0.formatted()) ms" } ?? "—")　来源速度 \(speedLabel(event.reportedSpeed, "tok/s"))")
                Text("来源 \(event.source.label) · \(event.id)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                Text("原始 provider · \(event.provider ?? "未记录")").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                if let cost = item.estimate {
                    Text("API 等价值 \(cost.amount.formatted(.number.precision(.fractionLength(2...7)))) \(cost.currency)")
                    Text("每百万 token · 未缓存输入 \(cost.inputPerMillion.formatted()) · 输出 \(cost.outputPerMillion.formatted()) · 缓存读 \(cost.cacheReadPerMillion?.formatted() ?? "未知") · 缓存写 \(cost.cacheWritePerMillion?.formatted() ?? "未知")")
                        .font(.caption)
                    Link("参考价目 · \(cost.effectiveFrom.formatted(date: .numeric, time: .omitted)) 起", destination: cost.sourceURL)
                        .font(.caption)
                } else {
                    Text("缺少适用价目或完整计量字段，无法估算。").font(.caption).foregroundStyle(.secondary)
                }
                if let project = event.project {
                    Text("原始项目 \(project)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private func count(_ number: Int?) -> String { number?.formatted() ?? "—" }
}
