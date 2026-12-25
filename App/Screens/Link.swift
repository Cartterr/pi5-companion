import SwiftUI

/// Always at the bottom of every screen. Is this my Pi, and is what I see from now.
struct LinkBar: View {
    @Binding var sheet: Root.Sheet?
    @Binding var place: Place
    @Environment(Pi.self) private var pi
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        HStack(spacing: 4) {
            Button { sheet = .events } label: {
                HStack(spacing: 11) {
                    Pulse(color: refused == nil ? tone : .coral, beat: pi.snapshot?.seq ?? 0, on: pi.link == .live)
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        if placement == .inline { Text(pi.link == .live && refused == nil ? pinned ?? title : title).font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1) }
                        else {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(title).font(.subheadline.weight(.semibold))
                                Text(detail(t.date)).font(.caption.monospacedDigit()).foregroundStyle(Color.ink2)
                            }
                            .lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }
                    Spacer(minLength: 4)
                    if let pinned, placement != .inline { Text(pinned).font(.callout.weight(.medium).monospacedDigit()).contentTransition(.numericText()).foregroundStyle(pi.link == .live ? Color.ink : .ink3).fixedSize() }
                    if !pi.news.isEmpty, placement != .inline {
                        Text("\(pi.news.count)\(pinned == nil ? " new" : "")").font(.caption.weight(.semibold)).padding(.horizontal, 9).padding(.vertical, 4).background(Color.ink.opacity(0.14), in: .capsule)
                    }
                }
                .padding(.leading, 16)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .accessibilityLabel([title, pinned].compactMap(\.self).joined(separator: ", "))
            .accessibilityValue([pi.link == .live && refused == nil ? nil : detail(.now), pi.news.isEmpty ? nil : "\(pi.news.count) new"].compactMap(\.self).joined(separator: ", "))
            .accessibilityHint("Shows what happened").accessibilityAddTraits(.updatesFrequently)
            if pi.link == .live {
                Button { pi.command("identify", from: CGPoint(x: spot.midX, y: spot.midY), to: .soc) } label: {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.body.weight(.medium)).symbolEffect(.variableColor.iterative, isActive: pi.busy("identify")).frame(width: 48).frame(maxHeight: .infinity).contentShape(.rect)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spot = $0 }
                .accessibilityLabel("Identify").accessibilityHint(pi.desktop ? "Ripples on the Pi's screen and blinks its light" : "Blinks the Pi's light")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.ink)
        .gesture(Swipe { Journey.shared.moved($0, lifted: $1, place: $place) })
        .animation(.smooth(duration: 0.3), value: refused?.id)
    }
    @State private var spot = CGRect.zero
    private var refused: Receipt? { pi.refused }
    private var pinned: String? { Taste.shared.pinned.flatMap { m in pi.snapshot.flatMap(m.text) } }

    private var tone: Color { if pi.leaving != nil { return .ink3 }; return switch pi.link { case .live: pi.snapshot?.power.tint ?? .mint; case .stale, .lost: .amber; default: .ink3 } }
    private var title: String {
        if let refused { return refused.state == "failed" ? "\(refused.title) did not work" : "\(refused.title), result unknown" }
        if let r = pi.leaving { return r.action == "reboot" ? "Restarting" : "Turned off by you" }
        return switch pi.link {
        case .live: "Live"
        case .stale: "Not live"
        case .lost: "Connection lost"
        case .searching: "Looking for the Pi"
        case .unpaired: "Not paired"
        }
    }
    private func detail(_ now: Date) -> String {
        if let refused { return refused.message ?? refused.ending }
        if let r = pi.leaving, let at = r.acceptedAt { return r.action == "reboot" ? "Asked \(Say.age(pi.piNow - at)), it usually takes a minute" : "At \(Say.moment(at)). Its button or the adapter starts it again" }
        return switch pi.link {
        case .live: "Read \(pi.age(now).map(Say.age) ?? "just now")" + (pi.roundTrip.map { ", answers in \(Int(($0 * 1000).rounded())) ms" } ?? "")
        case .stale: pi.age(now).map { "Last reading \(Say.age($0))" } ?? "No reading yet"
        case .lost: [pi.age(now).map { "Last reading \(Say.age($0))" }, pi.trouble].compactMap(\.self).joined(separator: ". ")
        case .searching: pi.age(now).map { "Last reading \(Say.age($0))" } ?? "Over Tailscale"
        case .unpaired: "Make a code on the Pi"
        }
    }
}

/// A sideways swipe, in points since it began, and whether the finger has left. A flick counts for as far as it would have gone, a touch that iOS took away counts for nothing.
struct Swipe: UIGestureRecognizerRepresentable {
    var moved: (CGFloat?, Bool) -> Void
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Sharing { Sharing() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer { let g = UIPanGestureRecognizer(); g.delegate = context.coordinator; return g }
    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let x = g.translation(in: g.view).x
        switch g.state {
        case .began, .changed: moved(x, false)
        case .ended: moved(x + g.velocity(in: g.view).x * 0.12, true)
        default: moved(nil, true)
        }
    }

    final class Sharing: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { guard let v = (g as? UIPanGestureRecognizer)?.velocity(in: nil) else { return true }; return abs(v.x) > abs(v.y) }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Beats once for every sample that arrives, so a frozen link is felt before it is read.
struct Pulse: View {
    var color: Color, beat: Int, on: Bool
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        Circle().fill(color).frame(width: 9, height: 9)
            .background {
                if on, !calm {
                    Circle().stroke(color, lineWidth: 1.5).frame(width: 9, height: 9)
                        .keyframeAnimator(initialValue: 1.0, trigger: beat) { v, k in v.scaleEffect(1 + k * 1.6).opacity(1 - k) } keyframes: { _ in KeyframeTrack { MoveKeyframe(0.0); CubicKeyframe(1.0, duration: 0.8) } }
                }
            }
            .frame(width: 14, height: 24)
            .accessibilityHidden(true)
    }
}

/// What changed since the phone was last here, then everything before.
struct EventsSheet: View {
    @Environment(Pi.self) private var pi
    @State private var fresh: [PiEvent] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                let old = pi.events.filter { e in !fresh.contains { $0.id == e.id } }
                if !fresh.isEmpty { heading("Since you were last here"); ForEach(fresh) { EventRow(event: $0) } }
                heading(fresh.isEmpty ? "What happened" : "Earlier")
                if old.isEmpty { Text(!pi.events.isEmpty ? "Nothing else." : pi.link == .live ? "Nothing has been noted yet." : "Needs the Pi to answer.").foregroundStyle(Color.ink2) }
                ForEach(old) { EventRow(event: $0) }
            }
            .padding(24)
        }
        .foregroundStyle(Color.ink)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { fresh = pi.news }
        .onDisappear { pi.seenNews() }
    }
    private func heading(_ t: String) -> some View { Text(t).font(.title3.weight(.semibold)).padding(.top, 12).padding(.bottom, 14).accessibilityAddTraits(.isHeader) }
}

struct EventRow: View {
    var event: PiEvent
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Circle().strokeBorder(tone, lineWidth: event.severity == "info" ? 1.5 : 4).frame(width: 9, height: 9).padding(.top, 6)
                Rectangle().fill(Color.hair).frame(width: 1).frame(maxHeight: .infinity)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) { Text(event.title).font(.body.weight(.medium)); Spacer(minLength: 8); Text(Say.moment(event.at)).font(.note).foregroundStyle(Color.ink2) }
                if let d = event.detail, !d.isEmpty { Text(d).font(.subheadline).foregroundStyle(Color.ink2) }
            }
            .padding(.bottom, 20)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
    private var tone: Color {
        if event.severity == "critical" || event.severity == "error" { return .coral }
        if event.severity == "warning" { return .amber }
        if event.kind == "power.external" || event.kind.hasPrefix("charge") { return .mint }
        if event.kind == "power.battery" { return .cell }
        return .ink2
    }
}

/// One picture of the Pi's screen, asked for by hand. It is a photograph, not a window.
struct GlanceSheet: View {
    @Environment(Pi.self) private var pi
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("The Pi's screen").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let image = pi.glance {
                    Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.hair) }.accessibilityLabel("Picture of the Pi's desktop")
                    let share = ShareLink(item: Image(uiImage: image), preview: SharePreview("The Pi's screen", image: Image(uiImage: image))) { Label("Share", systemImage: "square.and.arrow.up") }.buttonStyle(.glass)
                    ViewThatFits(in: .horizontal) { HStack { taken; Spacer(); share }; VStack(alignment: .leading, spacing: 12) { taken; share } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .foregroundStyle(Color.ink)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    @ViewBuilder private var taken: some View {
        if let t = pi.receipts.first(where: { $0.action == "glance" && $0.state == "done" })?.finishedAt { Text("Taken at \(Say.clock(t, seconds: true)). It does not move.").font(.footnote).foregroundStyle(Color.ink2) }
    }
}
