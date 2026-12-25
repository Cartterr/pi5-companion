import SwiftUI

/// Everything the phone may ask for, from harmless to serious, and proof of what the Pi did.
struct Control: View {
    @Binding var sheet: Root.Sheet?
    @Environment(Pi.self) private var pi
    @Environment(\.dynamicTypeSize) private var type
    @State private var asking: Service?
    @State private var noting = false
    @State private var note = ""
    @State private var holding = false             // a button that ends the Pi's day is being held
    @State private var spots: [String: CGRect] = [:]

    private static let harmless: [(id: String, symbol: String, piece: Piece)] = [("identify", "dot.radiowaves.left.and.right", .soc), ("refresh", "arrow.clockwise", .upsBoard), ("glance", "display", .hdmi), ("mark", "flag", .storage)]

    var body: some View {
        Page(clear: 380) {
            Group {
                if pi.link != .live { Label("Commands wait until the Pi is live again. Nothing is kept to be sent later.", systemImage: "pause.circle").font(.subheadline).foregroundStyle(Color.amber).padding(.bottom, 16) }
                GlassEffectContainer(spacing: 12) {
                    let tiles = Self.harmless.filter { pi.desktop || $0.id != "glance" }
                    LazyVGrid(columns: Array(repeating: .init(.flexible(), spacing: 12), count: type.isAccessibilitySize ? 2 : tiles.count), spacing: 12) {
                        ForEach(tiles, id: \.id) { h in tile(h.id, h.symbol, h.piece) }
                    }
                }
                if !pi.receipts.isEmpty { Deck(receipts: pi.receipts).padding(.top, 16) }
                if let meter = pi.services.first(where: { $0.id == "x1202-meter" }), let a = action("meter") {
                    Chapter(title: "On the Pi's desktop") {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) { Text(a.label).font(.body.weight(.medium)); Text((a.enabled ? a.effect : a.why) ?? "").font(.subheadline).foregroundStyle(Color.ink2) }
                            Spacer(minLength: 12)
                            if pi.busy("meter") { ProgressView().controlSize(.small) }
                            Toggle(a.label, isOn: Binding(get: { meter.state == "active" }, set: { pi.command("meter", target: $0 ? "on" : "off", from: center("meter"), to: .hdmi) })).labelsHidden().tint(.mint).disabled(pi.link != .live || pi.busy("meter") || !a.enabled)
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spots["meter"] = $0 }
                    }
                }
                if !pi.services.isEmpty {
                    Chapter(title: "Services") { VStack(spacing: 0) { ForEach(pi.services) { service($0) } } }
                }
            }
            .opacity(holding ? 0.06 : 1) // the drawing comes down in front of them while its ink is pulled back
            if let reboot = action("reboot"), let off = action("shutdown") {
                Chapter(title: "Restart and shut down") {
                    serious(reboot, "arrow.trianglehead.clockwise", .amber)
                    serious(off, "power", .coral).padding(.top, 8)
                }
            }
        }
        .alert("Restart \(asking?.label ?? "")", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { s in
            Button("Cancel", role: .cancel) {}
            Button("Restart") { pi.command("restart", target: s.id, from: center(s.id), to: .soc) }
        } message: { _ in Text(["It stops and starts again. Whatever it was doing is interrupted.", action("restart")?.caution].compactMap(\.self).joined(separator: " ")) }
        .alert("Leave a mark on the timeline", isPresented: $noting) {
            TextField("What happened", text: $note)
            Button("Cancel", role: .cancel) {}
            Button("Mark") { pi.command("mark", params: ["note": String(note.filter { !$0.isNewline }.prefix(80))], from: center("mark"), to: .storage) }
        }
    }

    private func action(_ id: String) -> Capabilities.Action? { pi.capabilities?.actions.first { $0.id == id } }
    private func center(_ id: String) -> CGPoint { let r = spots[id] ?? .zero; return CGPoint(x: r.midX, y: r.midY) }

    private func tile(_ id: String, _ symbol: String, _ piece: Piece) -> some View {
        let a = action(id)
        return Button {
            if id == "mark" { note = ""; noting = true } else { pi.command(id, from: center(id), to: piece) }
        } label: {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.title3.weight(.medium)).symbolEffect(.variableColor.iterative, isActive: pi.busy(id)).frame(height: 26)
                Text(["refresh": "Read again", "mark": "Mark"][id] ?? a?.label ?? id.capitalized).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 78).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spots[id] = $0 }
        .disabled(!pi.can(id) || pi.busy(id))
        .opacity(pi.can(id) ? 1 : 0.5)
        .accessibilityElement(children: .combine).accessibilityHint((a?.enabled == false ? a?.why : a?.effect) ?? "")
    }

    private func service(_ s: Service) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Circle().fill(s.state == "active" ? Color.mint : s.state == "failed" ? .coral : .ink3).frame(width: 7, height: 7).offset(y: -2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.label).font(.body.weight(.medium))
                Text(s.state == "active" ? s.since.map { "Running since \(Say.moment($0))" } ?? "Running" : s.state == "failed" ? "Stopped with an error" : "Not running").font(.subheadline).foregroundStyle(s.state == "failed" ? Color.coral : .ink2)
                if !s.restartable, let why = s.why { Text(why).font(.footnote).foregroundStyle(Color.ink3) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if s.restartable {
                Button { asking = s } label: { if pi.busy("restart", s.id) { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise").frame(width: 30, height: 30) } }
                    .buttonStyle(.glass).buttonBorderShape(.circle).disabled(!pi.can("restart") || pi.busy("restart", s.id)).accessibilityLabel("Restart \(s.label)")
            } else { Image(systemName: "lock").font(.footnote).foregroundStyle(Color.ink3).padding(.trailing, 12).accessibilityHidden(true) }
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 1 / 3) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spots[s.id] = $0 }
    }

    private func serious(_ a: Capabilities.Action, _ symbol: String, _ tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(a.effect ?? "").font(.subheadline).foregroundStyle(Color.ink2)
            if let c = a.caution { Label(c, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Color.amber) }
            HoldButton(title: "Hold to \(a.id == "reboot" ? "restart" : "shut down") \(pi.snapshot?.node.name ?? "the Pi")", symbol: symbol, tone: tone) {
                pi.command(a.id, target: pi.snapshot?.node.id, from: center(a.id), to: .board, level: .critical, reason: a.id == "reboot" ? "Restart \(pi.snapshot?.node.name ?? "the Pi")" : "Shut down \(pi.snapshot?.node.name ?? "the Pi")")
            } held: { k in
                withAnimation(.smooth(duration: 0.25)) { holding = k > 0 }
                Stage.shared.perform { $0.held = k == 0 ? nil : Float(k) }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spots[a.id] = $0 }
            .disabled(pi.link != .live || !a.enabled || pi.busy(a.id))
            if !a.enabled, let why = a.why { Text(why).font(.footnote).foregroundStyle(Color.ink3) }
        }
    }
}

/// Fills one segment at a time while it is held. Letting go, sliding away or leaving the app empties it and nothing is sent.
struct HoldButton: View {
    var title: String, symbol: String, tone: Color
    var done: () -> Void
    var held: (Double) -> Void = { _ in }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.scenePhase) private var phase
    @State private var filled = 0
    @State private var task: Task<Void, Never>?
    @State private var confirming = false
    private let segments = 18

    var body: some View {
        Label(title, systemImage: symbol).font(.headline)
            .foregroundStyle(filled > 0 ? tone : Color.ink)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22).padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(alignment: .bottom) {
                HStack(spacing: 3) {
                    ForEach(0..<segments, id: \.self) { i in
                        Capsule().fill(i < filled ? tone : Color.ink.opacity(0.16)).frame(height: i < filled ? 5 : 3)
                    }
                }
                .padding(.horizontal, 26).padding(.bottom, 9)
                .animation(.snappy(duration: 0.18), value: filled)
            }
            .glassEffect(.regular.tint(tone.opacity(0.05 + 0.30 * Double(filled) / Double(segments))), in: .rect(cornerRadius: 29))
            .scaleEffect(filled > 0 ? 0.985 : 1)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(.rect(cornerRadius: 29))
            // Longer than it takes to fill, so only our own count sends. This also hears when iOS takes the touch away, and lets the page scroll.
            .onLongPressGesture(minimumDuration: 3, maximumDistance: 50) {} onPressingChanged: { on in
                if on { if enabled { begin() } } else { cancel(); task = nil }
            }
            .onChange(of: enabled) { if !enabled { cancel() } }
            .onChange(of: phase) { if phase != .active { cancel() } }
            .onChange(of: filled) { _, n in held(Double(n) / Double(segments)) }
            .onDisappear { cancel(); task = nil; held(0) }
            .accessibilityElement().accessibilityLabel(title).accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { confirming = true } }
            .confirmationDialog(title, isPresented: $confirming, titleVisibility: .visible) { Button("Continue to Face ID", role: .destructive, action: done) }
    }
    private func begin() {
        task = Task {
            for i in 1...segments {
                try? await Task.sleep(for: .milliseconds(95))
                if Task.isCancelled { return }
                filled = i
                Feel.tick(0.25 + 0.7 * Float(i) / Float(segments))
            }
            done()
            try? await Task.sleep(for: .milliseconds(300))
            filled = 0
        }
    }
    private func cancel() {
        guard let t = task, !t.isCancelled else { return }
        t.cancel()
        if filled > 0, filled < segments { Feel.refuse() }
        filled = 0
    }
}

/// Receipts lie on top of each other until somebody spreads them out.
struct Deck: View {
    var receipts: [Receipt]
    @State private var open = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let one = type.isAccessibilitySize // cards that grow with the letters do not stack neatly
        let shown = Array(receipts.prefix(open ? 12 : one ? 1 : 3))
        VStack(spacing: open || one ? 10 : -64) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, r in
                ReceiptCard(receipt: r, blank: !open && i > 0)
                    .scaleEffect(open ? 1 : 1 - 0.045 * Double(i), anchor: .bottom)
                    .opacity(open || i == 0 ? 1 : 0.75 - 0.25 * Double(i))
                    .zIndex(Double(-i))
                    .accessibilityHidden(!open && i > 0)
            }
        }
        .contentShape(.rect)
        .onTapGesture { withAnimation(.spring(duration: 0.45, bounce: 0.18)) { open.toggle() }; Feel.tick() }
        .accessibilityAction { open.toggle() }
        .accessibilityHint(open ? "Stacks them again" : "Shows the last \(min(12, receipts.count))")
        .animation(.spring(duration: 0.45, bounce: 0.18), value: receipts.first?.id)
        .padding(.bottom, open ? 0 : 14)
    }
}

extension Receipt {
    var title: String {
        let name = ["identify": "Identify", "refresh": "Read again", "mark": "Mark", "meter": "Desktop meter", "glance": "Glance", "restart": "Restart", "reboot": "Restart the Pi", "shutdown": "Shut down"][action] ?? action
        return ["restart", "meter"].contains(action) ? "\(name) \(target ?? "")" : name
    }
    /// How it ended, for places without the sign in front.
    var ending: String { ["done": "Done", "failed": "It did not work", "unknown": "Nobody knows if it worked"][state] ?? "On its way" }
}

struct ReceiptCard: View {
    var receipt: Receipt
    var blank = false       // under another one only its edge shows
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        HStack(spacing: 13) {
            Group {
                switch receipt.state {
                case "done": Image(systemName: "checkmark").foregroundStyle(Color.mint)
                case "failed": Image(systemName: "xmark").foregroundStyle(Color.coral)
                case "unknown": Image(systemName: "questionmark").foregroundStyle(Color.amber)
                default: ProgressView().controlSize(.small)
                }
            }
            .font(.body.weight(.semibold)).frame(width: 24).contentTransition(.symbolEffect(.replace)).accessibilityElement().accessibilityLabel(receipt.ending)
            VStack(alignment: .leading, spacing: 2) {
                Text(receipt.title).font(.subheadline.weight(.semibold)).lineLimit(type.isAccessibilitySize ? nil : 1)
                Text(receipt.message ?? receipt.proof.map { JSON.object($0).shown } ?? (receipt.running ? "On its way" : "")).font(.caption).foregroundStyle(Color.ink2).lineLimit(type.isAccessibilitySize ? nil : 2)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                if let t = receipt.acceptedAt { Text(Say.moment(t)).font(.note).foregroundStyle(Color.ink2) }
                if let a = receipt.acceptedAt, let b = receipt.finishedAt, b >= a { Text("\(Say.number(b - a, 1)) s").font(.note).foregroundStyle(Color.ink3) }
            }
        }
        .opacity(blank ? 0 : 1)
        .padding(.horizontal, 15).padding(.vertical, 10).frame(minHeight: 74)
        .background(Color(.displayP3, red: 0.075, green: 0.085, blue: 0.105), in: .rect(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hair, lineWidth: 0.75) }
        .accessibilityElement(children: .combine)
    }
}
