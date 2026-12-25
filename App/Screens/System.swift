import SwiftUI

/// How hard the Pi is working and what is holding it back.
struct System: View {
    @Binding var sheet: Root.Sheet?
    @Environment(Pi.self) private var pi
    @ScaledMetric private var wide = 128.0
    private func cut(_ p: CGPoint?) {
        guard let p else { second = nil; Stage.shared.perform { $0.slice(nil) }; return }
        let at = V2(Float(p.x), Float(p.y)), last = max(pi.cores.count - 1, 0)
        Stage.shared.perform { scene in
            let i = min(scene.second(at: at), last); scene.slice(i)
            Task { @MainActor in if second != i { second = i; Feel.tick(0.3) } }
        }
    }
    @State private var pace = "Taking it easy"
    @State private var second: Int?             // the line of the relief that is lifted out
    @ScaledMetric(relativeTo: .footnote) private var shares = 50.0
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Page(clear: 418, touch: StageTouch(cut: cut)) {
            let s = pi.snapshot
            VStack(alignment: .leading, spacing: 4) {
                Text(second.map { $0 == 0 ? "Now" : "\($0) s ago" } ?? headline).font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(second == nil ? Color.ink : .amber).contentTransition(.opacity)
                Text(pi.link != .live && s != nil ? "This was at \(Say.moment(s!.capturedAt)). What happened since is not known." : "The last minute of the four cores, one line a second. Rest a finger on it to read one of them.").font(.subheadline).foregroundStyle(Color.ink2)
            }
            .background(alignment: .topLeading) { CoreNames(second: second) }
            .onChange(of: pi.cores.first, initial: true) { judge() }

            Chapter(title: "Processor") {
                VStack(spacing: 0) {
                    Reading(metric: .temperature) { sheet = .metric($0) }
                    if let t = s?.cpu.temperatureC { Ticks(value: (t - 30) / 60, color: heat, count: 61, marks: [50.0 / 60, 55.0 / 60]).padding(.vertical, 10); limits }
                    Reading(metric: .clock) { sheet = .metric($0) }
                    if let lo = s?.cpu.minMHz, lo == s?.cpu.maxMHz { Line("Clock range", "Held at \(Say.number(lo / 1000, 1)) GHz", note: pi.drive == "sd" ? "On purpose, this system is made to save energy" : nil) }
                    else { Line("Clock range", s?.cpu.minMHz.flatMap { lo in s?.cpu.maxMHz.map { "\(Say.number(lo / 1000, 1)) to \(Say.number($0 / 1000, 1)) GHz" } }, note: ["schedutil", "ondemand"].contains(s?.cpu.governor) ? "Fast only while there is work, otherwise it rests" : s?.cpu.governor == "performance" ? "Held at full speed, which empties the cells sooner" : nil) }
                    Reading(metric: .load) { sheet = .metric($0) }
                    Reading(metric: .fan) { sheet = .metric($0) }
                }
            }
            Chapter(title: "Memory and drive") {
                if let m = s?.memory, let total = m.total, total > 0 {
                    bar(title: "Memory", value: (m.used ?? 0) / total, second: (m.cached ?? 0) / total, says: m.used.map { "\(Say.bytes($0)) of \(Say.bytes(total)) in use" } ?? "No reading", note: m.cached.map { "\(Say.bytes($0)) more holds files to be fast, and is given back when needed" }) { sheet = .metric(.memory) }
                }
                if let d = s?.disk, let total = d.total, let free = d.free, total > 0 {
                    bar(title: d.label ?? "Drive", value: (total - free) / total, second: 0, says: "\(Say.bytes(free)) free of \(Say.bytes(total))", note: d.readBps == nil && d.writeBps == nil ? nil : max(d.readBps ?? 0, d.writeBps ?? 0) < 1000 ? "Nothing being read or written" : "Reading \(Say.rate(d.readBps)), writing \(Say.rate(d.writeBps))", tap: nil)
                }
            }
            Chapter(title: "Network") {
                VStack(spacing: 0) {
                    Line("Connected by", s?.network?.interface.map { $0.hasPrefix("wl") ? "Wi-Fi" : "Ethernet" }, note: s?.network?.interface)
                    if let dbm = s?.network?.signalDbm { Line("Signal", "\(Say.number(dbm)) dBm", note: dbm > -60 ? "Strong" : dbm > -70 ? "Good" : dbm > -80 ? "Weak" : "Very weak") }
                    Line("Coming in", Say.rate(s?.network?.rxBps)); Line("Going out", Say.rate(s?.network?.txBps))
                    Line("Tailscale", s?.network?.tailscale.map { $0 ? "On" : "Off" })
                }
            }
            if let list = s?.processes, !list.isEmpty {
                Chapter(title: "Busiest programs") {
                    VStack(spacing: 10) {
                        ForEach(Array(list.prefix(6).enumerated()), id: \.offset) { _, p in
                            HStack(spacing: 12) {
                                let large = type.isAccessibilitySize // no room for the marks
                                Text(p.name).lineLimit(1).frame(minWidth: large ? 0 : wide, maxWidth: large ? .infinity : wide, alignment: .leading)
                                if !large { Ticks(value: p.cpu, count: 30).frame(height: 10) }
                                Text(Say.percent(p.cpu * 100, 1)).font(.note).fixedSize().frame(minWidth: large ? 0 : shares, alignment: .trailing)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    Text("Share of all four cores together.").font(.footnote).foregroundStyle(Color.ink3)
                }
            }
            FirmwareChapter(flags: s?.cpu.firmwareFlags, bootedAt: s?.node.bootedAt)
            Chapter(title: "This Pi") {
                VStack(spacing: 0) {
                    TimelineView(.everyMinute) { _ in Line("Running for", s?.node.bootedAt.map { Say.span(pi.asOf - $0) }, note: s?.node.bootedAt.map { "Started \(Say.moment($0))" }) }
                    if let way = pi.drive.flatMap(Way.init) {
                        Button { sheet = .ways } label: { HStack { Line("Mode", way.mode, note: "Runs from the \(way.title)"); Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.ink3).accessibilityHidden(true) }.contentShape(.rect) }.buttonStyle(.plain).accessibilityHint("Explains the two ways to run")
                    }
                    Line("Model", s?.node.model?.replacingOccurrences(of: "Raspberry ", with: "")); Line("System", s?.node.os); Line("Kernel", s?.node.kernel)
                }
            }
        }
    }

    private var heat: Color { let t = pi.snapshot?.cpu.temperatureC ?? 0; return t >= 80 ? .coral : t >= 72 ? .amber : .ink }
    private var headline: String {
        guard let c = pi.snapshot?.cpu else { return "No reading yet" }
        if let f = c.firmwareFlags, let w = Firmware.allCases.first(where: { $0.now(f) }) { return w.title }
        if let t = c.temperatureC, t >= 72 { return "Working hot" }
        guard let l = c.load, !l.isEmpty else { return "No reading of the cores" }
        return pace
    }
    /// The last 15 seconds, and a gap between going up and coming down so the word does not flicker.
    private func judge() {
        let last = pi.cores.prefix(15), mean = last.reduce(0) { $0 + $1.sum() / 4 } / Float(max(last.count, 1))
        pace = mean > 0.72 || (pace == "Working hard" && mean > 0.66) ? "Working hard" : mean > 0.28 || (pace != "Taking it easy" && mean > 0.22) ? "Busy" : "Taking it easy"
    }
    private var limits: some View {
        HStack { Text("30°"); Spacer(); Text("slows at 80° and 85°") }.font(.caption2.monospaced()).foregroundStyle(Color.ink3).padding(.bottom, 6).accessibilityHidden(true)
    }
    private func bar(title: String, value: Double, second: Double, says: String, note: String?, tap: (() -> Void)?) -> some View {
        let row = VStack(alignment: .leading, spacing: 7) {
            type.row { Text(title).foregroundStyle(Color.ink2); if !type.isAccessibilitySize { Spacer() }; Text(says).font(.value) }
            Ticks(value: value, second: second, count: 72)
            if let note { Text(note).font(.footnote).foregroundStyle(Color.ink3).multilineTextAlignment(.leading) }
        }
        .contentShape(.rect)
        return Group { if let tap { Button(action: tap) { row }.buttonStyle(.plain) } else { row } }.accessibilityElement(children: .combine)
    }
}

/// The names hang from the far edge of the relief, the way the numbers of Overview hang from the stack.
private struct CoreNames: View {
    var second: Int?
    @Environment(Pi.self) private var pi
    @Environment(\.board) private var board
    @State private var arrived = false
    private static let places = [V2(176, 84), V2(237, 102), V2(299, 120), V2(360, 138)]

    var body: some View {
        let spots = Self.places.map { Shot.system.spot($0, board) }, top = 418 * Shot.fit(board)
        ZStack(alignment: .topLeading) {
            ForEach(0..<4, id: \.self) { i in
                let v = second.flatMap { $0 < pi.cores.count ? Double(pi.cores[$0][i]) : nil } ?? pi.snapshot?.cpu.load.flatMap { i < $0.count ? $0[i] : nil }
                VStack(alignment: .leading, spacing: 1) {
                    Text(Say.percent(v.map { $0 * 100 })).font(.system(.callout, weight: .medium).monospacedDigit()).contentTransition(.numericText())
                    Text("Core \(i + 1)").font(.caption).foregroundStyle(Color.ink2)
                }
                .fixedSize().frame(width: 0, height: 0, alignment: .leading)
                .offset(x: spots[i].x - 20 + 6, y: spots[i].y - top)
                .accessibilityElement(children: .combine)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .opacity(arrived ? 1 : 0).animation(.smooth(duration: 0.3), value: arrived)
        .task {
            try? await Task.sleep(for: .seconds(0.7)); if Task.isCancelled { return }
            arrived = true
            let leaders = spots.enumerated().map { i, p in (piece: Piece.board, offset: V3([-31.9, -10.6, 10.6, 31.9][i], Twin.landscape + 1, -28), label: V2(Float(p.x), Float(p.y)), side: Float(1)) }
            Stage.shared.perform { $0.leaders = leaders; $0.point(true) }
        }
        .onDisappear { arrived = false }
    }
}
