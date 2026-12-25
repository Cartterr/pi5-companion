import SwiftUI

/// The first meeting. The drawing is still dust, it turns into ink when the Pi answers.
struct Pairing: View {
    @Environment(Pi.self) private var pi
    @State private var code = ""
    @State private var host = Wireless.defaultHost
    @State private var working = false
    @State private var problem: String?
    @State private var elsewhere = false
    @FocusState private var typing: Bool
    private static let alphabet = Set("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(pi.friend == nil ? "Meet your Pi" : "Its other system").font(.numeral(44)).accessibilityAddTraits(.isHeader)
                Text(met + "Run this on the Pi. It prints a code that works once, for five minutes.").foregroundStyle(Color.ink2).contentTransition(.opacity).animation(.smooth, value: met)
                Text("sudo pi5-companion pair").font(.system(.callout, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.5).padding(.vertical, 6).textSelection(.enabled)
            }
            boxes
            if let problem = problem ?? pi.trouble { Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(Color.amber) }
            HStack(spacing: 12) {
                Button { Task { await pair() } } label: { Group { if working { ProgressView() } else { Text("Pair") } }.font(.headline).frame(maxWidth: .infinity, minHeight: 34) }
                    .buttonStyle(.glassProminent).tint(.mint).foregroundStyle(code.count == 8 ? Color.black : .ink2).disabled(code.count != 8 || working)
                PasteButton(payloadType: String.self) { s in Task { @MainActor in if let first = s.first { take(first) } } }.labelStyle(.iconOnly).buttonBorderShape(.circle).tint(Color.ink.opacity(0.18))
            }
            DisclosureGroup(isExpanded: $elsewhere) {
                TextField("Address", text: $host).font(.system(.callout, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).padding(.vertical, 8)
            } label: { Text("Another address").frame(minHeight: 44) }
            .font(.subheadline).tint(Color.ink2).foregroundStyle(Color.ink2)
        }
        .padding(.horizontal, 24).padding(.bottom, 18) }
        .defaultScrollAnchor(.bottom).scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
        .foregroundStyle(Color.ink)
        .background { LinearGradient(stops: [Gradient.Stop(color: .clear, location: typing ? 0.10 : 0.40), Gradient.Stop(color: .paper, location: typing ? 0.34 : 0.64)], startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false) }
        .onChange(of: typing, initial: true) { _, on in // the drawing makes room for the keyboard
            Stage.shared.perform { var s = Shot.overview; s.place = V2(0.5, on ? 0.165 : 0.30); s.scale = on ? 1.45 : 2.5; $0.scrolled(0, turning: true); $0.go(to: s); $0.leaderAlpha.target = .zero }
        }
        #if DEBUG
        .task { if UserDefaults.standard.bool(forKey: "typing") { try? await Task.sleep(for: .seconds(0.6)); typing = true; code = "K7M2" } }
        #endif
        .animation(.smooth(duration: 0.4), value: typing)
        .onOpenURL { take($0.absoluteString) }
        .animation(.smooth(duration: 0.3), value: problem)
    }

    /// Said once the Pi has answered, so it is clear which of its two systems wants to be met.
    private var met: String {
        guard let drive = pi.drive else { return "" }
        let runs = "It answers, and runs from \(Snapshot.Node.place(drive))"
        return pi.friend.map { runs + ". That system does not know this phone yet, the one on \(Snapshot.Node.place($0)) does and comes back by itself. " } ?? runs + ". "
    }

    /// Eight boxes over one invisible field, so paste, dictation and autofill keep working.
    private var boxes: some View {
        ZStack {
            TextField("", text: $code).focused($typing).textInputAutocapitalization(.characters).autocorrectionDisabled().keyboardType(.asciiCapable).textContentType(.oneTimeCode).submitLabel(.go).onSubmit { Task { await pair() } }
                .foregroundStyle(.clear).tint(.clear).accessibilityLabel("Pairing code").accessibilityValue(code)
                .onChange(of: code) { _, v in take(v) }
            HStack(spacing: 7) {
                ForEach(0..<8, id: \.self) { i in
                    let c = i < code.count ? String(code[code.index(code.startIndex, offsetBy: i)]) : ""
                    Text(c).font(.system(size: 26, weight: .medium, design: .monospaced)).frame(maxWidth: .infinity).frame(height: 54)
                        .overlay(alignment: .bottom) { Rectangle().fill(i == code.count && typing ? Color.mint : i < code.count ? .ink : .ink3).frame(height: i == code.count && typing ? 2 : 1) }
                    if i == 3 { Spacer().frame(width: 8) }
                }
            }
            .contentShape(.rect).onTapGesture { typing = true }.accessibilityHidden(true)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    /// Takes a typed code, a pasted one, or the whole link the Pi prints.
    private func take(_ text: String) {
        if let u = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "pi5companion" {
            if let h = u.queryItems?.first(where: { $0.name == "host" })?.value, h.wholeMatch(of: /[A-Za-z0-9.-]+\.ts\.net(:\d{1,5})?/) != nil { host = h; elsewhere = h != Wireless.defaultHost } // any page can open this link
            if let c = u.queryItems?.first(where: { $0.name == "code" })?.value { take(c) }
            return
        }
        let clean = String(text.uppercased().filter { Self.alphabet.contains($0) }.prefix(8))
        if clean != code { code = clean; if !clean.isEmpty { Feel.tick(0.3) } }
        if !clean.isEmpty { problem = nil }
    }
    private func pair() async {
        guard code.count == 8, !working else { return }
        working = true; typing = false
        defer { working = false }
        do { try await pi.pair(code: code, host: host.trimmingCharacters(in: .whitespaces)); Feel.done() } catch { problem = Pi.explain(error); AccessibilityNotification.Announcement(Pi.explain(error)).post(); if case Trouble.refused = error { code = "" }; Feel.refuse() }
    }
}
