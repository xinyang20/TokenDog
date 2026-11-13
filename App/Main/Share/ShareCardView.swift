import SwiftUI

struct ShareCardView: View {
    let data: ShareCardData
    let options: ShareCardOptions
    var body: some View {
        let card = ShareCardContext(data: data, options: options)
        let size = options.size.points
        Group {
            switch options.style {
            case .broadsheet: BroadsheetShareCard(card: card)
            case .neon: NeonShareCard(card: card)
            case .terminal: TerminalShareCard(card: card)
            case .minimal: MinimalShareCard(card: card)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, options.palette.dark ? .dark : .light)
        .environment(\.locale, AppLanguage.locale)
    }
}

struct ShareCardContext {
    let data: ShareCardData
    let options: ShareCardOptions
    var palette: SharePalette { options.palette }
    var portrait: Bool { options.size == .portrait }
    var models: ShareRankGroup? { options.showsModels && !data.models.isEmpty ? data.models : nil }
    var tools: ShareRankGroup? { options.showsTools && !data.tools.isEmpty ? data.tools : nil }
    var projects: ShareRankGroup? { portrait && options.showsProjects && !data.projects.isEmpty ? data.projects : nil }
    var trend: [Double]? { options.showsTrend && !data.trend.isEmpty ? data.trend : nil }
    var composition: [ShareSlice]? { !data.composition.isEmpty ? data.composition : nil }
    var insight: String? { options.showsInsight && !data.insight.isEmpty ? data.insight : nil }
    var cost: String? { options.showsCost ? data.cost ?? "—" : nil }
    var filterLine: String? { data.filterLine(showsProjects: options.showsProjects) }
    var footnote: String? {
        options.showsCost ? ([String(localized: "按公开 API 价格估算，非实际账单")] + data.costNotes).joined(separator: " · ") : nil
    }
    var brand: String { String(localized: "由 TokenDog 在本机生成 · \(data.generatedText)") }
    var statsLine: String {
        var parts = [String(localized: "会话 \(data.sessions)"), String(localized: "请求 \(data.requests)")]
        if let days = data.activeDaysText { parts.append(String(localized: "活跃 \(days)")) }
        return parts.joined(separator: " · ")
    }
    func rankLine(_ group: ShareRankGroup, from index: Int = 0) -> String {
        group.items.dropFirst(index).map { "\($0.name) \(SharePercent.text($0.share))" }.joined(separator: " · ")
    }
    func otherTitle(_ group: ShareRankGroup) -> String {
        String(localized: "其他 \(group.otherCount.formatted(.number.locale(AppLanguage.locale))) 项")
    }
}

struct ShareMark: View {
    var body: some View {
        Image(nsImage: TokenDogMark.image).renderingMode(.template).resizable().scaledToFit()
    }
}

struct ShareBars: View {
    let values: [Double]
    let color: Color
    let empty: Color
    var spacing: CGFloat = 4
    var radius: CGFloat = 2
    var body: some View {
        GeometryReader { box in
            HStack(alignment: .bottom, spacing: values.count > 40 ? spacing / 2 : spacing) {
                ForEach(values.indices, id: \.self) { index in
                    let value = values[index]
                    RoundedRectangle(cornerRadius: radius).fill(value > 0 ? color : empty)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, box.size.height * value))
                }
            }.frame(width: box.size.width, height: box.size.height, alignment: .bottom)
        }
    }
}

struct ShareSegments: View {
    let slices: [ShareSlice]
    let colors: [Color]
    var body: some View {
        GeometryReader { box in
            HStack(spacing: 0) {
                ForEach(slices.indices, id: \.self) { index in
                    colors[index % colors.count].frame(width: box.size.width * slices[index].share)
                }
            }
        }.clipShape(Capsule())
    }
}

struct ShareMeter: View {
    let share: Double
    let color: Color
    let track: Color
    var body: some View {
        GeometryReader { box in
            Capsule().fill(track).overlay(alignment: .leading) {
                Capsule().fill(color).frame(width: max(4, box.size.width * min(1, share)))
            }
        }
    }
}

private struct BroadsheetShareCard: View {
    let card: ShareCardContext
    private var p: SharePalette { card.palette }
    private func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        let font = Font.system(size: size, weight: .regular, design: .serif)
        return italic ? font.italic() : font
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Circle().fill(p.accentColor).frame(width: 14, height: 14)
                Text(verbatim: "TOKENDOG").font(.system(size: 22, weight: .semibold)).tracking(5)
                Spacer()
                Text(card.data.periodTitle).font(.system(size: 22, weight: .medium)).tracking(2).foregroundStyle(p.mutedColor)
            }.padding(.bottom, 16)
            Rectangle().fill(p.inkColor).frame(height: 2)
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("统计时段").font(.system(size: 18, weight: .medium)).tracking(2).foregroundStyle(p.mutedColor)
                    Text(card.data.periodRange).font(serif(card.portrait ? 40 : 34, italic: true)).lineLimit(1).minimumScaleFactor(0.6)
                }
                Spacer(minLength: 24)
                if let name = card.options.displayName {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text("分享者").font(.system(size: 18, weight: .medium)).tracking(2).foregroundStyle(p.mutedColor)
                        Text(name).font(serif(card.portrait ? 40 : 34, italic: true)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
            }.padding(.top, 22)
            Text("总 Token").font(.system(size: 20, weight: .semibold)).tracking(4).foregroundStyle(p.accentColor)
                .padding(.top, card.portrait ? 40 : 26)
            Text(card.data.tokensShort).font(serif(card.portrait ? 176 : 150)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.45).padding(.top, 2)
            Text(verbatim: card.data.tokensExact + " token").font(.system(size: 22)).monospacedDigit().foregroundStyle(p.mutedColor)
            if let insight = card.insight {
                Text(verbatim: "“" + insight + "”").font(serif(card.portrait ? 36 : 32, italic: true))
                    .lineLimit(2).minimumScaleFactor(0.7).padding(.top, 18)
            }
            Rectangle().fill(p.accentColor).frame(height: 2).padding(.top, 20)
            HStack(alignment: .firstTextBaseline) {
                if let cost = card.cost {
                    Text("API 等价值 · \(cost)").font(.system(size: 26, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    Spacer(minLength: 16)
                    Text("已定价 \(card.data.coverage)").font(.system(size: 20)).foregroundStyle(p.mutedColor)
                } else {
                    Text(card.statsLine).font(.system(size: 22, weight: .medium)).lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                }
            }.padding(.top, 14)
            if let trend = card.trend {
                HStack {
                    Text("用量走势").font(.system(size: 18, weight: .semibold)).tracking(3)
                    Spacer()
                    Text(card.data.trendCaption).font(.system(size: 18)).foregroundStyle(p.mutedColor)
                }.padding(.top, 34)
                ShareBars(values: trend, color: p.accentColor, empty: p.ruleColor.opacity(0.5)).frame(height: 104).padding(.top, 12)
            }
            HStack(alignment: .top, spacing: 48) {
                if let models = card.models { roster(String(localized: "主要模型"), models) }
                if let tools = card.tools { roster(String(localized: "主要工具"), tools) }
            }.padding(.top, card.portrait ? 34 : 24)
            if let projects = card.projects {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("主要项目").font(.system(size: 18, weight: .semibold)).tracking(3)
                    Text(card.rankLine(projects)).font(serif(26)).lineLimit(1).minimumScaleFactor(0.8)
                }.padding(.top, 24)
            }
            Spacer(minLength: 12)
            if let filter = card.filterLine {
                Text(filter).font(.system(size: 18)).foregroundStyle(p.mutedColor).lineLimit(1).padding(.bottom, 8)
            }
            Rectangle().fill(p.ruleColor).frame(height: 1)
            HStack(alignment: .firstTextBaseline) {
                Text(card.cost == nil ? card.brand : card.statsLine).lineLimit(1)
                Spacer(minLength: 12)
                if card.cost != nil { Text(card.brand).lineLimit(1) }
            }.font(.system(size: 17)).foregroundStyle(p.mutedColor).minimumScaleFactor(0.7).padding(.top, 12)
            if let note = card.footnote {
                Text(note).font(.system(size: 15)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.7).padding(.top, 6)
            }
        }
        .foregroundStyle(p.inkColor)
        .padding(.horizontal, 72).padding(.vertical, card.portrait ? 64 : 56)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(p.backgroundColor)
    }

    private func roster(_ title: String, _ group: ShareRankGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 18, weight: .semibold)).tracking(3).padding(.bottom, 10)
            Rectangle().fill(p.inkColor).frame(height: 1)
            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                row(String(format: "%02d", index + 1), item.name, item.share)
            }
            if card.portrait && group.otherCount > 0 { row("··", card.otherTitle(group), group.otherShare) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ number: String, _ name: String, _ share: Double) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(verbatim: number).font(serif(28, italic: true)).foregroundStyle(p.accentColor).frame(width: 40, alignment: .leading)
                Text(name).font(serif(27)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(SharePercent.text(share)).font(.system(size: 20)).monospacedDigit().foregroundStyle(p.mutedColor)
            }.padding(.vertical, 11)
            Rectangle().fill(p.ruleColor).frame(height: 1)
        }
    }
}

private struct NeonShareCard: View {
    let card: ShareCardContext
    private var p: SharePalette { card.palette }
    private static let glow: UInt32 = 0x3B82F6
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 18) {
                ShareMark().foregroundStyle(p.inkColor).padding(18).frame(width: 76, height: 76)
                    .background(p.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 20))
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "TokenDog").font(.system(size: 22, weight: .medium)).foregroundStyle(p.mutedColor)
                    Text("用量报告").font(.system(size: 40, weight: .bold))
                }
                Spacer(minLength: 16)
                VStack(alignment: .trailing, spacing: 4) {
                    if let name = card.options.displayName { Text(name).font(.system(size: 28, weight: .bold)).lineLimit(1).frame(maxWidth: 420, alignment: .trailing) }
                    Text(card.data.periodTitle).font(.system(size: 22, weight: .semibold)).foregroundStyle(p.accentColor)
                    Text(card.data.periodRange).font(.system(size: 18)).foregroundStyle(p.mutedColor).lineLimit(1)
                }
            }.padding(.bottom, card.portrait ? 18 : 6)
            VStack(alignment: .leading, spacing: 6) {
                Text("总 Token").font(.system(size: 22, weight: .medium)).foregroundStyle(p.mutedColor)
                Text(card.data.tokensShort).font(.system(size: card.portrait ? 128 : 112, weight: .bold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                Text(verbatim: card.data.tokensExact + " token").font(.system(size: 22)).monospacedDigit().foregroundStyle(p.mutedColor)
                if let trend = card.trend {
                    ShareBars(values: trend, color: p.accentColor, empty: p.inkColor.opacity(0.08), spacing: 5, radius: 3)
                        .frame(height: 118).padding(.top, 18)
                }
            }.padding(32).frame(maxWidth: .infinity, alignment: .leading).modifier(Glass(p: p, radius: 28))
            HStack(spacing: 18) {
                if let cost = card.cost {
                    stat(cost, String(localized: "API 等价值"), detail: String(localized: "已定价 \(card.data.coverage)"))
                } else {
                    stat(card.data.sessions, String(localized: "会话"), detail: String(localized: "请求 \(card.data.requests)"))
                }
                stat(card.data.cacheHitRate, String(localized: "缓存命中率"), detail: card.cost == nil ? card.data.activeDaysText.map { String(localized: "活跃 \($0)") } ?? " " : card.statsLine)
            }
            if let models = card.models { fact("cpu", String(localized: "主要模型"), models) }
            if let tools = card.tools { fact("terminal", String(localized: "主要工具"), tools) }
            if let projects = card.projects { fact("folder", String(localized: "主要项目"), projects) }
            if let insight = card.insight {
                Label { Text(insight).lineLimit(2).minimumScaleFactor(0.7) } icon: { Image(systemName: "sparkles") }
                    .font(.system(size: 28, weight: .semibold)).foregroundStyle(p.accentColor).padding(.top, 4)
            }
            Spacer(minLength: 0)
            if let filter = card.filterLine { Text(filter).font(.system(size: 18)).foregroundStyle(p.mutedColor).lineLimit(1) }
            HStack(spacing: 10) {
                ShareMark().foregroundStyle(p.accentColor).frame(width: 26, height: 26)
                Text(card.brand).font(.system(size: 18, weight: .medium)).foregroundStyle(p.mutedColor).lineLimit(1)
                Spacer(minLength: 0)
            }
            if let note = card.footnote {
                Text(note).font(.system(size: 15)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.7).padding(.top, -10)
            }
        }
        .foregroundStyle(p.inkColor)
        .padding(card.portrait ? 56 : 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                LinearGradient(colors: [p.backgroundColor, p.backgroundEndColor], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [p.accentColor.opacity(0.32), .clear], center: .topTrailing, startRadius: 0, endRadius: 760)
                RadialGradient(colors: [SharePalette.color(Self.glow, 0.16), .clear], center: .bottomLeading, startRadius: 0, endRadius: 700)
            }
        }
    }

    private func stat(_ value: String, _ label: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Text(value).font(.system(size: 50, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)
            Text(label).font(.system(size: 22)).foregroundStyle(p.mutedColor)
            Text(detail).font(.system(size: 17)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.7)
        }.padding(.vertical, 24).padding(.horizontal, 18).frame(maxWidth: .infinity).modifier(Glass(p: p, radius: 24))
    }

    private func fact(_ icon: String, _ title: String, _ group: ShareRankGroup) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon).font(.system(size: 24, weight: .semibold)).foregroundStyle(p.accentColor).frame(width: 32)
            Text(title).font(.system(size: 22)).foregroundStyle(p.mutedColor)
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 4) {
                if let top = group.items.first {
                    Text(verbatim: top.name + "  " + SharePercent.text(top.share)).font(.system(size: 27, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                }
                if group.items.count > 1 {
                    Text(card.rankLine(group, from: 1)).font(.system(size: 17)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.6)
                }
            }
        }.padding(.vertical, 16).padding(.horizontal, 24).modifier(Glass(p: p, radius: 22))
    }

    private struct Glass: ViewModifier {
        let p: SharePalette
        let radius: CGFloat
        func body(content: Content) -> some View {
            content.background(p.inkColor.opacity(0.06), in: RoundedRectangle(cornerRadius: radius))
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(p.inkColor.opacity(0.1), lineWidth: 1.5) }
        }
    }
}

private struct TerminalShareCard: View {
    let card: ShareCardContext
    private var p: SharePalette { card.palette }
    private func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
    private var rows: Int { card.projects == nil ? 3 : 2 }
    var body: some View {
        VStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    HStack(spacing: 10) {
                        ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { Circle().fill(SharePalette.color($0)).frame(width: 16, height: 16) }
                        Spacer()
                    }
                    Text(verbatim: "tokendog — report").font(mono(18)).foregroundStyle(p.mutedColor)
                }.padding(.horizontal, 24).frame(height: 54)
                Rectangle().fill(p.ruleColor).frame(height: 1)
                VStack(alignment: .leading, spacing: card.portrait ? 12 : 9) {
                    (Text(verbatim: "$ ").foregroundStyle(p.accentColor) + Text(verbatim: "tokendog report --period \(card.data.periodCode)"))
                        .font(mono(24, .semibold))
                    Text(verbatim: "# \(card.data.periodTitle) · \(card.data.periodRange)").font(mono(20)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.6)
                    if let name = card.options.displayName {
                        Text(verbatim: "# @\(name)").font(mono(20)).foregroundStyle(p.mutedColor).lineLimit(1)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        key("Token")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.data.tokensShort).font(mono(card.portrait ? 76 : 64, .bold)).foregroundStyle(p.accentColor)
                                .lineLimit(1).minimumScaleFactor(0.5)
                            Text(card.data.tokensExact).font(mono(20)).foregroundStyle(p.mutedColor)
                        }
                    }.padding(.top, 10)
                    if let cost = card.cost {
                        HStack(alignment: .firstTextBaseline) {
                            key(String(localized: "API 等价值"))
                            Text(cost).font(mono(24, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                            Text("（已定价 \(card.data.coverage)）").font(mono(19)).foregroundStyle(p.mutedColor)
                        }
                    }
                    value(String(localized: "缓存命中率"), card.data.cacheHitRate)
                    value(String(localized: "会话 / 请求"), "\(card.data.sessions) / \(card.data.requests)")
                    if card.portrait, let days = card.data.activeDaysText { value(String(localized: "活跃天数"), days) }
                    if let models = card.models { section(String(localized: "主要模型"), models) }
                    if let tools = card.tools { section(String(localized: "主要工具"), tools) }
                    if let projects = card.projects { section(String(localized: "主要项目"), projects) }
                    if let trend = card.trend {
                        heading(String(localized: "用量走势") + " · " + card.data.trendCaption)
                        ShareBars(values: trend, color: p.accentColor, empty: p.ruleColor, spacing: 4, radius: 0).frame(height: 84)
                    }
                    if let insight = card.insight {
                        Text(verbatim: "> " + insight).font(mono(23, .semibold)).foregroundStyle(p.accentColor)
                            .lineLimit(2).minimumScaleFactor(0.7).padding(.top, 8)
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: "$").font(mono(24, .semibold)).foregroundStyle(p.accentColor)
                        Rectangle().fill(p.inkColor).frame(width: 14, height: 26)
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 36).padding(.vertical, 26)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(p.surfaceColor, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(p.ruleColor, lineWidth: 2) }
            VStack(spacing: 6) {
                if let filter = card.filterLine { Text(filter).lineLimit(1) }
                Text(card.brand).lineLimit(1)
                if let note = card.footnote { Text(note).lineLimit(1).minimumScaleFactor(0.7) }
            }.font(mono(16)).foregroundStyle(p.mutedColor)
        }
        .foregroundStyle(p.inkColor)
        .padding(.horizontal, 48).padding(.vertical, card.portrait ? 44 : 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.backgroundColor)
    }

    private func key(_ text: String) -> some View {
        Text(text).font(mono(22)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.75).frame(width: 300, alignment: .leading)
    }
    private func value(_ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) { key(label); Text(text).font(mono(24, .semibold)).lineLimit(1) }
    }
    private func heading(_ text: String) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "── " + text).font(mono(20, .semibold)).foregroundStyle(p.mutedColor).fixedSize()
            Rectangle().fill(p.ruleColor).frame(height: 2)
        }.padding(.top, 12)
    }
    private func section(_ title: String, _ group: ShareRankGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading(title)
            ForEach(group.items.prefix(rows)) { item in
                HStack(spacing: 18) {
                    Text(item.name).font(mono(22)).lineLimit(1).truncationMode(.middle).frame(width: 330, alignment: .leading)
                    ShareMeter(share: item.share, color: p.accentColor, track: p.ruleColor).frame(height: 14)
                    Text(SharePercent.text(item.share)).font(mono(22, .semibold)).frame(width: 110, alignment: .trailing)
                }
            }
        }
    }
}

private struct MinimalShareCard: View {
    let card: ShareCardContext
    private var p: SharePalette { card.palette }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                ShareMark().frame(width: 34, height: 30)
                Text(verbatim: "TokenDog").font(.system(size: 28, weight: .bold, design: .rounded))
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(card.data.periodTitle).font(.system(size: 26, weight: .semibold))
                    Text(card.data.periodRange).font(.system(size: 19)).foregroundStyle(p.mutedColor).lineLimit(1)
                }
            }
            Text(card.data.tokensShort).font(.system(size: card.portrait ? 196 : 168, weight: .bold, design: .rounded))
                .monospacedDigit().tracking(-4).lineLimit(1).minimumScaleFactor(0.4).padding(.top, card.portrait ? 64 : 40)
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "token · " + card.data.tokensExact).font(.system(size: 24)).monospacedDigit().foregroundStyle(p.mutedColor)
                Spacer()
                if let name = card.options.displayName { Text(name).font(.system(size: 24, weight: .semibold)).lineLimit(1).frame(maxWidth: 380, alignment: .trailing) }
            }
            Capsule().fill(p.accentColor).frame(width: 128, height: 8).padding(.top, 28)
            HStack(alignment: .top, spacing: 20) {
                if let cost = card.cost {
                    cell(String(localized: "API 等价值"), cost, detail: String(localized: "已定价 \(card.data.coverage)"))
                }
                cell(String(localized: "缓存命中率"), card.data.cacheHitRate)
                cell(String(localized: "会话"), card.data.sessions)
                cell(String(localized: "请求"), card.data.requests)
            }.padding(.top, card.portrait ? 44 : 32)
            if let slices = card.composition {
                ShareSegments(slices: slices, colors: p.slices).frame(height: 12).padding(.top, 34)
                HStack(spacing: 22) {
                    ForEach(slices.indices, id: \.self) { index in
                        HStack(spacing: 7) {
                            Circle().fill(p.slices[index]).frame(width: 11, height: 11)
                            Text(verbatim: slices[index].label + " " + SharePercent.text(slices[index].share))
                        }
                    }
                }.font(.system(size: 18)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.7).padding(.top, 12)
            }
            HStack(alignment: .top, spacing: 40) {
                if let models = card.models { list(String(localized: "主要模型"), models) }
                if let tools = card.tools { list(String(localized: "主要工具"), tools) }
                if let projects = card.projects { list(String(localized: "主要项目"), projects) }
            }.padding(.top, card.portrait ? 40 : 30)
            if let trend = card.trend {
                ShareBars(values: trend, color: p.accentColor, empty: p.surfaceColor, spacing: 4, radius: 2).frame(height: 92).padding(.top, 34)
            }
            if let insight = card.insight {
                Text(insight).font(.system(size: 30, weight: .semibold)).foregroundStyle(p.accentColor)
                    .lineLimit(2).minimumScaleFactor(0.7).padding(.top, 30)
            }
            Spacer(minLength: 12)
            if let filter = card.filterLine { Text(filter).font(.system(size: 18)).foregroundStyle(p.mutedColor).lineLimit(1).padding(.bottom, 8) }
            Rectangle().fill(p.ruleColor).frame(height: 1)
            Text(card.brand).font(.system(size: 17)).foregroundStyle(p.mutedColor).lineLimit(1).padding(.top, 12)
            if let note = card.footnote { Text(note).font(.system(size: 15)).foregroundStyle(p.mutedColor).lineLimit(1).minimumScaleFactor(0.7).padding(.top, 4) }
        }
        .foregroundStyle(p.inkColor)
        .padding(.horizontal, 76).padding(.vertical, card.portrait ? 68 : 56)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(p.backgroundColor)
    }

    private func cell(_ label: String, _ value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 19)).foregroundStyle(p.mutedColor).lineLimit(1)
            Text(value).font(.system(size: 36, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.35)
            if let detail { Text(detail).font(.system(size: 16)).foregroundStyle(p.mutedColor).lineLimit(1) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func list(_ title: String, _ group: ShareRankGroup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 20, weight: .semibold))
            ForEach(group.items) { item in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.name).font(.system(size: 23)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(SharePercent.text(item.share)).font(.system(size: 20)).monospacedDigit().foregroundStyle(p.mutedColor)
                    }
                    ShareMeter(share: item.share, color: p.accentColor, track: p.surfaceColor).frame(height: 6)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
