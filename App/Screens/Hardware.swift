import SwiftUI

/// The 40 pins, everything on USB, and what the app understands about each thing.
struct Hardware: View {
    @Environment(Pi.self) private var pi
    @State private var pin: Int? = UserDefaults.standard.integer(forKey: "pin") > 0 ? UserDefaults.standard.integer(forKey: "pin") : 31 // the adapter line
    @State private var turned = UserDefaults.standard.bool(forKey: "turned")
    @State private var travel: CGFloat = 0

    var body: some View {
        Page(clear: 352, touch: touch) {
            card.background(alignment: .top) {
                LinearGradient(stops: [.init(color: .paper.opacity(0), location: 0), .init(color: .paper.opacity(0.93), location: 0.24), .init(color: .paper.opacity(0.93), location: 0.8), .init(color: .paper.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 440).padding(.horizontal, -20).offset(y: -96).allowsHitTesting(false).accessibilityHidden(true)
            }
            if let pins = pi.devices?.header {
                PinMap(pins: pins, selected: pin, turned: turned) { select($0) }.padding(.top, 18)
                HStack(spacing: 14) {
                    legend("5 V and 3.3 V", .power); legend("Ground", .ground); legend("X1202", .claimed); legend("In use or kept", .taken); legend("Free", .free)
                }
                .padding(.top, 12).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            if let d = pi.devices {
                Chapter(title: "Plugged into USB") {
                    if d.usb.isEmpty { Text("Nothing is plugged in").foregroundStyle(Color.ink2) }
                    VStack(alignment: .leading, spacing: 0) { ForEach(tree(d.usb), id: \.0.id) { usb, depth in USBRow(usb: usb, depth: depth) } }
                }
                Chapter(title: "What the app understands") {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(d.adapters) { AdapterRow(adapter: $0) }
                        Text(d.hat.map { "The board on top introduces itself as \($0.product ?? "unknown")." } ?? "No board on the 40 pins introduces itself. The X1202 cannot, so the Pi was told about it.").font(.footnote).foregroundStyle(Color.ink3)
                    }
                }
                Text("Looked at \(Say.moment(d.at)).").font(.footnote).foregroundStyle(Color.ink3).padding(.top, 22)
            } else {
                Text(pi.link == .live ? "Asking the Pi what is connected" : "Needs the Pi to answer").foregroundStyle(Color.ink2).padding(.top, 30)
            }
        }
        .onAppear { if let pin { show(pin) } }
        .onChange(of: turned) { if let pin { show(pin) } else { select(1) } }
    }

    // MARK: Moving along the header

    private var touch: StageTouch {
        StageTouch(mode: .sideways, tapped: { _, p in
            let at = V2(Float(p.x), Float(p.y))
            Stage.shared.perform { scene in let n = scene.pin(near: at); Task { @MainActor in if let n { select(n) } } }
        }, slid: { dx, state in
            if state == .began { travel = 0; if pin == nil { select(1) } }
            travel += dx
            let step: CGFloat = 17
            while abs(travel) >= step {
                // Seen from behind, the first pins are on the right.
                let forward = (travel < 0) == turned
                travel -= travel < 0 ? -step : step
                select(min(40, max(1, (pin ?? 1) + (forward ? 2 : -2))))
            }
        })
    }
    private func select(_ n: Int) {
        guard n != pin else { return }
        pin = n
        Feel.tick([3, 5, 31, 36].contains(n) ? 0.9 : 0.45)
        show(n)
    }
    private func show(_ n: Int) { let t = turned; Stage.shared.perform { $0.go(to: .pin(n, turned: t)) } }

    // MARK: One pin

    private var card: some View {
        let p = pi.devices?.header.first { $0.pin == pin }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(p?.name ?? "40 pins").font(.numeral(40)).contentTransition(.numericText())
                Spacer()
                Button { turned.toggle() } label: { Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90").font(.body.weight(.medium)).frame(width: 30, height: 30) }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("Look from the other side")
            }
            ViewThatFits(in: .horizontal) { HStack(spacing: 14) { facts(p) }; LazyVGrid(columns: [.init(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 8) { facts(p) } }
            // The map below must not move under the finger, so the longest sentence always keeps its place.
            ZStack(alignment: .topLeading) {
                Text((pi.devices?.header ?? []).map(sentence).max { $0.count < $1.count } ?? "").hidden()
                Text(p.map(sentence) ?? "Slide along the drawing or tap a pin.").foregroundStyle(Color.ink2)
            }
            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
        .animation(.smooth(duration: 0.25), value: pin)
        .accessibilityRepresentation {
            Text("Pin").accessibilityElement().accessibilityLabel("Pin").accessibilityValue(p.map { "\($0.pin), \($0.name), \(sentence($0))" } ?? "None chosen")
                .accessibilityAdjustableAction { select(min(40, max(1, (pin ?? 0) + ($0 == .increment ? 1 : -1)))) }
                .accessibilityAction(named: "Look from the other side") { turned.toggle() }
        }
    }
    @ViewBuilder private func facts(_ p: Devices.Pin?) -> some View {
        if let p {
            fact("Pin", "\(p.pin)")
            if let b = p.bcm { fact("BCM", "\(b)") }
            if let m = p.mode { fact("Mode", m) }
            if let l = p.pull { fact("Pull", l) }
            if let v = p.level, let at = pi.devices?.at { fact("Level at \(Say.clock(at))", v == 1 ? "high" : "low") }
        } else { fact("Pin", "1").hidden() }
    }
    private func fact(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(k).font(.caption2).foregroundStyle(Color.ink3); Text(v).font(.system(.callout, design: .monospaced)).foregroundStyle(Color.ink) }
    }
    private func sentence(_ p: Devices.Pin) -> String {
        if p.claim != nil { return "In use by the X1202. " + (p.note.map { $0.hasSuffix(".") ? $0 + " " : $0 + ". " } ?? "") + "This app never writes to it." }
        switch p.kind {
        case "power": return p.name == "5V" ? "Straight from the 5 V that feeds the Pi. It has no switch and no fuse for you." : "3.3 V made by the Pi, for small sensors."
        case "ground": return "Ground. The return path for everything you connect."
        case "id": return "Kept for boards that introduce themselves. Leave it alone."
        default: return p.consumer.map { "In use by \($0)." } ?? (p.free == true ? "Free. Nothing on the Pi is using it. It takes 3.3 V, never 5 V." : p.mode.map { "Set to \($0) by the Pi. Leave it alone." } ?? "The Pi did not say if something uses it.")
        }
    }
    private func legend(_ t: String, _ k: PinMap.Look) -> some View { HStack(spacing: 6) { PinMap.Dot(look: k).frame(width: 9, height: 9); Text(t).font(.caption2).foregroundStyle(Color.ink2) } }

    private func tree(_ all: [Devices.USB]) -> [(Devices.USB, Int)] {
        func below(_ parent: String?, _ depth: Int) -> [(Devices.USB, Int)] { all.filter { $0.parent == parent }.flatMap { [($0, depth)] + below($0.path, depth + 1) } }
        let roots = below(nil, 0), seen = Set(roots.map(\.0.path))
        return roots + all.filter { !seen.contains($0.path) }.map { ($0, 0) } // a parent the Pi did not list must not hide its child
    }
}

/// The header as it is printed on the board. Two rows of twenty, tap or slide.
struct PinMap: View {
    enum Look { case power, ground, claimed, taken, free }
    var pins: [Devices.Pin], selected: Int?, turned: Bool
    var tapped: (Int) -> Void

    var body: some View {
        GeometryReader { g in
            let step = g.size.width / 20
            VStack(spacing: 5) {
                ForEach(turned ? [1, 0] : [0, 1], id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(turned ? Array(0..<20) : Array((0..<20).reversed()), id: \.self) { col in
                            let n = col * 2 + 1 + row
                            Dot(look: look(n)).frame(width: 11, height: 11)
                                .frame(width: step, height: 24)
                                .overlay(alignment: turned ? .bottom : .top) { if n == 1 { Text("1").font(.system(size: 9, design: .monospaced)).foregroundStyle(Color.ink2).offset(y: turned ? 10 : -10) } }
                                .background { if n == selected { RoundedRectangle(cornerRadius: 7).stroke(Color.ink, lineWidth: 1.5).frame(width: step - 1, height: 22) } }
                        }
                    }
                }
            }
            .contentShape(.rect)
            .gesture(SpatialTapGesture().onEnded { at($0.location, step) }.exclusively(before: DragGesture(minimumDistance: 14).onChanged { at($0.location, step) })) // the page still scrolls
        }
        .frame(height: 53)
        .accessibilityHidden(true) // the card above moves through the pins one by one
    }
    private func at(_ p: CGPoint, _ step: CGFloat) {
        let c = min(19, max(0, Int(p.x / step))), r = p.y < 26 ? 0 : 1
        tapped((turned ? c : 19 - c) * 2 + 1 + (turned ? 1 - r : r))
    }
    private func look(_ n: Int) -> Look {
        guard let p = pins.first(where: { $0.pin == n }) else { return .free }
        return p.claim != nil ? .claimed : p.kind == "power" ? .power : p.kind == "ground" ? .ground : p.free == true ? .free : .taken
    }
    struct Dot: View {
        var look: Look
        var body: some View {
            switch look {
            case .power: Circle().fill(Color.ink)
            case .ground: Circle().strokeBorder(Color.ink3, lineWidth: 1.5)
            case .claimed: RoundedRectangle(cornerRadius: 2.5).fill(Color.mint)
            case .taken: RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.ink2, lineWidth: 1.5)
            case .free: Circle().fill(Color.ink.opacity(0.34)).scaleEffect(0.62)
            }
        }
    }
}

struct USBRow: View {
    var usb: Devices.USB, depth: Int
    @State private var open = Taste.shared.developer
    var body: some View {
        Button { withAnimation(.smooth(duration: 0.3)) { open.toggle() } } label: {
            HStack(alignment: .top, spacing: 10) {
                if depth > 0 { Path { p in p.move(to: .init(x: 6, y: -14)); p.addLine(to: .init(x: 6, y: 11)); p.addLine(to: .init(x: 16, y: 11)) }.stroke(Color.ink3, lineWidth: 1).frame(width: 16, height: 22).padding(.leading, CGFloat(depth - 1) * 20) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(usb.product ?? usb.classes?.first ?? "Unnamed device").font(.body.weight(.medium))
                        Spacer(minLength: 8)
                        Text(usb.port ?? "").font(.note).foregroundStyle(Color.ink2)
                        More(open: open)
                    }
                    Text([usb.vendor, usb.product == nil ? nil : usb.classes?.joined(separator: " and "), usb.mbps.map { $0 >= 1000 ? "\(Say.number($0 / 1000)) Gb per s" : "\(Say.number($0, $0 < 10 ? 1 : 0)) Mb per s" }].compactMap(\.self).joined(separator: ", ")).font(.subheadline).foregroundStyle(Color.ink2)
                    if usb.role == "boot" { Label("The Pi starts from this drive. Do not unplug it while it runs.", systemImage: "lock").font(.footnote).foregroundStyle(Color.ink2) }
                    if open { Text([usb.vid.flatMap { v in usb.pid.map { "\(v) \($0)" } }, usb.drivers?.joined(separator: " "), usb.path].compactMap(\.self).joined(separator: "   ")).font(.note).foregroundStyle(Color.ink3) }
                }
            }
            .padding(.vertical, 11).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 1 / 3) }
        .accessibilityElement(children: .combine).accessibilityHint(open ? "Hides its identifiers" : "Shows its identifiers")
        .onChange(of: Taste.shared.developer) { open = $1 }
    }
}

/// Says that a row opens.
private struct More: View {
    var open: Bool
    var body: some View { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.ink3).rotationEffect(.degrees(open ? -180 : 0)).accessibilityHidden(true) }
}

/// One accessory. Tapping it says what it measures, which pins it keeps and what this phone may do with it.
struct AdapterRow: View {
    var adapter: Devices.Adapter
    @State private var open = Taste.shared.developer
    @Environment(Pi.self) private var pi
    var body: some View {
        Button { withAnimation(.smooth(duration: 0.3)) { open.toggle() } } label: {
            VStack(alignment: .leading, spacing: 9) {
                summary
                if open {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 5) {
                        ForEach(facts, id: \.0) { k, v in GridRow { Text(k).foregroundStyle(Color.ink3); Text(v).foregroundStyle(Color.ink2) } }
                    }
                    .font(.footnote).multilineTextAlignment(.leading)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine).accessibilityHint(open ? "Hides the details" : "Shows what the app knows about it")
        .onChange(of: Taste.shared.developer) { open = $1 }
    }
    private var facts: [(String, String)] {
        func list(_ v: [String]?) -> String? { v.flatMap { $0.isEmpty ? nil : $0.formatted(.list(type: .and)) } }
        let names = Dictionary(Metric.allCases.map { ($0.field, $0.title.prefix(1).lowercased() + $0.title.dropFirst()) }, uniquingKeysWith: { a, _ in a }).merging(["input": "power source"]) { a, _ in a }
        return [("Health", ["ok": "Working", "degraded": "Not well", "unknown": "Unknown"][adapter.health] ?? adapter.health),
                ("Measures", list(adapter.metrics?.map { names[$0] ?? $0 })),
                ("Keeps pins", list(adapter.claims?.map { $0.replacingOccurrences(of: "pin:", with: "") })),
                ("Commands", list(adapter.actions?.map { id in pi.capabilities?.actions.first { $0.id == id }?.label ?? id })),
                ("This phone may", list(adapter.permissions?.map { ["read": "read it", "control": "send it commands"][$0] ?? $0 })),
                ("Known as", "\(adapter.id), version \(adapter.version)")].compactMap { k, v in v.map { (k, $0) } }
    }
    private var summary: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(adapter.label).font(.body.weight(.medium)).foregroundStyle(adapter.presence == "absent" ? Color.ink2 : .ink)
                if let d = adapter.detail { Text(d).font(.subheadline).foregroundStyle(Color.ink2) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(["detected": "Detected", "configured": "Set up by hand", "absent": "Not there"][adapter.presence] ?? adapter.presence).font(.note).foregroundStyle(adapter.presence == "absent" ? Color.ink3 : .ink)
                if adapter.health == "degraded" { Text("Not well").font(.note).foregroundStyle(Color.amber) }
            }
            More(open: open)
        }
    }
}
