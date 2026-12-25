import SwiftUI

extension Way {
    var pieces: [Piece] { self == .card ? [.storage] : [.usb3, .stick3] }
}

struct WaysSheet: View {
    @Binding var place: Place
    @Environment(Pi.self) private var pi
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @State private var chosen = Way.card
    private var now: Way? { pi.drive.flatMap(Way.init) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Two ways to run").font(.numeral(34)).accessibilityAddTraits(.isHeader)
                    Text("The USB drive decides. Plugged in, the Pi starts the desktop and leaves the card alone. Without it, the card starts in its saving mode.").font(.subheadline).foregroundStyle(Color.ink2)
                }
                GlassEffectContainer(spacing: 12) {
                    let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    row { ForEach(Way.allCases) { plate($0) } }.fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(chosen.facts, id: \.self) { f in
                        HStack(alignment: .firstTextBaseline, spacing: 10) { Rectangle().fill(Color.ink3).frame(width: 10, height: 1).offset(y: -4).accessibilityHidden(true); Text(f).font(.subheadline) }
                    }
                }
                if chosen == now {
                    Button { chosen = chosen.other; Feel.tick(0.6) } label: { Text("How to change to \(chosen.other.mode)").font(.subheadline.weight(.semibold)).padding(.horizontal, 8).frame(minHeight: 30) }.buttonStyle(.glass)
                } else {
                    Chapter(title: "How to get there") {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(chosen.steps.enumerated()), id: \.offset) { i, s in
                                HStack(alignment: .firstTextBaseline, spacing: 14) { Text("\(i + 1)").font(.numeral(24, .light)).foregroundStyle(Color.ink2).frame(width: 18, alignment: .leading); Text(s) }.accessibilityElement(children: .combine)
                            }
                        }
                        Text("This app notices by itself which one has started." + (pi.knows(chosen.rawValue) ? "" : " The first time, that system needs its own pairing code.")).font(.footnote).foregroundStyle(Color.ink3)
                        Button { dismiss(); place = .control } label: { Text("Open Control").font(.subheadline.weight(.semibold)).padding(.horizontal, 8).frame(minHeight: 30) }.buttonStyle(.glass)
                    }
                    .padding(.top, -10)
                }
            }
            .padding(24)
            .animation(.smooth(duration: 0.3), value: chosen)
        }
        .foregroundStyle(Color.ink)
        .presentationDetents([.height(560), .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .height(560))) // so the drawing keeps its light
        .presentationDragIndicator(.visible)
        .onAppear {
            chosen = now ?? .card
            #if DEBUG
            if UserDefaults.standard.string(forKey: "sheet") == "change" { chosen = chosen.other }
            #endif
            look()
        }
        .onChange(of: chosen) { look() }
        .onDisappear { Stage.shared.perform { $0.giveBack() } }
    }

    private func look() { let p = chosen.pieces; Stage.shared.perform { $0.lend(p) } }

    private func plate(_ w: Way) -> some View {
        let on = w == chosen, runs = w == now, tint = runs && pi.link == .live ? pi.snapshot?.power.tint ?? .ink : Color.ink
        return Button { guard !on else { return }; chosen = w; Feel.tick(0.6) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Drive(way: w, ink: on || runs ? tint : .ink2).frame(height: 74).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Label(w.mode, systemImage: w.symbol).labelIconToTitleSpacing(6).font(.headline)
                    Text(w.purpose).font(.footnote).foregroundStyle(Color.ink2)
                    Text(draws(w)).font(.footnote.monospacedDigit()).foregroundStyle(runs && pi.link == .live ? tint : .ink2).padding(.top, 4)
                }
                .lineLimit(2).minimumScaleFactor(0.8)
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(Color.ink.opacity(0.12)).interactive() : .regular.interactive(), in: .rect(cornerRadius: 26))
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
    /// Only what the power chip really measured. The two were not compared under the same work, so no saving is claimed.
    private func draws(_ w: Way) -> String {
        if w == now, pi.link == .live { return "Runs now" + (pi.snapshot?.power.watts.map { ", \(Say.number($0, 1)) W" } ?? "") }
        return pi.lastSeen(w.rawValue).map { "\(Say.number($0.watts, 1)) W at \(Say.moment($0.at))" } ?? (w == now ? "Ran last" : "Not seen yet")
    }
}

/// The two drives in the hand of the big drawing, with the edges behind drawn dashed.
private struct Drive: View {
    var way: Way, ink: Color

    var body: some View {
        Canvas { c, size in
            let k = way == .card ? 3.3 : 1.18, mid = way == .card ? (5.5, 7.5) : (9.0, 14.0)
            func p(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
                let u = x - mid.0, v = y - mid.1
                return CGPoint(x: size.width / 2 + (u - v) * 0.866 * k, y: size.height / 2 + ((u + v) * 0.5 - z) * k)
            }
            func outline(_ q: [(Double, Double)], _ z: Double) -> Path { Path { a in a.addLines(q.map { p($0.0, $0.1, z) }); a.closeSubpath() } }
            func slab(_ q: [(Double, Double)], _ z: Double, _ h: Double) {
                c.stroke(outline(q, z), with: .color(ink.opacity(0.4)), style: .init(lineWidth: 0.8, dash: [2, 2]))
                for a in q { c.stroke(Path { $0.move(to: p(a.0, a.1, z)); $0.addLine(to: p(a.0, a.1, z + h)) }, with: .color(ink.opacity(0.7)), lineWidth: 0.8) }
                c.fill(outline(q, z + h), with: .color(.night.opacity(0.75)))
                c.stroke(outline(q, z + h), with: .color(ink), style: .init(lineWidth: 1.2, lineJoin: .round))
            }
            func box(_ x: Double, _ y: Double, _ w: Double, _ d: Double) -> [(Double, Double)] { [(x, y), (x + w, y), (x + w, y + d), (x, y + d)] }
            if way == .card {
                slab([(0, 0), (8.2, 0), (8.2, 4.6), (9.2, 5.6), (9.2, 7.2), (10.2, 7.2), (11, 8), (11, 15), (0, 15)], 0, 0.9)
                for i in 0..<8 { c.stroke(outline(box(0.6 + Double(i) * 0.92, 0.7, 0.55, 2.9), 0.9), with: .color(ink.opacity(0.7)), lineWidth: 0.7) }
            } else {
                slab(box(3, -12, 12, 12), 2, 4.5)
                for x in [5.2, 10.4] { c.stroke(outline(box(x, -8, 2.4, 2.4), 6.5), with: .color(ink.opacity(0.8)), lineWidth: 0.8) }
                slab(box(0, 0, 18, 40), 0, 8.5)
            }
        }
    }
}
