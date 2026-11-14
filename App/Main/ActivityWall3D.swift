import SwiftUI
import TokenDogCore

struct WallColumn: Identifiable {
    let id: Date
    let depth: Double
    let top: Path
    let sides: [Path]
    let center: CGPoint
    let level: Int
    let observed: Bool
    let missing: Bool
}

enum WallProjection {
    static func columns(dates: [Date], leading: Int, levels: [Date: Int], observed: Set<Date>,
                        size: CGSize, angle: Double, pitch: Double, zoom: Double) -> [WallColumn] {
        let columns = Double((dates.count + leading + 6) / 7)
        let c = cos(angle), s = sin(angle)
        let spanX = columns * abs(c) + 7 * abs(s)
        let spanY = (columns * abs(s) + 7 * abs(c)) * pitch + 6
        let scale = max(1, min((size.width - 16) / spanX, (size.height - 12) / spanY)) * zoom
        func point(_ x: Double, _ y: Double, _ z: Double = 0) -> CGPoint {
            CGPoint(x: size.width / 2 + (x * c - y * s) * scale,
                    y: size.height / 2 + ((x * s + y * c) * pitch - z + 2) * scale)
        }
        func polygon(_ corners: [CGPoint]) -> Path {
            var result = Path()
            result.addLines(corners)
            result.closeSubpath()
            return result
        }
        return dates.enumerated().map { index,date in
            let n = index + leading
            let x = Double(n / 7) - (columns - 1) / 2
            let y = Double(n % 7) - 3
            let level = levels[date] ?? 0
            let z = Double(level) * 0.72
            let offsets = [(-0.44,-0.44),(0.44,-0.44),(0.44,0.44),(-0.44,0.44)]
            let base = offsets.map { point(x + $0.0, y + $0.1) }
            let top = offsets.map { point(x + $0.0, y + $0.1, z) }
            let sides = (0..<4).compactMap { i -> Path? in
                let j = (i + 1) % 4
                guard z > 0 && (offsets[i].0 + offsets[j].0) * s + (offsets[i].1 + offsets[j].1) * c > 0 else { return nil }
                return polygon([base[i], base[j], top[j], top[i]])
            }
            return WallColumn(id: date, depth: x*s+y*c, top: polygon(top), sides: sides,
                              center: point(x,y,z), level: level, observed: observed.contains(date),
                              missing: observed.contains(date) && levels[date] == nil)
        }.sorted { $0.depth < $1.depth }
    }

    static func hit(_ location: CGPoint, columns: [WallColumn]) -> Date? {
        for column in columns.reversed() {
            if column.top.contains(location) || column.sides.contains(where: { $0.contains(location) }) {
                return column.id
            }
        }
        return nil
    }
}

struct ActivityWall3D: View {
    let dates: [Date]
    let leading: Int
    let levels: [Date: Int]
    let data: [Date: LedgerTotals]
    let selected: Date?
    @Binding var hover: Date?
    @Binding var hoverPoint: CGPoint?
    let choose: (Date) -> Void
    let color: (Int) -> Color
    @State private var angle = -0.22
    @State private var pitch = 0.55
    @State private var zoom = 1.0
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                let columns = WallProjection.columns(dates: dates, leading: leading, levels: levels, observed: Set(data.keys),
                    size: geometry.size, angle: angle + drag.width / 180,
                    pitch: max(0.15,min(0.95,pitch + drag.height / 300)), zoom: max(0.55,min(2.5,zoom * pinch)))
                WallFaces(columns: columns, highlighted: Set([hover, selected].compactMap { $0 }), color: color).contentShape(Rectangle())
                 .onContinuousHover { phase in
                     switch phase {
                     case .active(let p): hover = WallProjection.hit(p, columns: columns); hoverPoint = p
                     case .ended: hover = nil; hoverPoint = nil
                     }
                 }
                 .gesture(SpatialTapGesture().onEnded { tap in
                     if let day = WallProjection.hit(tap.location, columns: columns) { choose(day) }
                 }.exclusively(before: DragGesture(minimumDistance: 3).updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        angle += value.translation.width / 180
                        pitch = max(0.15,min(0.95,pitch + value.translation.height / 300))
                    }))
                 .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = max(0.55,min(2.5,zoom * $0.magnification)) })
            }.frame(height: 175)
            HStack {
                let active = dates.filter { (data[$0]?.events ?? 0) > 0 }
                let longest = dates.split { (data[$0]?.events ?? 0) == 0 }.map(\.count).max() ?? 0
                let peak = dates.filter { data[$0]?.known ?? 0 > 0 }.max { (data[$0]?.tokens ?? 0) < (data[$1]?.tokens ?? 0) }
                Text(String(localized: "\(ShortFormat.tokens(data.values.reduce(0) { $0 + $1.tokens })) token · \(MoneyDisplay.shared.value(data.values.flatMap(\.money), total: true).formatted)"))
                Text("活跃 \(active.count) 天 · 最长连续 \(longest) 天")
                if let peak { Text(String(localized: "峰值 \(peak.formatted(.dateTime.locale(AppLanguage.locale).month().day()))")) }
                Spacer()
                Slider(value: $zoom, in: 0.55...2.5).frame(width: 72).accessibilityLabel("缩放")
                Button("重置视角") { angle = -0.22; pitch = 0.55; zoom = 1 }
            }.font(Theme.small)
        }
    }
}

struct WallFaces: View {
    let columns: [WallColumn]
    let highlighted: Set<Date>
    let color: (Int) -> Color

    var body: some View {
        Canvas { ctx, _ in
            for column in columns {
                for (i, side) in column.sides.enumerated() {
                    ctx.fill(side, with: .color(color(column.level).opacity(i == 0 ? 0.72 : 0.5)))
                }
                ctx.fill(column.top, with: .color(column.observed ? color(column.level) : Theme.background))
                let active = highlighted.contains(column.id)
                ctx.stroke(column.top, with: .color(active ? Theme.ink : Theme.border),
                           style: StrokeStyle(lineWidth: active ? 2 : 0.6, dash: column.missing ? [2,2] : []))
            }
        }
    }
}
