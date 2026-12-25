import AppIntents
import CoreTransferable
import SwiftUI

/// The Pi's name, how the phone reaches it, what may leave the phone, and how the app should feel.
struct DeviceSheet: View {
    @Environment(Pi.self) private var pi
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var problem: String?
    @State private var forgetting = false

    var body: some View {
        @Bindable var taste = Taste.shared
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        TextField("Name", text: $name).font(.numeral(40)).submitLabel(.done).onSubmit(rename).accessibilityLabel("Name of the Pi")
                        if name != pi.snapshot?.node.name, !name.isEmpty { Button("Save", action: rename).buttonStyle(.glassProminent).tint(.mint).foregroundStyle(Color.black) }
                    }
                    if let problem { Text(problem).font(.footnote).foregroundStyle(Color.amber) }
                    Text(pi.snapshot?.node.model ?? "").font(.subheadline).foregroundStyle(Color.ink2)

                    Chapter(title: "Connection") {
                        VStack(spacing: 0) {
                            Line("Address", pi.host.split(separator: ":").first.map(String.init), note: "Only reachable inside your Tailscale network, over HTTPS")
                            Line("Answers in", pi.roundTrip.map { "\(Int(($0 * 1000).rounded())) ms" })
                            Line("Clock of the Pi", pi.roundTrip == nil ? nil : Say.clocks(pi.skew), note: "Times on screen are read from that clock")
                            Line("Name on the network", pi.snapshot?.node.host)
                            Line("Runs from", pi.drive.flatMap(Way.init)?.title, note: "Each of its two systems keeps its own list of phones")
                            Line("Service on the Pi", pi.capabilities.map { "Version \($0.version)" })
                        }
                        Text("This phone holds two keys in its Secure Enclave. One signs everyday commands, the other only works after Face ID or the passcode and signs a restart or a shutdown. The Pi knows the public halves and the name of this phone.").font(.footnote).foregroundStyle(Color.ink3)
                    }
                    if let actions = pi.capabilities?.actions {
                        Chapter(title: "What it accepts from this phone") {
                            VStack(spacing: 0) { ForEach(actions) { a in Line(a.label, a.enabled ? (a.level == "critical" ? "With Face ID or passcode" : "Allowed") : "Off", note: a.enabled ? a.effect : a.why) } }
                        }
                    }
                    Chapter(title: "Without opening the app") {
                        Text("The charge can live on your Home Screen, on your Lock Screen and in Control Center. Siri knows two sentences, check my Pi and find my Pi. All of them ask the Pi themselves and say when they did.").font(.footnote).foregroundStyle(Color.ink3)
                        ShortcutsLink().shortcutsLinkStyle(.dark)
                    }
                    Chapter(title: "Take it with you") {
                        if let s = pi.snapshot {
                            ShareLink(item: Export.snapshot(s), preview: SharePreview("Pi 5 readings", image: Image(systemName: "doc.text"))) { row("Readings on screen", "Names, addresses and identifiers are taken out") }
                            ShareLink(item: Export.chart(pi), preview: SharePreview("Pi 5 last 24 hours", image: Image(systemName: "chart.dots.scatter"))) { row("Last 24 hours as a table", "Charge, voltages, power, temperature, load and fan") }
                        } else { Text("Nothing to share yet").foregroundStyle(Color.ink3) }
                    }
                    .buttonStyle(.plain)
                    Chapter(title: "How it feels") {
                        VStack(spacing: 12) {
                            Toggle("Haptics", isOn: $taste.haptics); Toggle("Calmer drawing to save battery", isOn: $taste.saving); Toggle("Show raw values", isOn: $taste.developer)
                        }
                        .tint(.mint)
                        .onChange(of: taste.saving) { _, s in Stage.shared.run(true, saving: s) }
                        if taste.developer {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                let p = Stage.shared.pace
                                Line("The drawing", "\(Say.number(p.gpu, 1)) ms", note: p.rate > 0 ? "\(Say.number(p.rate)) pictures a second, longest wait \(Say.number(p.worst, 1)) ms, \(p.dropped) skipped" : "Time the graphics chip needs for one picture")
                                if p.turns > 0 { Line("While it moves", "\(Say.number(p.turning, 1)) ms", note: "\(p.turns) pictures, \(p.over) came late") }
                            }
                        }
                    }
                    Chapter(title: "Made with") {
                        Text("The Pi 5 is drawn from Raspberry Pi's own model of this board revision, the X1202 from the measures Geekworm publishes. The motion was studied on Inspora, in work by nicforey, MSchwaibold, UXzadriel, serhandesign, zzzzshawn, kaolti, vansh1029, AadiChowdhury7 and others. None of their code is in here. Raspberry Pi is a trademark of Raspberry Pi Ltd, who did not make this app.").font(.footnote).foregroundStyle(Color.ink3)
                        DisclosureGroup { Text(Self.license).font(.caption2).foregroundStyle(Color.ink3).textSelection(.enabled) } label: { Text("License of the board model").frame(minHeight: 44) }.font(.footnote).tint(Color.ink2).foregroundStyle(Color.ink2)
                    }
                    Button("Forget this Pi", role: .destructive) { forgetting = true }.foregroundStyle(Color.coral).frame(minHeight: 44).padding(.top, 26)
                }
                .padding(24)
            }
            .scrollIndicators(.hidden)
            #if DEBUG
            .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "end") ? .bottom : .top)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .foregroundStyle(Color.ink)
        .presentationDetents([.large])
        .onChange(of: pi.snapshot?.node.name, initial: true) { old, new in if name.isEmpty || name == old { name = new ?? "" } }
        .confirmationDialog("Forget this Pi", isPresented: $forgetting, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { dismiss(); Task { await pi.unpair() } }
        } message: { Text("The keys on this phone are deleted" + (pi.link == .live ? " and the Pi stops accepting it." : ". The Pi cannot be told now, so it still lists this phone.") + " To come back you need a new code from the Pi." + (pi.friend == nil ? "" : " Its other system goes on knowing this phone.")) }
    }

    private func row(_ t: String, _ d: String) -> some View {
        HStack { VStack(alignment: .leading, spacing: 2) { Text(t).font(.body.weight(.medium)); Text(d).font(.subheadline).foregroundStyle(Color.ink2) }; Spacer(); Image(systemName: "square.and.arrow.up").foregroundStyle(Color.ink2) }.contentShape(.rect)
    }
    private func rename() {
        let to = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !to.isEmpty else { return }
        Task { do { try await pi.rename(to); name = to; problem = nil; Feel.done() } catch { problem = Pi.explain(error) } }
    }
}

extension DeviceSheet {
    fileprivate static let license = """
    MIT License. Copyright (c) 2026 Raspberry Pi Ltd

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}

/// What leaves the phone. Readings yes, anything that identifies the Pi, its owner or its network no.
struct Export: Transferable {
    enum Body: Sendable { case ready(Data), table(@Sendable () async throws -> Data) }
    var body: Body, file: String

    static func snapshot(_ s: Snapshot) -> Export {
        var r = s
        r.node.id = "removed"; r.node.name = "Pi 5"; r.node.host = nil; r.node.bootId = "removed"
        r.network?.interface = nil; r.disk?.name = nil
        r.processes = nil // program names say what somebody does with their computer
        r.sources = r.sources?.mapValues { .init(ok: $0.ok, at: $0.at, error: $0.error == nil ? nil : "An error") }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return Export(body: .ready((try? e.encode(r)) ?? Data()), file: "pi5-readings.json")
    }
    @MainActor static func chart(_ pi: Pi) -> Export {
        let fields = ["socPct", "packV", "external", "piInputV", "watts", "temperatureC", "frequencyMHz", "load", "fanRPM"]
        return Export(body: .table {
            let h = try await pi.history(from: pi.piNow - 86_400, to: pi.piNow, points: 1500, fields: fields)
            return table(h, fields)
        }, file: "pi5-last-24-hours.csv")
    }
    static func table(_ h: History, _ fields: [String]) -> Data {
        var out = "time," + fields.joined(separator: ",") + "\n"
        for i in h.t.indices { out += "\(h.t[i])," + fields.map { h.fields[$0]?[i].map { "\($0)" } ?? "" }.joined(separator: ",") + "\n" }
        return Data(out.utf8)
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { e in
            let data: Data = switch e.body { case .ready(let d): d; case .table(let make): try await make() }
            let url = URL.temporaryDirectory.appending(path: e.file)
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
        .suggestedFileName { $0.file }
    }
}
