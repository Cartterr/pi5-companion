import SwiftUI

/// Five seconds: is it my Pi, how fresh, on what power, how full, how hot, is it short of anything.
struct Overview: View {
    @Binding var sheet: Root.Sheet?
    @Binding var place: Place
    @Environment(Pi.self) private var pi
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var part: Piece?
    @State private var commands = UserDefaults.standard.bool(forKey: "open")
    @State private var turned = false
    @State private var settling: Task<Void, Never>?
    @State private var words: CGFloat = 0       // where the words at the top end
    @State private var tall: CGFloat = 250
    @State private var shown = false            // the words are on the page
    @State private var arrived = false          // the camera has slowed down
    @State private var inked = false            // the ink has left the wall
    @State private var frozen = false           // these numbers were here before the ink

    /// Where each number stands on a 440 by 956 screen, and the part its hairline leads to.
    private struct Callout { var metric: Metric, piece: Piece, offset: V3, x: CGFloat, y: CGFloat, right: Bool, after: Double }
    private static let callouts = [
        Callout(metric: .fan, piece: .fanFrame, offset: V3(15, 0, -15), x: 300, y: 290, right: true, after: 1.5),
        Callout(metric: .temperature, piece: .soc, offset: V3(-4, 0, 0), x: 102, y: 376, right: false, after: 1.1),
        Callout(metric: .rail, piece: .pogo, offset: V3(-21.4, 17, 26), x: 78, y: 503, right: false, after: 1.05),
        Callout(metric: .pack, piece: .cell1, offset: V3(33, -9, 0), x: 328, y: 767, right: true, after: 1.2),
    ]

    var body: some View {
        GeometryReader { g in
            let size = CGSize(width: g.size.width, height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom)
            ZStack(alignment: .topLeading) {
                StageTouch(mode: .free, tapped: { piece, _ in focus(piece) }, held: { piece, p in pi.command("identify", from: p, to: piece ?? .soc) }, turning: turn)
                    .accessibilityElement()
                    .accessibilityLabel("Drawing of the Pi, the X1202 below it and its four cells")
                    .accessibilityValue(headline)
                    .accessibilityActions {
                        Button("Identify") { pi.command("identify", from: .zero, to: .soc) }
                        ForEach([Piece.fanFrame, .soc, .ram, .rp1, .pmic, .radio, .usb3, .header, .upsBoard, .upsInput, .cell1], id: \.self) { p in Button(Part.of(p).title) { focus(p) } }
                    }
                // The words pull down to read again, below them a finger turns the drawing.
                ScrollView {
                    header.dynamicTypeSize(...DynamicTypeSize.xxLarge).padding(.horizontal, 20)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0; words = $0 + g.safeAreaInsets.top + 4; lead(size) }
                }
                .scrollBounceBehavior(.always).scrollIndicators(.hidden).scrollClipDisabled()
                .refreshable { await pi.refresh() }
                .frame(height: tall).padding(.top, g.safeAreaInsets.top + 4)
                .opacity(shown && part == nil ? 1 : 0).offset(y: shown || calm ? 0 : 8).allowsHitTesting(part == nil).accessibilitySortPriority(3)
                Cluster(open: $commands).padding(.top, g.safeAreaInsets.top + 4).padding(.trailing, 20).frame(maxWidth: .infinity, alignment: .trailing).opacity(shown && part == nil ? 1 : 0).allowsHitTesting(part == nil).accessibilitySortPriority(2)
                ForEach(Self.callouts, id: \.metric) { c in label(c, at: spot(c, size), size).opacity(inked && live ? 1 : inked || frozen ? 0.74 : 0).animation(.smooth(duration: 0.4).delay(inked ? c.after : 0), value: inked) }
                    .opacity(labelled ? 1 : 0).allowsHitTesting(labelled).accessibilitySortPriority(1)
                if let part {
                    let card = PartCard(piece: part, sheet: $sheet, place: $place) { focus(nil) }
                    ViewThatFits(in: .vertical) { card; ScrollView { card }.scrollIndicators(.hidden) }
                        .padding(.horizontal, 14).frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.top, g.safeAreaInsets.top + 8).padding(.bottom, g.safeAreaInsets.bottom + 10)
                        .transition(calm ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
            .onAppear {
                withAnimation(.smooth(duration: 0.35).delay(0.22)) { shown = true }
                #if DEBUG
                if let name = UserDefaults.standard.string(forKey: "part"), let p = Piece.allCases.first(where: { "\($0)" == name }) { Task { try? await Task.sleep(for: .seconds(0.5)); focus(p) } }
                #endif
            }
            .onChange(of: size) { lead(size) }
            .onChange(of: labelled && !pi.gone, initial: true) { _, on in
                if on { lead(size) } // System draws pointers of its own
                Stage.shared.perform { $0.point(on) }
            }
        }
        .background(ClearBackdrop())
        .animation(.smooth(duration: 0.4), value: part)
        .animation(.smooth(duration: 0.3), value: labelled)
        .task { try? await Task.sleep(for: .seconds(0.6)); if !Task.isCancelled { arrived = true } }
        .onChange(of: pi.gone, initial: true) { _, gone in if gone, pi.snapshot != nil { frozen = true }; inked = !gone }
        .onDisappear { shown = false; arrived = false; part = nil; settling?.cancel(); turned = false }
    }

    /// The numbers beside the drawing step aside for a part, for open commands and when there is nothing to say.
    private var labelled: Bool { arrived && place == .overview && part == nil && !commands && !turned && pi.snapshot != nil }
    /// The drawing swings back by itself a little after it is let go. The numbers wait for that.
    private func turn(_ on: Bool) {
        settling?.cancel()
        if on { turned = true } else { settling = Task { try? await Task.sleep(for: .seconds(4.2)); if !Task.isCancelled { turned = false } } }
    }

    // MARK: Words

    private var live: Bool { pi.link == .live }
    private var headline: String {
        guard let p = pi.snapshot?.power else { return pi.link == .searching ? "Looking for the Pi" : "No reading yet" }
        return Snapshot.Power.headline(p.external, p.socPct, rising: p.trend.map { $0.pctPerHour > 0.3 }, live: live)
    }
    /// The line below the headline. With a warning on top it carries the headline too, and the adapter is named once.
    private var since: String? {
        guard let p = pi.snapshot?.power, let t = p.inputSince else { return nil }
        let span = Say.span(pi.piNow - t), said = headline.hasSuffix("adapter"), words = "\(span) \(p.external == true ? "on" : "without") the adapter"
        if warning != nil { return headline + (said ? " for \(span)" : ", " + words) }
        return said ? "For \(span), since \(Say.moment(t))" : words
    }
    private var took: String? {
        guard let s = pi.snapshot, s.power.external == true, (s.power.socPct ?? 0) >= 100, let c = s.charge, let full = c.firstFullAt else { return nil }
        return "0 to 100% in \(Say.span(full - c.startedAt))"
    }
    /// A warning wins over everything else, because it is the reason to open the app.
    private var warning: String? { pi.snapshot?.warning }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Button { sheet = .device } label: {
                        HStack(spacing: 5) { Text(pi.snapshot?.node.name ?? "Pi 5").font(.headline); Image(systemName: "chevron.down").font(.caption2.weight(.bold)) }.foregroundStyle(Color.ink2).reach(9)
                    }
                    .accessibilityLabel("\(pi.snapshot?.node.name ?? "Pi 5"), device details")
                    if let way = pi.drive.flatMap(Way.init) {
                        Button { sheet = .ways } label: { ModeTag(way: way, live: live).reach(9) }
                            .accessibilityLabel("\(way.mode) mode, runs from the \(way.title)").accessibilityHint("Explains the two ways to run").transition(.opacity)
                    }
                }
                .buttonStyle(.plain).lineLimit(1).frame(minHeight: 30)
                Button { sheet = .metric(.charge) } label: { Numeral(value: pi.past?.soc ?? pi.snapshot?.power.socPct) }.buttonStyle(.plain)
                    .accessibilityLabel("Charge").accessibilityValue(pi.snapshot?.power.socPct.map { Say.charge($0) + "%" } ?? "No reading")
                let alarm = live ? warning : nil
                HStack(spacing: 6) { if alarm != nil { Image(systemName: "exclamationmark.triangle.fill") }; Text(alarm ?? headline) }.font(.title3.weight(.semibold)).foregroundStyle(alarm != nil ? Color.amber : live ? pi.snapshot?.power.tint ?? .ink2 : .ink2).contentTransition(.opacity)
                TimelineView(.everyMinute) { _ in
                    VStack(alignment: .leading, spacing: 1) {
                        if !live {
                            if let r = pi.leaving, let at = r.acceptedAt { Text("You asked at \(Say.moment(at)) and it went silent"); Text(r.action == "reboot" ? "It should be back within a few minutes" : "Its button or the adapter starts it again") }
                            else if let s = pi.snapshot { Text("Last reading at \(Say.moment(s.capturedAt))"); Text("What happened since is not known") }
                        } else {
                            if let since { Text(since) }
                            if let p = pi.snapshot?.power { Text(took ?? Outlook(p, now: pi.piNow).sentence) }
                        }
                    }
                    .font(.subheadline).foregroundStyle(live ? Color.ink2 : .ink).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 56)
        }
        .environment(\.old, !live)
        .animation(.smooth, value: pi.link)
    }

    // MARK: Numbers tied to the drawing

    private func spot(_ c: Callout, _ size: CGSize) -> CGPoint {
        var p = Shot.overview.spot(V2(Float(c.x), Float(c.y)), size)
        if c.metric == .fan { p.y = max(p.y, words + 26) } // the words at the top grow with the type size and do not shrink with the screen
        return p
    }
    private func label(_ c: Callout, at p: CGPoint, _ size: CGSize) -> some View {
        let text = pi.snapshot.flatMap(c.metric.text)
        return Button { sheet = .metric(c.metric) } label: {
            VStack(alignment: c.right ? .leading : .trailing, spacing: 1) {
                Text(text ?? "No reading").font(tone(c.metric) == .ink ? .system(.callout, weight: .medium).monospacedDigit() : .numeral(24)).animation(.spring(duration: 0.45, bounce: 0.18), value: tone(c.metric)).foregroundStyle(text == nil ? Color.ink3 : tone(c.metric)).contentTransition(.numericText())
                Text(c.metric == .temperature ? "Processor" : c.metric.title).font(.caption).foregroundStyle(Color.ink2)
            }
            .padding(.vertical, 6).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .lineLimit(1).minimumScaleFactor(0.6).fixedSize(horizontal: false, vertical: true)
        .frame(width: max(20, (c.right ? size.width - p.x : p.x) - 16), height: 0, alignment: c.right ? .leading : .trailing) // as much room as there is up to the edge
        .offset(x: c.right ? p.x + 6 : 10, y: p.y)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement().accessibilityLabel(c.metric.title).accessibilityValue(text ?? "No reading").accessibilityAddTraits(.isButton)
        .accessibilityAction { sheet = .metric(c.metric) }
    }
    private func tone(_ m: Metric) -> Color {
        guard let s = pi.snapshot else { return .ink }
        switch m {
        case .temperature: return (s.cpu.temperatureC ?? 0) >= 80 ? .coral : (s.cpu.temperatureC ?? 0) >= 72 ? .amber : .ink
        case .rail: return (s.power.piInputV ?? 5) < 4.75 ? .amber : .ink
        default: return .ink
        }
    }
    private func lead(_ size: CGSize) {
        let leaders = Self.callouts.map { c in let p = spot(c, size); return (piece: c.piece, offset: c.offset, label: V2(Float(p.x), Float(p.y)), side: Float(c.right ? 1 : -1)) }
        Stage.shared.perform { $0.leaders = leaders }
    }

    private func focus(_ piece: Piece?) {
        let next = piece.flatMap { p in part.map { Part.of($0).pieces.contains(p) } == true ? nil : p }
        guard next != part else { return }
        part = next
        if next != nil { Feel.tick(0.7) }
        let pieces = next.map { Part.of($0).pieces } ?? []
        Stage.shared.perform { scene in
            if pieces.isEmpty { scene.go(to: .overview) } else { scene.inspect(pieces) }
        }
    }
}

/// The number that matters most, drawn thin so it belongs to the drawing.
struct Numeral: View {
    var value: Double?
    var size: CGFloat = 86
    @Environment(\.old) private var old
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if let value {
                Text(Say.charge(value)).font(.system(size: size, weight: .light)).contentTransition(.numericText(value: value)).tracking(-size / 34).padding(.leading, -size / 21)
                Text("%").font(.numeral(size * 0.4, .light)).foregroundStyle(Color.ink2)
            } else {
                Text("No reading").font(.numeral(min(44, size * 0.7), .light)).foregroundStyle(Color.ink3)
            }
        }
        .foregroundStyle(Color.ink).opacity(old ? 0.6 : 1)
        .animation(.smooth(duration: 0.5), value: value)
        .lineLimit(1)
        .frame(height: size + 2, alignment: .leading)
        .contentShape(.rect)
        .dynamicTypeSize(.large)
    }
}

/// The harmless commands behind one drop of glass that splits when it is touched.
struct Cluster: View {
    @Environment(Pi.self) private var pi
    @Binding var open: Bool
    @State private var noting = false
    @State private var note = ""
    @State private var frames: [String: CGRect] = [:]
    @Namespace private var glass

    private let items: [(id: String, title: String, symbol: String, piece: Piece)] = [
        ("identify", "Identify", "dot.radiowaves.left.and.right", .soc), ("refresh", "Read again", "arrow.clockwise", .upsBoard),
        ("glance", "Glance", "display", .hdmi), ("mark", "Mark", "flag", .storage)]

    var body: some View {
        GlassEffectContainer(spacing: 18) {
            VStack(alignment: .trailing, spacing: 10) {
                Button { withAnimation(.bouncy(duration: 0.42, extraBounce: 0.08)) { open.toggle() }; Feel.tick() } label: {
                    Image(systemName: "plus").font(.title3.weight(.medium)).rotationEffect(.degrees(open ? 135 : 0)).frame(width: 46, height: 46).contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle).glassEffectID("main", in: glass)
                .accessibilityLabel(open ? "Close commands" : "Commands")
                if open {
                    ForEach(items.filter { pi.desktop || $0.id != "glance" }, id: \.id) { item in
                        Button { run(item) } label: {
                            Label(item.title, systemImage: item.symbol).font(.subheadline.weight(.medium)).padding(.horizontal, 15).frame(height: 42).contentShape(.capsule)
                        }
                        .glassEffect(.regular.interactive(), in: .capsule).glassEffectID(item.id, in: glass)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[item.id] = $0 }
                        .disabled(!pi.can(item.id))
                    }
                }
            }
        }
        .foregroundStyle(Color.ink)
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .alert("Leave a mark on the timeline", isPresented: $noting) {
            TextField("What happened", text: $note)
            Button("Cancel", role: .cancel) {}
            Button("Mark") { send("mark", .storage, params: ["note": String(note.filter { !$0.isNewline }.prefix(80))]) }
        }
    }
    private func run(_ i: (id: String, title: String, symbol: String, piece: Piece)) {
        if i.id == "mark" { note = ""; noting = true } else { send(i.id, i.piece) }
    }
    private func send(_ id: String, _ piece: Piece, params: [String: String] = [:]) {
        let f = frames[id] ?? .zero
        pi.command(id, params: params, from: CGPoint(x: f.midX, y: f.midY), to: piece)
        withAnimation(.bouncy(duration: 0.4)) { open = false }
    }
}

/// Which of its two systems the Pi runs, to be read in one look.
private struct ModeTag: View {
    var way: Way, live: Bool
    var body: some View {
        ViewThatFits(in: .horizontal) { tag(whole: true); tag(whole: false) }
    }
    private func tag(whole: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: way.symbol).font(.caption.weight(.semibold))
            Text(way.mode).font(.subheadline.weight(.semibold))
            if whole { Text(way.short).font(.subheadline).foregroundStyle(Color.ink2) }
        }
        .foregroundStyle(live ? Color.ink : .ink2).fixedSize()
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(Color.ink.opacity(live ? 0.09 : 0), in: .capsule)
        .overlay { Capsule().strokeBorder(Color.hair) }
    }
}
