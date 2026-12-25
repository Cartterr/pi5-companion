import SwiftUI

@main
struct PiApp: App {
    @State private var pi = Pi()
    var body: some Scene {
        WindowGroup { Root().environment(pi) }
            .backgroundTask(.appRefresh(Follow.task)) { await Follow.wake() }
    }
}

enum Place: String, Hashable, CaseIterable { case overview, power, system, hardware, control
    var shot: Shot { switch self { case .overview: .overview; case .power: .power; case .system: .system; case .hardware: .hardware; case .control: .control } }
}

/// The drawing is always there. The tabs only move its camera and write on top of it.
struct Root: View {
    @Environment(Pi.self) private var pi
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var place = Place(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .overview
    @State private var sheet: Sheet?

    enum Sheet: Identifiable, Hashable { case metric(Metric), events, device, glance, ways
        var id: String { switch self { case .metric(let m): m.id; case .events: "events"; case .device: "device"; case .glance: "glance"; case .ways: "ways" } }
    }

    var body: some View {
        ZStack {
            StageView().ignoresSafeArea()
            LinearGradient(colors: [.paper.opacity(0.9), .clear], startPoint: .top, endPoint: .bottom).frame(height: 96).frame(maxHeight: .infinity, alignment: .top).ignoresSafeArea().allowsHitTesting(false) // the clock stays readable
            if pi.link == .unpaired {
                Pairing().transition(.opacity)
            } else {
                tabs.opacity(about == nil && sheet != .ways ? 1 : 0).animation(.smooth(duration: 0.3), value: sheet).transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.6), value: pi.link == .unpaired)
        .sheet(item: $sheet) { s in
            switch s {
            case .metric(let m): MetricSheet(metric: m)
            case .events: EventsSheet()
            case .device: DeviceSheet()
            case .glance: GlanceSheet()
            case .ways: WaysSheet(place: $place)
            }
        }
        .tint(pi.link == .live && pi.snapshot?.power.external != nil ? pi.snapshot!.power.tint : .ink)
        #if DEBUG
        .task {
            guard let name = UserDefaults.standard.string(forKey: "sheet") else { return }
            try? await Task.sleep(for: .seconds(0.7))
            sheet = name == "events" ? .events : name == "device" ? .device : name == "glance" ? .glance : name == "ways" || name == "change" ? .ways : Metric(rawValue: name).map(Sheet.metric)
        }
        #endif
        .onChange(of: phase, initial: true) { _, now in
            Stage.shared.run(now == .active || now == .inactive, saving: Taste.shared.saving || ProcessInfo.processInfo.isLowPowerModeEnabled)
            if now == .active { pi.start(); Follow.shared.look() } else if now == .background { pi.stop(); Follow.shared.leave() }
        }
        .onChange(of: place, initial: true) { _, to in
            pi.past = nil
            UserDefaults.standard.set(to.rawValue, forKey: "tab")
            let shot = to.shot
            Stage.shared.perform { $0.go(to: shot); if to == .overview { $0.scrolled(0, turning: true) } else { $0.leaderAlpha.target = .zero } }
        }
        .onChange(of: pi.snapshot, initial: true) { draw(); if pi.link == .live, let p = pi.peek { Follow.shared.tell(p) } }
        .onOpenURL { if $0.host() == "power", pi.link != .unpaired { sheet = nil; place = .power } } // from the widgets and the Lock Screen
        .onChange(of: pi.past) { draw() }
        .onChange(of: calm) { draw() }
        .onChange(of: pi.link, initial: true) { was, now in
            draw()
            if was == .unpaired, now != .unpaired { let shot = place.shot; Stage.shared.perform { $0.go(to: shot) } } // the first meeting had its own view
            if now == .lost, was != .searching { AccessibilityNotification.Announcement("Connection lost").post() } else if now == .live, was == .lost || was == .stale { AccessibilityNotification.Announcement("Live again").post() }
            if now == .live, was != .live { Task { try? await Task.sleep(for: .seconds(1.5)); if pi.link == .live { if pi.news.contains(where: { $0.kind == "charge.full" }) { reached("charge.full") } else { Feel.arrive() } } } }
        }
        .onChange(of: pi.snapshot?.power.external) { was, now in if let was, let now, was != now, pi.link == .live, let at = pi.snapshot?.power.inputSince, pi.piNow - at < 10 { Feel.plug(now) } } // not for a change that is only news to the phone
        .onChange(of: pi.receipts.first { $0.action == "identify" && $0.state == "running" }?.id) { _, id in if id != nil { Stage.shared.perform { $0.blink(for: 6) } } }
        .onChange(of: pi.lastFinished) { _, r in if let r { answered(r) } }
        .onChange(of: pi.glance) { _, image in if image != nil { sheet = .glance } }
        .overlay(alignment: .top) { if pi.isDemo { Text("Demo data").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.amber).padding(.top, 52).ignoresSafeArea() } }
    }

    /// The number a sheet is open about.
    private var about: Metric? { if case .metric(let m)? = sheet { m } else { nil } }
    /// The tabs and what makes the drawing move while they are there.
    private var tabs: some View {
        Tabs(sheet: $sheet, place: $place)
        .onChange(of: pi.gone) { draw() }
        .onChange(of: pi.devices) { draw() }
        .onChange(of: pi.events.first?.id) { was, _ in if was != nil, pi.link == .live, let e = pi.events.first, pi.piNow - e.at < 120 { reached(e.kind) } }
        .onChange(of: about) { _, m in Stage.shared.perform { if let m { $0.lend(Part.of(m.piece).pieces) } else { $0.giveBack() } } }
        .onChange(of: (pi.snapshot?.cpu.firmwareFlags ?? 0) & 0xF != 0) { _, on in if on, pi.link == .live { Feel.edge() } }
    }

    private func draw() {
        let state = pi.drawing(calm: calm, paper: false)
        Stage.shared.perform { $0.state = state }
    }

    /// A measured step of the charge. Full runs once round the edge of the screen.
    private func reached(_ kind: String) {
        switch kind {
        case "charge.full": Feel.arrive(); Stage.shared.perform { $0.sweep(Tint.mint); $0.ping(.cell1, color: Tint.mint, strength: 1.4) }
        case "charge.milestone": Feel.edge(); Stage.shared.perform { $0.ping(.cell1, color: Tint.mint, strength: 0.6) }
        default: break
        }
    }

    /// The drawing only rings once the Pi itself has confirmed the command.
    private func answered(_ r: Receipt) {
        AccessibilityNotification.Announcement([r.title, r.message ?? r.ending].joined(separator: ". ")).post()
        guard r.state == "done" else { Feel.refuse(); return }
        switch r.action {
        case "identify": Feel.ripple(); Stage.shared.perform { $0.ping(.soc, color: Tint.mint, strength: 1.2) }
        case "refresh": Feel.done(); Stage.shared.perform { $0.ping(.upsBoard, color: Tint.ink, strength: 0.7) }
        case "glance": Feel.done(); Stage.shared.perform { $0.ping(.hdmi, color: Tint.ink, strength: 0.7) }
        default: Feel.done(); Stage.shared.perform { $0.ping(.board, color: Tint.ink, strength: 0.7) }
        }
    }
}

/// The five pages. Nothing here reads the Pi, because iOS takes the finger away from the bar whenever this is built again.
private struct Tabs: View {
    @Binding var sheet: Root.Sheet?
    @Binding var place: Place
    var body: some View {
        TabView(selection: $place) {
            Tab("Overview", systemImage: "cube.transparent", value: Place.overview) { Overview(sheet: $sheet, place: $place).modifier(Aside(place: .overview)) }
            Tab("Power", systemImage: "bolt.fill", value: Place.power) { Power(sheet: $sheet).modifier(Aside(place: .power)) }
            Tab("System", systemImage: "cpu", value: Place.system) { System(sheet: $sheet).modifier(Aside(place: .system)) }
            Tab("Hardware", systemImage: "cable.connector", value: Place.hardware) { Hardware().modifier(Aside(place: .hardware)) }
            Tab("Control", systemImage: "hand.tap", value: Place.control) { Control(sheet: $sheet).modifier(Aside(place: .control)) }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory { LinkBar(sheet: $sheet, place: $place) }
    }
}

/// How far a finger on the bar has carried the camera towards the page beside this one. The page turns when the finger lifts.
@MainActor @Observable final class Journey {
    static let shared = Journey()
    private var from: Place?
    private var k = 0.0
    /// The words of a page step aside while the camera leaves it, and stay away until the page itself is gone.
    fileprivate func words(on p: Place) -> Double { p == from ? max(0, 1 - 2 * k) : 1 }
    fileprivate func left(_ p: Place) { if p == from { from = nil; k = 0 } }

    /// `x` is the way of the finger in points, `nil` when iOS took it away.
    func moved(_ x: CGFloat?, lifted: Bool, place: Binding<Place>) {
        let all = Place.allCases, here = place.wrappedValue, i = all.firstIndex(of: here)! + ((x ?? 0) < 0 ? 1 : -1)
        let next = x == nil || !all.indices.contains(i) ? nil : all[i], way = next == nil ? 0 : min(1, abs(Double(x ?? 0)) / 200)
        if (way > 0.5) != (k > 0.5), next != nil { Feel.tick() }
        if let next, way > 0.5, lifted { from = here; k = 1; place.wrappedValue = next; return }
        let a = here.shot, b = next?.shot
        if !lifted, let b { from = here; k = way; Stage.shared.perform { $0.lean(a, b, Float(way)) } }
        else if from != nil { withAnimation(.smooth(duration: 0.3)) { k = 0 }; Stage.shared.perform { $0.go(to: a) } }
    }
}
private struct Aside: ViewModifier {
    var place: Place
    func body(content: Content) -> some View { content.opacity(Journey.shared.words(on: place)).onDisappear { Journey.shared.left(place) } }
}

extension Pi {
    /// A command leaves the finger as a comet and lands on the part it is for.
    func command(_ action: String, target: String? = nil, params: [String: String] = [:], from point: CGPoint, to piece: Piece, level: Signer.Level = .control, reason: String = "") {
        guard !busy(action, target) else { return } // a second tap is not a second order
        guard can(action) else { Feel.refuse(); return }
        Feel.tick(0.8)
        let p = V2(Float(point.x), Float(point.y))
        if link == .live, level == .control { Stage.shared.perform { $0.send(from: p, to: piece) } }
        Task {
            let r = await act(action, target: target, params: params, level: level, reason: reason)
            if level == .critical, r.state != "failed" { Stage.shared.perform { $0.send(from: p, to: piece, color: Tint.coral) } }
        }
    }
}
