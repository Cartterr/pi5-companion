import SwiftUI
import UIKit

/// How far back a timeline looks.
enum Span: String, CaseIterable, Identifiable {
    case run = "Run", hour = "1 h", six = "6 h", day = "24 h", week = "7 d"
    var id: String { rawValue }
    var seconds: Double { switch self { case .run: 0; case .hour: 3_600; case .six: 21_600; case .day: 86_400; case .week: 604_800 } }
}

/// Real samples against time. One dot is one reading the Pi stored, nothing is joined up and nothing is smoothed.
struct Timeline: View {
    struct Series { var metric: Metric, color: Color, low: Double, high: Double, steps: [Double] }
    var history: History
    var series: [Series]
    var events: [PiEvent] = []
    @Binding var cursor: Int?

    @ScaledMetric(relativeTo: .caption2) private var foot = 24.0
    @ScaledMetric(relativeTo: .caption2) private var head = 14.0
    @ScaledMetric(relativeTo: .caption2) private var left = 36.0
    @ScaledMetric(relativeTo: .caption2) private var units = 48.0
    private var right: CGFloat { series.count > 1 ? units : 0 }

    var body: some View {
        GeometryReader { g in
            let plot = CGRect(x: left, y: head, width: g.size.width - left - right, height: g.size.height - foot - head)
            ZStack(alignment: .topLeading) {
                Canvas(rendersAsynchronously: true) { c, _ in draw(c, plot) }
                if let i = cursor, i < history.t.count { loupe(i, plot) }
                Scrub { x, state in
                    if state == .ended || state == .cancelled { cursor = nil; return }
                    let i = nearest(to: history.from + Double(min(1, max(0, (x - plot.minX) / plot.width))) * (history.to - history.from))
                    if i != cursor { feel(from: cursor, to: i); cursor = i }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(series.map(\.metric.title).formatted(.list(type: .and)) + " over time")
        .accessibilityValue(spoken)
        .accessibilityChartDescriptor(Sound(history: history, series: series))
    }

    private func x(_ t: Double, _ r: CGRect) -> CGFloat { r.minX + CGFloat((t - history.from) / max(history.to - history.from, 1)) * r.width }
    private func y(_ v: Double, _ s: Series, _ r: CGRect) -> CGFloat { r.maxY - CGFloat((v * s.metric.factor - s.low) / (s.high - s.low)) * r.height }

    private func draw(_ c: GraphicsContext, _ r: CGRect) {
        // Scale of the first series on the left, of the second on the right, both named by their colour.
        if let s = series.first {
            for v in s.steps {
                let at = r.maxY - CGFloat((v - s.low) / (s.high - s.low)) * r.height
                c.fill(Path(CGRect(x: r.minX, y: at, width: r.width, height: 1 / 3)), with: .color(.hair))
                c.draw(Text(Say.number(v, v == v.rounded() ? 0 : s.metric.digits) + (s.metric.unit == "%" ? "%" : "")).font(.caption2.monospaced()).foregroundStyle(s.color), at: .init(x: r.minX - 7, y: at), anchor: .trailing)
            }
        }
        if series.count > 1 {
            let s = series[1]
            for v in s.steps {
                let at = r.maxY - CGFloat((v - s.low) / (s.high - s.low)) * r.height
                c.fill(Path(CGRect(x: r.maxX, y: at, width: 4, height: 0.5)), with: .color(s.color))
                c.draw(Text(Say.number(v, s.metric.digits) + " " + s.metric.unit).font(.caption2.monospaced()).foregroundStyle(s.color), at: .init(x: r.maxX + 7, y: at), anchor: .leading)
            }
        }
        // Missing readings are hatched so nobody mistakes silence for a flat line.
        for gap in history.gaps where gap.count == 2 {
            let a = max(r.minX, x(gap[0], r)), b = min(r.maxX, x(gap[1], r))
            guard b - a > 1.5 else { continue }
            var clipped = c
            clipped.clip(to: Path(CGRect(x: a + 1, y: r.minY, width: b - a - 2, height: r.height)))
            var hatch = Path()
            for k in stride(from: a - r.height, through: b, by: 7) { hatch.move(to: .init(x: k, y: r.maxY)); hatch.addLine(to: .init(x: k + r.height, y: r.minY)) }
            clipped.stroke(hatch, with: .color(.ink.opacity(0.10)), lineWidth: 0.5)
            if b - a > 74 { c.draw(Text("No readings\n\(Say.span(gap[1] - gap[0]))").font(.caption2.monospaced()).foregroundStyle(Color.ink3), at: .init(x: (a + b) / 2, y: r.midY)) }
        }
        let boots = (history.boots ?? []).filter { $0 > history.from && $0 < history.to }
        if !boots.isEmpty {
            let word = c.resolve(Text("Started").font(.caption2.monospaced()).foregroundStyle(Color.ink3)), size = word.measure(in: r.size)
            let curve = series.flatMap { s in (history.fields[s.metric.field] ?? []).enumerated().compactMap { i, v in v.map { CGPoint(x: x(history.t[i], r), y: y($0, s, r)) } } }
            for b in boots {
                let at = x(b, r)
                c.stroke(Path { $0.move(to: .init(x: at, y: r.minY)); $0.addLine(to: .init(x: at, y: r.maxY)) }, with: .color(.ink3), style: .init(lineWidth: 0.5, dash: [2, 3]))
                // The word goes to the first corner beside its line that is inside the chart and free of the curves.
                let corners = [at + 4, at - 4 - size.width].flatMap { left in [r.minY + 3, r.maxY - 3 - size.height].map { CGRect(origin: .init(x: left, y: $0), size: size) } }.filter { $0.minX >= r.minX && $0.maxX <= r.maxX }
                if let place = corners.first(where: { p in !curve.contains { p.insetBy(dx: -3, dy: -3).contains($0) } }) ?? corners.first { c.draw(word, in: place) }
            }
        }
        for s in series.reversed() {
            guard let values = history.fields[s.metric.field] else { continue }
            let dense = min(1.5, max(0.8, r.width / CGFloat(max(values.count, 1)) * 1.1))
            let source = s.metric == .charge ? history.fields["external"] : nil // charge wears the colour of whatever fed it at that moment
            var dots: [Color: Path] = [:]
            for (i, v) in values.enumerated() {
                guard let v else { continue }
                let p = CGPoint(x: x(history.t[i], r), y: y(v, s, r)), tone = source.map { $0[i].map { $0 > 0.5 ? Color.mint : .cell } ?? .ink3 } ?? s.color
                dots[tone, default: Path()].addEllipse(in: .init(x: p.x - dense, y: p.y - dense, width: dense * 2, height: dense * 2))
            }
            for (tone, path) in dots { c.fill(path, with: .color(tone)) }
        }
        // Time
        let every = Self.stepFor(history.to - history.from), offset = Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: history.from)))
        var t = (((history.from + offset) / every).rounded(.up)) * every - offset
        while t < history.to {
            let at = x(t, r)
            c.fill(Path(CGRect(x: at, y: r.maxY, width: 0.5, height: 5)), with: .color(.ink3))
            let label = every >= 86_400 ? Date(timeIntervalSince1970: t).formatted(.dateTime.weekday(.abbreviated)) : Say.clock(t)
            if at > r.minX + 10, at < r.maxX - 10 { c.draw(Text(label).font(.caption2.monospaced()).foregroundStyle(Color.ink3), at: .init(x: at, y: r.maxY + 8), anchor: .top) }
            t += every
        }
        var last = CGFloat.infinity
        for e in noted { // from the newest back, and only where there is room beside the one before
            guard let (symbol, tone) = Self.sign(e.kind), last - x(e.at, r) > (symbol.hasPrefix("arrowtriangle") ? 7 : 12) else { continue }
            last = x(e.at, r)
            c.draw(Text(Image(systemName: symbol)).font(.system(size: symbol.hasPrefix("arrowtriangle") ? 5.5 : 9, weight: .semibold)).foregroundStyle(tone), at: .init(x: x(e.at, r), y: 5), anchor: .center)
        }
    }

    /// What happened to the power in this stretch, newest first.
    private var noted: [PiEvent] { events.filter { $0.at > history.from && $0.at < history.to && Self.sign($0.kind) != nil } }
    /// Every kind has its own shape, so nobody has to tell them apart by colour.
    private static func sign(_ kind: String) -> (String, Color)? {
        switch kind {
        case "power.external": ("powerplug.fill", .mint)
        case "power.battery": ("minus.plus.batteryblock.fill", .cell)
        case "power.low": ("battery.25percent", .amber)
        case "charge.full": ("battery.100percent", .mint)
        case "charge.milestone": ("arrowtriangle.down.fill", .mint)
        case "mark": ("flag.fill", .ink)
        default: nil
        }
    }

    private static func stepFor(_ range: Double) -> Double { [60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400].first { range / $0 <= 5 } ?? 172_800 }

    private func loupe(_ i: Int, _ r: CGRect) -> some View {
        let at = x(history.t[i], r), width: CGFloat = series.count > 1 ? 172 : 128
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.ink.opacity(0.7)).frame(width: 0.5, height: r.height).offset(x: at, y: r.minY)
            ForEach(Array(series.enumerated()), id: \.offset) { _, s in
                if let v = history.fields[s.metric.field]?[i] { Circle().strokeBorder(s.color, lineWidth: 1.5).background(Circle().fill(Color.paper)).frame(width: 11, height: 11).position(x: at, y: y(v, s, r)) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text((Calendar.current.isDateInToday(Date(timeIntervalSince1970: history.t[i])) ? "" : Date(timeIntervalSince1970: history.t[i]).formatted(.dateTime.weekday(.abbreviated).day()) + ", ") + Say.clock(history.t[i], seconds: true)).font(.note).foregroundStyle(Color.ink2)
                HStack(spacing: 12) {
                    ForEach(Array(series.enumerated()), id: \.offset) { _, s in
                        Text(history.fields[s.metric.field]?[i].map(s.metric.say) ?? "No reading").font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(s.color)
                    }
                }
            }
            .frame(width: width - 24, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            .offset(x: min(max(at - width / 2, 0), r.maxX + right - width), y: -46)
        }
        .allowsHitTesting(false)
    }

    private func nearest(to t: Double) -> Int? {
        guard !history.t.isEmpty else { return nil }
        var lo = 0, hi = history.t.count - 1
        while lo < hi { let m = (lo + hi) / 2; if history.t[m] < t { lo = m + 1 } else { hi = m } }
        return lo > 0 && t - history.t[lo - 1] < history.t[lo] - t ? lo - 1 : lo
    }
    /// A reading feels stronger the more it differs from the one before. Crossing a gap feels like an edge.
    private func feel(from a: Int?, to b: Int?) {
        guard let a, let b, a < history.t.count else { Feel.tick(0.6); return }
        let lo = history.t[min(a, b)], hi = history.t[max(a, b)]
        if history.gaps.contains(where: { $0[0] >= lo - 1 && $0[1] <= hi + 1 }) { Feel.edge(); return }
        guard let s = series.first, let v = history.fields[s.metric.field], let p = v[a], let q = v[b] else { Feel.tick(0.3); return }
        let jump = abs(q - p) * s.metric.factor / (s.high - s.low)
        Feel.tick(0.28 + Float(min(0.6, jump * 6)))
    }
    private var spoken: String {
        series.compactMap { s in
            let v = (history.fields[s.metric.field] ?? []).compactMap(\.self)
            guard let a = v.first, let b = v.last else { return nil }
            return "\(s.metric.title) from \(s.metric.say(a)) to \(s.metric.say(b))"
        }.joined(separator: ", ") + (history.gaps.isEmpty ? "" : ", \(history.gaps.count) \(history.gaps.count == 1 ? "gap" : "gaps") without readings") + noted.prefix(6).map { ", \($0.title) at \(Say.moment($0.at))" }.joined()
    }

    /// Lets VoiceOver play the chart as sound.
    struct Sound: AXChartDescriptorRepresentable {
        var history: History, series: [Series]
        func makeChartDescriptor() -> AXChartDescriptor {
            let step = max(1, history.t.count / 120), s = series[0]
            let points = stride(from: 0, to: history.t.count, by: step).compactMap { i in history.fields[s.metric.field]?[i].map { AXDataPoint(x: history.t[i], y: $0 * s.metric.factor) } }
            return AXChartDescriptor(title: s.metric.title, summary: nil,
                                     xAxis: AXNumericDataAxisDescriptor(title: "Time", range: history.from...max(history.to, history.from + 1), gridlinePositions: []) { Say.moment($0) },
                                     yAxis: AXNumericDataAxisDescriptor(title: s.metric.title, range: s.low...s.high, gridlinePositions: s.steps) { "\(Say.number($0, s.metric.digits)) \(s.metric.unit)" },
                                     series: [AXDataSeriesDescriptor(name: s.metric.title, isContinuous: false, dataPoints: points)])
        }
    }
}

extension Timeline.Series {
    /// A timed charge is read against the whole way from empty to full.
    static let whole: [Timeline.Series] = [.init(metric: .charge, color: .mint, low: 0, high: 100, steps: [0, 25, 50, 75, 100]), .init(metric: .pack, color: .ink.opacity(0.75), low: 3.2, high: 4.2, steps: [3.2, 3.6, 4.0])]
    /// A scale that fits the readings, never tighter than the metric's own sense of scale.
    init(_ metric: Metric, _ color: Color, fitting h: History) {
        let v = (h.fields[metric.field] ?? []).compactMap(\.self).map { $0 * metric.factor }
        var lo = v.min() ?? 0, hi = v.max() ?? 1
        if hi - lo < metric.span { let m = (hi + lo) / 2; lo = m - metric.span / 2; hi = m + metric.span / 2 }
        let pad = (hi - lo) * 0.08; lo -= pad; hi += pad
        lo = max(0, lo)
        if metric.unit == "%" { hi = min(100, hi) }
        let raw = (hi - lo) / 3, mag = pow(10, floor(log10(raw))), step = [1, 2, 2.5, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? raw
        self.init(metric: metric, color: color, low: lo, high: hi, steps: Array(stride(from: (lo / step).rounded(.up) * step, through: hi, by: step)))
    }
}

/// A horizontal finger that does not fight the page for vertical ones.
struct Scrub: UIViewRepresentable {
    var moved: (CGFloat, UIGestureRecognizer.State) -> Void
    func makeUIView(context: Context) -> Pad { Pad() }
    func updateUIView(_ v: Pad, context: Context) { v.moved = moved }

    final class Pad: UIView, UIGestureRecognizerDelegate {
        var moved: ((CGFloat, UIGestureRecognizer.State) -> Void)?
        private let pan = UIPanGestureRecognizer(), press = UILongPressGestureRecognizer()
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            pan.addTarget(self, action: #selector(go)); pan.delegate = self
            press.addTarget(self, action: #selector(go)); press.minimumPressDuration = 0.16; press.delegate = self
            addGestureRecognizer(pan); addGestureRecognizer(press)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var up = superview
            while let v = up { if let s = v as? UIScrollView { s.panGestureRecognizer.require(toFail: pan) }; up = v.superview }
        }
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan else { return true }
            let v = pan.velocity(in: self); return abs(v.x) > abs(v.y)
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { (g === pan && o === press) || (g === press && o === pan) }
        @objc private func go(_ g: UIGestureRecognizer) {
            let over = g.state == .ended || g.state == .cancelled || g.state == .failed
            if over, (g === pan ? press : pan).state == .changed { return }
            moved?(min(max(g.location(in: self).x, 0), bounds.width), over ? .ended : g.state)
        }
    }
}

/// Everything about one number, reached by tapping it anywhere.
struct MetricSheet: View {
    var metric: Metric
    @Environment(Pi.self) private var pi
    @State private var span = Span.six
    @State private var settled = false
    @State private var history: History?
    @State private var problem: String?
    @State private var cursor: Int?
    @State private var open = Taste.shared.developer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(metric.title).font(.headline).foregroundStyle(Color.ink2)
                        Spacer()
                        let on = Taste.shared.pinned == metric
                        Button { Taste.shared.pinned = on ? nil : metric; Feel.tick(0.8) } label: { Image(systemName: on ? "pin.fill" : "pin").contentTransition(.symbolEffect(.replace)).frame(width: 30, height: 30) }
                            .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(on ? "Stop keeping it at the bottom" : "Keep it at the bottom of every screen").accessibilityAddTraits(on ? .isSelected : [])
                    }
                    Text(pi.snapshot.flatMap(metric.text) ?? "No reading").font(.numeral(56)).contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6)
                    if let a = pi.age(), pi.link != .live { Text("Taken \(Say.age(a))").font(.note).foregroundStyle(Color.amber) }
                }
                Picker("How far back", selection: $span) { ForEach(Span.allCases.filter { $0 != .run }) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                Group {
                    if let history, history.fields[metric.field]?.contains(where: { $0 != nil }) == true { Timeline(history: history, series: [.init(metric, metric == .charge ? (pi.snapshot?.power.tint ?? .mint) : .ink, fitting: history)], events: pi.events, cursor: $cursor).dynamicTypeSize(...DynamicTypeSize.accessibility1) }
                    else { Text(problem ?? (history == nil ? "Asking the Pi" : "No reading in this stretch")).font(.note).foregroundStyle(Color.ink3).frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
                .frame(height: 210).padding(.top, 34)
                if let e = history?.extremes?[metric.field] {
                    HStack { extreme("Lowest", e.min); Spacer(); extreme("Highest", e.max) }
                }
                if let s = pi.snapshot?.sources?[metric.source], !s.ok { Label(s.error ?? "It did not answer", systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Color.amber) }
                Text(metric.explains).foregroundStyle(Color.ink2)
                DisclosureGroup(isExpanded: $open) {
                    VStack(alignment: .leading, spacing: 0) {
                        Line("Raw value", pi.snapshot.flatMap(metric.raw).map { "\($0) \(metric.rawUnit)" })
                        Line("Read at", pi.snapshot.map { Say.clock(metric.at($0), seconds: true) })
                        Line("Origin", "", note: metric.origin)
                    }
                } label: { Text("Where it comes from").frame(minHeight: 44) }
                .tint(Color.ink2)
            }
            .padding(24)
        }
        .foregroundStyle(Color.ink)
        .presentationDetents([.height(560), .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .height(560)))
        .presentationDragIndicator(.visible)
        .task(id: span) {
            cursor = nil; history = nil
            while !Task.isCancelled {
                var pause = 20.0
                do {
                    let h = try await pi.history(from: pi.asOf - span.seconds, to: pi.asOf, fields: metric == .charge ? [metric.field, "external"] : [metric.field])
                    // A service that was installed minutes ago knows nothing of the last six hours, so begin with the last one.
                    if !settled { settled = true; if let first = h.t.first, h.to - first < Span.hour.seconds { span = .hour; return } }
                    history = h; problem = nil
                } catch { pause = 3; if history == nil { problem = Pi.explain(error) } }
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }
    @ViewBuilder private func extreme(_ name: String, _ e: [Double]?) -> some View {
        if let e, e.count == 2 { VStack(alignment: .leading, spacing: 2) { Text(name).font(.footnote).foregroundStyle(Color.ink3); Text(metric.say(e[1])).font(.value); Text(Say.moment(e[0])).font(.note).foregroundStyle(Color.ink3) } }
    }
}
