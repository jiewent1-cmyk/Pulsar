import SwiftUI
import Charts

// MARK: - Ring

/// Circular gauge with tick marks, gradient arc and a soft glow.
struct RingGauge<Center: View>: View {
    var value: Double                 // 0...1
    var color: Color = Theme.s1
    var lineWidth: CGFloat = 10
    var size: CGFloat = 130
    @ViewBuilder var center: () -> Center

    var body: some View {
        let v = max(0, min(1, value.isFinite ? value : 0))
        ZStack {
            // ticks, drawn in one pass (60 separate views per ring is costly to lay out every second)
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let r = sz.width / 2 - 2
                var on = Path(), off = Path()
                for i in 0..<60 {
                    let a = Double(i) / 60 * 2 * .pi - .pi / 2
                    let len: CGFloat = i % 5 == 0 ? 6 : 3
                    let p0 = CGPoint(x: c.x + CGFloat(cos(a)) * r, y: c.y + CGFloat(sin(a)) * r)
                    let p1 = CGPoint(x: c.x + CGFloat(cos(a)) * (r - len), y: c.y + CGFloat(sin(a)) * (r - len))
                    if Double(i) / 60 < v { on.move(to: p0); on.addLine(to: p1) } else { off.move(to: p0); off.addLine(to: p1) }
                }
                ctx.stroke(off, with: .color(.white.opacity(0.10)), lineWidth: 1)
                ctx.stroke(on, with: .color(color.opacity(0.9)), lineWidth: 1)
            }
            Circle()
                .stroke(Color.white.opacity(0.06), lineWidth: lineWidth)
                .padding(lineWidth / 2 + 10)
            Circle()
                .trim(from: 0, to: v)
                .stroke(AngularGradient(colors: [color.opacity(0.35), color], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360 * max(v, 0.01))),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(lineWidth / 2 + 10)
                .shadow(color: color.opacity(0.55), radius: 8)
            center()
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Bars

struct BarMeter: View {
    var value: Double                 // 0...1
    var color: Color = Theme.s1
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            let v = max(0, min(1, value.isFinite ? value : 0))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.06))
                Capsule()
                    .fill(LinearGradient(colors: [color.opacity(0.55), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(v > 0 ? height : 0, g.size.width * v))
                    .shadow(color: color.opacity(0.5), radius: 4)
            }
        }
        .frame(height: height)
    }
}

struct Segment: Identifiable {
    var id: String { name }
    var name: String
    var value: Double
    var color: Color
}

/// Horizontal stacked bar with 2px surface gaps between segments, plus a legend.
struct SegmentBar: View {
    var segments: [Segment]
    var total: Double
    var height: CGFloat = 14
    var format: (Double) -> String = { Fmt.bytes($0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { g in
                let gaps = CGFloat(max(0, segments.count - 1)) * 2
                let w = max(0, g.size.width - gaps)
                HStack(spacing: 2) {
                    ForEach(segments) { s in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(s.color)
                            .frame(width: total > 0 ? max(0, w * CGFloat(s.value / total)) : 0)
                            .help("\(s.name)  \(format(s.value))")
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.05)))
            FlowLegend(segments: segments, format: format)
        }
    }
}

private struct FlowLegend: View {
    var segments: [Segment]
    var format: (Double) -> String
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(segments) { s in
                KeyValueRow(key: s.name, value: format(s.value), swatch: s.color)
            }
        }
    }
}

// MARK: - Live chart

struct ChartLine: Identifiable {
    var id: String { name }
    var name: String
    var color: Color
    var values: [Double]
}

/// Real-time area/line chart with a hover crosshair and tooltip.
/// One y-axis only; lines that share it must share a unit.
struct LiveChart: View {
    var lines: [ChartLine]
    var maxY: Double? = nil           // nil = auto
    var height: CGFloat = 140
    var stacked = false
    var format: (Double) -> String = { Fmt.number($0) }
    var interval: Double = 1

    @State private var hoverIndex: Int?

    private struct Point: Identifiable {
        var id: String { "\(series)-\(i)" }
        var series: String
        var i: Int
        var v: Double
        var base: Double
    }

    private var points: [Point] {
        var out: [Point] = []
        var running: [Int: Double] = [:]
        for line in lines {
            let offset = capacity - line.values.count
            for (k, v) in line.values.enumerated() {
                let i = k + offset
                let base = stacked ? (running[i] ?? 0) : 0
                out.append(Point(series: line.name, i: i, v: base + v, base: base))
                if stacked { running[i] = base + v }
            }
        }
        return out
    }

    private var capacity: Int { max(lines.map(\.values.count).max() ?? 0, 60) }

    private var yTop: Double {
        if let maxY { return maxY }
        let peak: Double
        if stacked {
            let n = capacity
            peak = (0..<n).map { i in lines.reduce(0) { acc, l in
                let off = n - l.values.count
                return acc + (i >= off ? l.values[i - off] : 0)
            } }.max() ?? 0
        } else {
            peak = lines.flatMap(\.values).max() ?? 0
        }
        return niceCeil(max(peak * 1.15, 1e-9))
    }

    var body: some View {
        let top = yTop
        Chart(points) { p in
            AreaMark(x: .value("t", p.i),
                     yStart: .value("base", p.base),
                     yEnd: .value("v", p.v),
                     series: .value("s", p.series))
                .foregroundStyle(LinearGradient(colors: [color(p.series).opacity(0.32), color(p.series).opacity(0.02)],
                                                startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("t", p.i), y: .value("v", p.v), series: .value("s", p.series))
                .foregroundStyle(color(p.series))
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
            if let h = hoverIndex {
                RuleMark(x: .value("t", h))
                    .foregroundStyle(Color.white.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXScale(domain: 0...(capacity - 1))
        .chartYScale(domain: 0...top)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, top / 2, top]) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 4])).foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let d = v.as(Double.self) {
                        Text(format(d)).font(Theme.mono(9)).foregroundStyle(Theme.inkFaint)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            let origin = proxy.plotFrame.map { geo[$0].origin } ?? .zero
                            if let i: Int = proxy.value(atX: loc.x - origin.x) {
                                hoverIndex = max(0, min(capacity - 1, i))
                            }
                        case .ended:
                            hoverIndex = nil
                        }
                    }
                if let h = hoverIndex, let x = proxy.position(forX: h) {
                    tooltip(at: h)
                        .fixedSize()
                        .position(x: min(max(x + (proxy.plotFrame.map { geo[$0].origin.x } ?? 0), 80), geo.size.width - 80), y: 28)
                }
            }
        }
        .frame(height: height)
    }

    private func color(_ name: String) -> Color { lines.first { $0.name == name }?.color ?? Theme.s1 }

    @ViewBuilder private func tooltip(at i: Int) -> some View {
        let ago = Double(capacity - 1 - i) * interval
        VStack(alignment: .leading, spacing: 4) {
            Text(ago < 0.5 ? "现在" : "\(Int(ago)) 秒前")
                .font(Theme.mono(9)).foregroundStyle(Theme.inkFaint)
            ForEach(lines) { l in
                let off = capacity - l.values.count
                let v = i >= off && i - off < l.values.count ? l.values[i - off] : 0
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(l.color).frame(width: 8, height: 8)
                    Text(l.name).font(.system(size: 10.5)).foregroundStyle(Theme.inkDim)
                    Spacer(minLength: 10)
                    Text(format(v)).font(Theme.mono(10.5)).foregroundStyle(Theme.ink)
                }
            }
        }
        .padding(8)
        .frame(minWidth: 140)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panelHi.opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.12)))
    }

    private func niceCeil(_ v: Double) -> Double {
        let exp = pow(10, floor(log10(v)))
        let f = v / exp
        let nice: Double = f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10
        return nice * exp
    }
}

/// Legend row for a chart with >= 2 series.
struct ChartLegend: View {
    var items: [(String, Color, String)]   // name, color, current value
    var body: some View {
        HStack(spacing: 16) {
            ForEach(items.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(items[i].1).frame(width: 10, height: 3)
                    Text(items[i].0).font(.system(size: 11)).foregroundStyle(Theme.inkDim)
                    Text(items[i].2).font(Theme.mono(11)).foregroundStyle(Theme.ink)
                }
            }
        }
    }
}

/// Tiny line without axes, for tiles and table rows.
struct Sparkline: View {
    var values: [Double]
    var color: Color = Theme.s1
    var maxY: Double? = nil
    var body: some View {
        GeometryReader { g in
            let top = maxY ?? max(values.max() ?? 1, 1e-9)
            let n = max(values.count - 1, 1)
            let pts = values.enumerated().map { i, v in
                CGPoint(x: g.size.width * CGFloat(i) / CGFloat(n),
                        y: g.size.height * (1 - CGFloat(min(v / top, 1))))
            }
            ZStack {
                Path { p in
                    guard let f = pts.first else { return }
                    p.move(to: .init(x: f.x, y: g.size.height))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: .init(x: pts.last!.x, y: g.size.height))
                }
                .fill(LinearGradient(colors: [color.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let f = pts.first else { return }
                    p.move(to: f)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }
}
