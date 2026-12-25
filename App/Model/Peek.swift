import SwiftUI
import WidgetKit

/// One reading for a place the app does not control: a widget, the Lock Screen, Siri. It always carries the time it was taken.
struct Peek: Codable, Hashable, Sendable {
    var name: String, soc: Double?, volts: Double?, rail: Double?, temperature: Double?, fan: Double?, external: Bool?, rising: Bool?, since: Date?
    var outlook: String, warning: String?, readAt: Date, missed: Date?, drive: String?

    /// `skew` is the Pi's clock minus this phone's, so the time shown is the phone's.
    init(_ s: Snapshot, skew: Double) {
        name = s.node.name; drive = s.node.drive; soc = s.power.socPct; volts = s.power.packV; rail = s.power.piInputV; temperature = s.cpu.temperatureC; fan = s.cpu.fanRPM
        external = s.power.external; rising = s.power.trend.map { $0.pctPerHour > 0.3 }
        outlook = Outlook(s.power, now: Date.now.timeIntervalSince1970 + skew).sentence
        since = s.power.inputSince.map { Date(timeIntervalSince1970: $0 - skew) }
        warning = s.warning; readAt = Date(timeIntervalSince1970: s.capturedAt - skew)
    }
    var way: Way? { drive.flatMap(Way.init) }
    var tint: Color { Snapshot.Power.tint(external, soc) }
    func headline(old: Bool) -> String { Snapshot.Power.headline(external, soc, rising: rising, live: !old) }
    var read: String { "Read at \(Say.moment(readAt.timeIntervalSince1970))" }
}

// MARK: What a small surface shows

struct PeekNumber: View {
    var peek: Peek?
    var old: Bool, size: CGFloat
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            if let soc = peek?.soc {
                Text(Say.charge(soc)).font(.system(size: size, weight: .light)).monospacedDigit().tracking(-size * 0.03).contentTransition(.numericText(value: soc))
                Text("%").font(.system(size: size * 0.42, weight: .light)).foregroundStyle(Color.ink2)
            } else { Text("No reading").font(.system(size: size * 0.5, weight: .light)).foregroundStyle(Color.ink3) }
        }
        .foregroundStyle(old ? Color.ink2 : .ink).lineLimit(1).minimumScaleFactor(0.6)
    }
}

/// The square widget, and the picture Siri answers with.
struct PeekSquare: View {
    var peek: Peek?
    var old: Bool
    @Environment(\.widgetRenderingMode) private var mode
    var body: some View {
        ZStack(alignment: .topLeading) {
            Stack(level: peek?.soc.map { $0 / 100 }, tint: mode == .fullColor ? (old ? .ink3 : peek?.tint ?? .ink3) : .white, plain: mode != .fullColor)
                .frame(width: 92, height: 88).offset(x: 8, y: 8).padding(.bottom, 17).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            VStack(alignment: .leading, spacing: 0) {
                PeekNumber(peek: peek, old: old, size: 38).frame(height: 38)
                Text(peek.map { $0.headline(old: old) } ?? "Open the app to pair").font(.footnote.weight(.semibold)).foregroundStyle(old || mode != .fullColor ? Color.ink2 : peek?.tint ?? .ink2).lineLimit(1).minimumScaleFactor(0.7).widgetAccentable()
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if let way = peek?.way { Label(way.mode, systemImage: way.symbol).labelIconToTitleSpacing(3).foregroundStyle(old ? Color.ink3 : .ink) }
                    Spacer(minLength: 0)
                    if let peek { Text(Say.moment(peek.readAt.timeIntervalSince1970)).monospacedDigit().foregroundStyle(Color.ink2) }
                }
                .font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(peek?.read ?? "")
    }
}

/// A line through real readings on a scale from empty to full, in the colour of whatever fed the pack then. Where the Pi was silent the line stops.
struct PeekLine: View {
    var history: History?
    var tint: Color
    var sources = true                      // false on a Home Screen with a single colour
    var body: some View {
        Canvas { c, size in
            let left: CGFloat = 25, width = size.width - left - 3, top: CGFloat = 5, height = size.height - 2 * top
            func y(_ v: Double) -> CGFloat { top + height * (1 - v / 100) }
            for v in [0.0, 50, 100] {
                c.fill(Path(CGRect(x: left, y: y(v), width: size.width - left, height: 0.5)), with: .color(.ink.opacity(v == 50 ? 0.16 : 0.32)))
                if v != 50 { c.draw(Text("\(Int(v))").font(.system(size: 9, design: .monospaced)).foregroundStyle(Color.ink2), at: .init(x: left - 5, y: y(v)), anchor: .trailing) }
            }
            guard let h = history, let soc = h.fields["socPct"], h.to > h.from else { return }
            let fed = sources ? h.fields["external"] : nil
            var lines: [Color: Path] = [:], last: CGPoint?, pen = false
            for i in h.t.indices {
                if i > 0, h.gaps.contains(where: { $0[0] <= h.t[i - 1] && $0[1] >= h.t[i] }) { pen = false }
                guard let v = soc[i] else { pen = false; continue }
                let q = CGPoint(x: left + (h.t[i] - h.from) / (h.to - h.from) * width, y: y(v))
                let tone = fed.map { $0[i].map { $0 > 0.5 ? Color.mint : .cell } ?? .ink3 } ?? tint
                lines[tone, default: Path()].move(to: pen ? last! : q); lines[tone]!.addLine(to: q)
                last = q; pen = true
            }
            for (tone, p) in lines { c.stroke(p, with: .color(tone), style: .init(lineWidth: 1.75, lineCap: .round, lineJoin: .round)) }
            if let last { c.fill(Path(ellipseIn: CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)), with: .color(tint)) }
        }
        .accessibilityHidden(true)
    }
}
