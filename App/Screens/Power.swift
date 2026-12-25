import SwiftUI

/// Where the power comes from, how full the pack is, and every reading that led here.
struct Power: View {
    @Binding var sheet: Root.Sheet?
    @Environment(Pi.self) private var pi
    @State private var span: Span?
    @State private var history: History?
    @State private var problem: String?
    @State private var cursor: Int?
    @State private var lock: String?
    @State private var under = 0.0                  // percent under the finger while it runs along the cells
    @State private var replay: Task<Void, Never>?
    @Environment(\.dynamicTypeSize) private var type

    private static let fields = ["socPct", "packV", "external", "temperatureC", "watts"]
    private var shown: Span { span ?? (pi.charge.map { pi.piNow - $0.startedAt < 86_400 } == true ? .run : .six) }

    var body: some View {
        Page(clear: 412, touch: StageTouch(slid: slide, rail: 256...378)) {
            figures.padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 10) {
                Picker("How far back", selection: Binding(get: { shown }, set: { span = $0 })) {
                    ForEach(Span.allCases.filter { $0 != .run || pi.charge != nil }) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Group {
                    if let history, ["socPct", "packV"].contains(where: { history.fields[$0]?.contains { $0 != nil } == true }) {
                        Timeline(history: history, series: shown == .run ? Timeline.Series.whole : [.init(.charge, .mint, fitting: history), .init(.pack, .ink.opacity(0.75), fitting: history)], events: pi.events, cursor: $cursor).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    } else { Text(problem ?? (history == nil ? "Asking the Pi" : "No reading in this stretch")).font(.note).foregroundStyle(Color.ink3).frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
                .frame(height: 230).padding(.top, 26)
                HStack(spacing: 14) {
                    ForEach(fed, id: \.0) { key($0.0, $0.1) }
                    key("Pack voltage", .ink.opacity(0.75))
                }
                Text(pi.past == nil ? "\(history.map { "\($0.t.count) real readings. " } ?? "")Slide along them and the drawing goes back to that moment." : "You are looking at the past. Let go to come back.").font(.footnote).foregroundStyle(pi.past == nil ? Color.ink3 : .amber)
                    .lineLimit(type.isAccessibilitySize ? 5 : 2, reservesSpace: true)
            }
            words.padding(.top, 26)
            if let run = pi.charge { RunRuler(run: run).dynamicTypeSize(...DynamicTypeSize.accessibility1) }
            now
            protection
            firmware
        }
        .task(id: shown) { await load() }
        .onChange(of: cursor) { _, i in pi.past = i.flatMap(moment) }
        .onDisappear { replay?.cancel(); cursor = nil; pi.past = nil }
    }

    /// The charge wears the colour of whatever fed the pack at that moment.
    private var fed: [(String, Color)] {
        let on = Set((history?.fields["external"] ?? []).compactMap { $0.map { $0 > 0.5 } })
        return on.count == 2 ? [("Charge on the adapter", .mint), ("On the cells", .cell)] : [("Charge", on.first == false ? .cell : .mint)]
    }

    // MARK: The cells are a slider too

    /// Asks when the pack first held this much.
    private func slide(_ dx: CGFloat, _ state: UIGestureRecognizer.State) {
        guard let soc = history?.fields["socPct"], let now = pi.snapshot?.power.socPct else { return }
        switch state {
        case .began: replay?.cancel(); under = pi.past?.soc ?? now
        case .changed:
            let to = min(now, max(0, under + dx / 2.2))     // a cell is 220 points long
            if Int(to / 10) != Int(under / 10) || (to == now && under < now) { Feel.edge() } else if Int(to) != Int(under) { Feel.tick(0.25) }
            under = to
            cursor = to == now ? nil : soc.firstIndex { ($0 ?? -1) >= to }
        default: play(from: cursor, to: soc.count - 1)
        }
    }
    /// Every stored reading between that moment and now, in 0.7 seconds.
    private func play(from a: Int?, to b: Int) {
        replay = Task {
            if let a, a < b { for k in 1...42 { cursor = a + (b - a) * k / 42; try? await Task.sleep(for: .milliseconds(16)); if Task.isCancelled { return } } }
            cursor = nil
        }
    }

    // MARK: The state in words

    private var live: Bool { pi.link == .live }
    /// What the gauge says. It follows the finger into the past.
    private var figures: some View {
        let p = pi.snapshot?.power, past = pi.past, soc = past.map(\.soc) ?? p?.socPct, volts = past.map(\.volts) ?? p?.packV
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { sheet = .metric(.charge) } label: { Numeral(value: soc, size: 56) }.accessibilityLabel("Charge").accessibilityValue(soc.map { Say.charge($0) + "%" } ?? "No reading")
            Spacer(minLength: 0)
            if let past { Text(Say.moment(past.at)).font(.note).foregroundStyle(Color.amber) }
            Button { sheet = .metric(.pack) } label: { Text(volts.map { Say.number($0, 2) + " V" } ?? "No reading").font(.numeral(30)).contentTransition(.numericText()).opacity(live || past != nil ? 1 : 0.6) }.accessibilityLabel("Pack voltage").accessibilityValue(volts.map { Say.number($0, 2) + " V" } ?? "No reading")
        }
        .buttonStyle(.plain)
    }
    private var words: some View {
        let p = pi.snapshot?.power, past = pi.past, external = past.map(\.external) ?? p?.external, word = live && past == nil ? "is" : "was"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: external == true ? "powerplug.fill" : external == false ? "minus.plus.batteryblock" : "questionmark.circle").foregroundStyle(external == true ? Color.mint : external == false ? .cell : .ink3).accessibilityHidden(true)
                Text(external == true ? "The adapter \(word) connected" : external == false ? "The adapter \(word) not connected" : "Nobody knows if the adapter \(word) connected").font(.headline)
            }
            TimelineView(.everyMinute) { _ in
                VStack(alignment: .leading, spacing: 2) {
                    if let p, let at = pi.snapshot?.capturedAt {
                        Text(p.inputSince.map { "For \(Say.span(pi.asOf - $0)), since \(Say.moment($0))" } ?? "The Pi did not see when it changed")
                        if live {
                            if let t = p.trend { Text((abs(t.pctPerHour) < 0.05 ? "Steady" : "\(t.pctPerHour > 0 ? "Rising" : "Falling") \(Say.number(abs(t.pctPerHour), 1)) points an hour") + ", measured over the last \(Say.span(t.spanS))") }
                            Text(Outlook(p, now: pi.piNow).sentence)
                        } else { Text("Last reading at \(Say.moment(at))"); Text("What happened since is not known") }
                    }
                }
                .font(.subheadline).foregroundStyle(live ? Color.ink2 : .ink)
            }
            .opacity(past == nil ? 1 : 0) // these are about now, and keep their place while the finger is in the past
            if Follow.shared.on || (live && Follow.shared.allowed) { follow.padding(.top, 12) }
        }
    }

    private var follow: some View {
        let on = Follow.shared.on
        return VStack(alignment: .leading, spacing: 8) {
            Button { Feel.tick(0.6); if on { Task { await Follow.shared.end() } } else if let p = pi.peek { do { try Follow.shared.begin(p); lock = nil } catch { lock = "iOS did not allow it" } } } label: {
                Label(on ? "Take it off the Lock Screen" : "Keep it on the Lock Screen", systemImage: on ? "lock.slash" : "lock.iphone").font(.subheadline.weight(.medium)).padding(.horizontal, 4).padding(.vertical, 3)
            }
            .buttonStyle(.glass)
            if let lock { Text(lock).font(.footnote).foregroundStyle(Color.amber) }
            else if on { Text("It changes whenever the phone talks to the Pi and always says when that was. iOS takes it away after eight hours.").font(.footnote).foregroundStyle(Color.ink3) }
        }
    }

    private var now: some View {
        let p = pi.snapshot?.power
        return Chapter(title: "Reaching the Pi") {
            VStack(spacing: 0) {
                Reading(metric: .rail) { sheet = .metric($0) }
                Reading(metric: .watts) { sheet = .metric($0) }
                Line("Power budget set in the Pi", p?.declaredSupplyMA.map { Say.number($0 / 1000, 1) + " A" }, note: "A setting, not a measurement")
            }
            if let rails = p?.rails?.filter({ $0.watts != nil }).sorted(by: { $0.watts! > $1.watts! }), let top = rails.first?.watts, top > 0 {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(rails.prefix(8)) { r in
                        HStack(spacing: 12) {
                            let large = type.isAccessibilitySize // no room for the marks
                            Text(Self.rail(r.name)).font(.footnote).foregroundStyle(Color.ink2).frame(minWidth: large ? 0 : 128, maxWidth: large ? .infinity : 128, alignment: .leading).lineLimit(1).minimumScaleFactor(0.8)
                            if !large { Ticks(value: r.watts! / top, count: 34).frame(height: 10) }
                            Text(Say.number(r.watts, 2) + " W").font(.note).fixedSize().frame(minWidth: large ? 0 : 58, alignment: .trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Text("Measured by the Pi's own power chip. The USB ports, the fan and the losses on the way are not in it.").font(.footnote).foregroundStyle(Color.ink3)
            }
        }
    }
    static func rail(_ name: String) -> String {
        ["VDD_CORE": "Processor cores", "3V3_SYS": "3.3 V parts", "1V8_SYS": "1.8 V parts", "DDR_VDD2": "Memory", "DDR_VDDQ": "Memory lines", "1V1_SYS": "1.1 V parts", "0V8_SW": "0.8 V parts", "0V8_AON": "Always on", "3V7_WL_SW": "Radio", "HDMI": "Screens", "3V3_DAC": "Analog", "3V3_ADC": "Sensors"][name] ?? name
    }

    private var protection: some View {
        let p = pi.snapshot?.power
        return Chapter(title: "Low battery protection") {
            HStack(spacing: 10) {
                Image(systemName: p?.protection == "armed" ? "checkmark.shield" : p?.protection == "off" ? "exclamationmark.shield.fill" : "questionmark.circle").font(.title2).foregroundStyle(p?.protection == "off" ? Color.amber : p?.protection == nil ? .ink3 : .ink).accessibilityHidden(true)
                Text(p?.protection == "armed" ? "Armed" : p?.protection == "off" ? "Off" : "Unknown").font(.headline)
            }
            Text(p?.protection == nil ? "The Pi did not say if its protection runs." : p?.protection == "off" ? "Nothing shuts the Pi down when the cells run low. This app cannot turn it on." : "A separate program on the Pi shuts it down cleanly when it runs on the cells and they stay \(p?.protectionV.map { "below \(Say.number($0, 2)) V" } ?? "too low"). It does not need this app and this app cannot turn it off.").font(.subheadline).foregroundStyle(Color.ink2)
        }
    }

    private var firmware: some View { FirmwareChapter(flags: pi.snapshot?.cpu.firmwareFlags, bootedAt: pi.snapshot?.node.bootedAt) }

    private func key(_ t: String, _ c: Color) -> some View { HStack(spacing: 6) { Circle().fill(c).frame(width: 6, height: 6); Text(t).font(.caption).foregroundStyle(Color.ink2) } }

    // MARK: Data

    private func load() async {
        cursor = nil; history = nil
        while !Task.isCancelled {
            var pause = shown == .run || shown == .hour ? 15.0 : 60
            do {
                let to = pi.asOf
                if shown == .run {
                    await pi.refreshCharge()
                    if let run = pi.charge { var h = run.asHistory(now: to), boots = pi.events.filter { $0.kind == "boot" }.map(\.at)
                        if let at = pi.snapshot?.node.bootedAt, !boots.contains(where: { abs($0 - at) < 60 }) { boots.append(at) } // the present start can be older than the events kept here
                        h.boots = boots; history = h
                    }
                } else { history = try await pi.history(from: to - shown.seconds, to: to, fields: Self.fields) }
                problem = nil
            } catch { pause = 3; if history == nil { problem = Pi.explain(error) } }
            try? await Task.sleep(for: .seconds(pause))
        }
    }
    private func moment(_ i: Int) -> Pi.Past? {
        guard let h = history, i < h.t.count else { return nil }
        func v(_ k: String) -> Double? { h.fields[k]?[i] }
        return .init(at: h.t[i], soc: v("socPct"), volts: v("packV"), external: v("external").map { $0 > 0.5 }, temperature: v("temperatureC"), watts: v("watts"))
    }
}

extension ChargeRun {
    /// The most the gauge has read, and when it first did.
    var top: (pct: Double, at: Double)? {
        var best: (pct: Double, at: Double)?
        for (at, v) in zip(t, socPct) { if let v, v > best?.pct ?? -1 { best = (v, at) } }
        return best
    }
    /// The charger can finish before the gauge says 100. Then the highest reading is what there is to tell.
    func settled(_ now: Double) -> (pct: Double, at: Double)? { complete ? nil : top.flatMap { $0.pct >= 90 && now - $0.at > 900 ? $0 : nil } }

    /// The timed run's own readings, with the silences between them kept. It ends at the first 100%, or an hour after it stopped rising.
    func asHistory(now: Double) -> History {
        let now = min(now, settled(now).map { $0.at + 3600 } ?? now), kept = t.prefix { $0 <= now || over }.count
        let t = Array(t.prefix(kept)), socPct = Array(socPct.prefix(kept)), packV = Array(packV.prefix(kept))
        let steps = zip(t, t.dropFirst()).map { $1 - $0 }.sorted(), usual = steps.isEmpty ? 15 : steps[steps.count / 2]
        let edge = [startedAt] + t + (over ? [] : [now])
        let gaps = zip(edge, edge.dropFirst()).filter { $1 - $0 > max(usual * 4, 60) }.map { [$0, $1] }
        return History(from: startedAt - 60, to: over ? (t.last ?? now) + 60 : max(now, t.last ?? now), every: usual, t: t, fields: ["socPct": socPct, "packV": packV, "external": t.map { _ in disconnects == 0 ? 1 : nil }], gaps: gaps, boots: nil, extremes: nil)
    }
}

/// The charge from empty to full as a ruler of time. Marks are measured moments, the part that has not happened is left blank.
struct RunRuler: View {
    var run: ChargeRun
    @Environment(Pi.self) private var pi
    @ScaledMetric(relativeTo: .caption2) private var unit = 1.0

    var body: some View {
        Chapter(title: run.over ? "The timed charge" : "Timing this charge") {
            let top = run.settled(pi.asOf)
            let elapsed = run.complete ? (run.firstFull?.elapsedS ?? run.elapsedS) : top.map { $0.at - run.startedAt } ?? max(run.elapsedS, pi.snapshot?.charge?.elapsedS ?? 0)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Say.span(elapsed)).font(.numeral(34)).contentTransition(.numericText())
                    Text(run.complete ? "from 0% to the first 100%" : top.map { "from 0% to \(Say.charge($0.pct))%" } ?? "since it started at 0%").foregroundStyle(Color.ink2)
                }
                ruler(elapsed).frame(height: 62 * unit)
            }
            VStack(spacing: 0) {
                Line("Started", Say.moment(run.startedAt) + (run.t.first.map { $0 - run.startedAt < 60 } == true ? run.packV.first.flatMap(\.self).map { ", at \(Say.number($0, 3)) V" } ?? "" : ""))
                if let top { Line("Highest reading", "\(Say.charge(top.pct))%, at \(Say.moment(top.at))", note: "It has not risen since. Only the gauge can say 100%, and it has not.") }
                Line("First 100%", run.firstFull.map { "\(Say.moment($0.at)), after \(Say.span($0.elapsedS))" } ?? "Not yet")
                Line("Readings", "\(run.samples)", note: Self.quality(run) + (run.over && !run.complete ? ". The recorder has stopped" : ""))
            }
        }
    }

    static func quality(_ r: ChargeRun) -> String {
        func n(_ v: Int, _ one: String, _ many: String) -> String? { v == 0 ? nil : "\(v) \(v == 1 ? one : many)" }
        let seen = r.asHistory(now: r.t.last ?? 0).gaps, holes = max(r.gaps, seen.count)
        let bad = [n(holes, "gap", "gaps").map { g in seen.last.map { g + (holes == 1 ? " at " : ", the last at ") + Say.clock($0[0]) } ?? g }, n(r.errors, "error", "errors")].compactMap(\.self)
        return (bad.isEmpty ? "None missing" : bad.formatted(.list(type: .and))) + (r.disconnects == 0 ? ", the adapter was in at every reading" : ", the adapter came out \(r.disconnects == 1 ? "once" : "\(r.disconnects) times")")
    }

    private func ruler(_ elapsed: Double) -> some View {
        let end = run.over ? elapsed : max(elapsed * 1.18, 3600)
        return Canvas { c, size in
            let y = 28 * unit
            func x(_ s: Double) -> CGFloat { CGFloat(s / end) * size.width }
            let steps: [Double] = [300, 600, 900, 1800, 3600, 7200], step: Double = steps.first(where: { Double(size.width) * $0 / end >= 62 * unit }) ?? 14_400
            var t = 0.0
            while t <= end {
                let hour = t.truncatingRemainder(dividingBy: 3600) == 0
                c.fill(Path(CGRect(x: x(t), y: y, width: 0.75, height: hour ? 9 : 5)), with: .color(t <= elapsed ? .ink2 : .ink3.opacity(0.5)))
                if t > 0, x(t) < size.width - 14 { c.draw(Text(t < 3600 ? "\(Int(t / 60)) min" : Say.span(t)).font(.caption2.monospaced()).foregroundStyle(Color.ink3), at: .init(x: x(t), y: y + 13), anchor: .top) }
                t += step
            }
            c.fill(Path(CGRect(x: 0, y: y - 1, width: x(elapsed), height: 2)), with: .color(.mint))
            c.stroke(Path { $0.move(to: .init(x: x(elapsed), y: y)); $0.addLine(to: .init(x: size.width, y: y)) }, with: .color(.ink3), style: .init(lineWidth: 1, dash: [2, 4]))
            var last: CGFloat = -99
            for m in run.milestones {
                let at = x(m.elapsedS)
                c.fill(Path(CGRect(x: at - 0.5, y: y - 10, width: 1, height: 10)), with: .color(.mint))
                if at - last > 30 * unit { c.draw(Text("\(Int(m.pct))%").font(.caption2.weight(.medium).monospaced()).foregroundStyle(Color.ink), at: .init(x: at, y: y - 12), anchor: .bottom); last = at }
            }
            c.fill(Path(ellipseIn: CGRect(x: x(elapsed) - 4, y: y - 4, width: 8, height: 8)), with: .color(.mint))
        }
        .accessibilityElement()
        .accessibilityLabel("Milestones")
        .accessibilityValue(run.milestones.map { "\(Int($0.pct)) percent after \(Say.span($0.elapsedS))" }.joined(separator: ", "))
    }
}

/// What the firmware is complaining about, now and since the Pi started.
struct FirmwareChapter: View {
    var flags: Int?, bootedAt: Double?
    @State private var open = Taste.shared.developer
    var body: some View {
        Chapter(title: "Warnings from the firmware") {
            if let flags {
                let any = Firmware.allCases.filter { $0.now(flags) || $0.sinceBoot(flags) }
                if any.isEmpty { Label("None now and none since the Pi started" + (bootedAt.map { ", \(Say.moment($0))" } ?? ""), systemImage: "checkmark").foregroundStyle(Color.ink2) }
                ForEach(any) { f in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack { Text(f.title).font(.headline); Spacer(); Text(f.now(flags) ? "Now" : "Earlier, since it started").font(.note).foregroundStyle(f.now(flags) ? Color.amber : .ink2) }
                        Text(f.meaning).font(.subheadline).foregroundStyle(Color.ink2)
                    }
                    .accessibilityElement(children: .combine)
                }
                DisclosureGroup(isExpanded: $open) { Line("get_throttled", "0x" + String(flags, radix: 16), note: "The low four bits are now, bits 16 to 19 are since the last start") } label: { Text("Raw value").frame(minHeight: 44) }.onChange(of: Taste.shared.developer) { open = $1 }.font(.subheadline).tint(Color.ink2).foregroundStyle(Color.ink2)
            } else { Text("The firmware did not answer").foregroundStyle(Color.ink3) }
        }
    }
}
