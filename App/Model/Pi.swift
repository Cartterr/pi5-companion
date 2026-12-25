import Foundation
import Network
import Observation
import SwiftUI
import UIKit

/// The one Pi this phone knows, whichever of its systems is running. Screens only read from here, the network only writes here.
@MainActor @Observable final class Pi {
    /// `live` means a fresh sample from this exact Pi. Everything else is shown as what it is.
    /// `unpaired` is about the system that is running. The other one may know this phone.
    enum Link: Equatable { case unpaired, searching, live, stale, lost }

    private(set) var link = Link.searching
    private(set) var trouble: String?
    private(set) var gone = true                        // no reading since the app was opened, or silent for 8 s. The drawing is dust
    private(set) var snapshot: Snapshot?
    private(set) var roundTrip: Double?                 // seconds, health request there and back
    private(set) var cores: [SIMD4<Float>] = []         // newest first, one per sample
    private(set) var events: [PiEvent] = []             // newest first
    private(set) var news: [PiEvent] = []               // what happened while the app was away
    private(set) var receipts: [Receipt] = []           // newest first
    private(set) var devices: Devices?
    private(set) var services: [Service] = []
    private(set) var capabilities: Capabilities?
    private(set) var charge: ChargeRun?
    private(set) var glance: UIImage?
    private(set) var lastFinished: Receipt?
    /// A command that did not work, for a few seconds. It lives here because iOS builds the bar again when the tint changes.
    private(set) var refused: Receipt?
    private(set) var isDemo = false
    /// A moment of the past the person is looking at. The drawing follows it, the live connection goes on underneath.
    var past: Past?

    struct Past: Equatable { var at: Double, soc: Double?, volts: Double?, external: Bool?, temperature: Double?, watts: Double? }

    private(set) var host = Vault.text("host") ?? Wireless.defaultHost
    private var system: String?                         // the id of the system that answered last
    private(set) var drive: String?                     // and what it started from, known before it is paired
    private(set) var systems = Vault.systems
    private var pass: Pass?
    private var api: Wireless? { pass.map { Wireless(host: host, pass: $0) } }

    private(set) var skew: Double = 0                   // the Pi's clock minus this phone's
    private var staleAfter: Double = 12
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    private let paths = NWPathMonitor()
    private var hadPath = true

    init() {
        if let d = try? Data(contentsOf: Self.lastFile), let s = try? JSONDecoder().decode(Snapshot.self, from: d) { snapshot = s; drive = s.node.drive; enter(s.node.id) }
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "demo") { isDemo = true; Demo.begin(name, on: self); return }
        #endif
        if systems.isEmpty { link = .unpaired }
        paths.pathUpdateHandler = { [weak self] p in
            let ok = p.status == .satisfied
            Task { @MainActor in self?.pathChanged(ok) }
        }
        paths.start(queue: .main)
    }

    // MARK: Time

    /// Seconds since the Pi took the sample on screen, measured against the Pi's own clock.
    func age(_ now: Date = .now) -> Double? { snapshot.map { max(0, now.timeIntervalSince1970 + skew - $0.capturedAt) } }
    var piNow: Double { Date.now.timeIntervalSince1970 + skew }
    /// The moment the screens speak about. Without a connection nothing goes on counting.
    var asOf: Double { link == .live ? piNow : snapshot?.capturedAt ?? piNow }
    var peek: Peek? { snapshot.map { Peek($0, skew: skew) } }

    /// The silence was asked for from this phone and the Pi had said yes. For a restart that explains five minutes, not more.
    var leaving: Receipt? {
        guard link != .live, let s = snapshot else { return nil }
        return receipts.first { r in
            guard r.state != "failed", r.unheard != true, let at = r.acceptedAt, at > s.capturedAt - 30 else { return false }
            return r.action == "shutdown" || (r.action == "reboot" && piNow - at < 300)
        }
    }

    // MARK: Connection

    func start() {
        guard loop == nil, !isDemo else { return }
        if link != .live, link != .unpaired { link = .searching }
        loop = Task { [weak self] in await self?.follow() }
        watch = Task { [weak self] in
            var tick = 0, silent = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                tick += 1
                if tick % 30 == 0, link == .live { keep(); Task { try? await self.measure() } }   // routes change and clocks get corrected
                if link == .live, let a = age(), a > staleAfter { link = .stale }
                silent = link == .lost ? silent + 1 : 0
                if silent > 8, !gone { gone = true }
            }
        }
    }

    /// Called when the app leaves the screen. Nothing keeps running and nothing waits to be sent later.
    func stop() {
        loop?.cancel(); watch?.cancel(); loop = nil; watch = nil
        guard !isDemo else { return }
        if link == .live { link = .stale }
        keep()
    }

    private func pathChanged(_ ok: Bool) {
        defer { hadPath = ok }
        guard ok, !hadPath, loop != nil else { return }
        loop?.cancel(); loop = Task { [weak self] in await self?.follow() }
    }

    private func follow() async {
        var wait = 0.4, forgotten: String?
        while !Task.isCancelled {
            do {
                let health = try await measure(patience: wait > 0.4 ? 8 : 4)   // a first try that hangs is better asked again soon
                let node = try health.running()
                if node.id != system { change(to: node.id) }
                drive = node.drive
                guard let api else { // this system does not know the phone. It may be paired any moment, or the Pi may start from its other drive
                    link = .unpaired; trouble = forgotten
                    try? await Task.sleep(for: .seconds(4))
                    continue
                }
                if link == .unpaired { link = .searching }
                forgotten = nil
                Task { [weak self] in await self?.catchUp(api) }
                for try await item in api.stream() {
                    if take(item) { wait = 0.4 }
                }
                throw Trouble.odd("The Pi closed the connection")
            } catch {
                if Task.isCancelled { return }
                if case Trouble.refused("unauthorized", _) = error { forgotten = "The Pi no longer knows this phone. Pair it again"; forgetHere(); trouble = forgotten; continue }
                trouble = Self.explain(error)
                if link != .unpaired { link = .lost }
            }
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 1.8, 3)       // only runs while somebody is looking
        }
    }

    /// Another system of the Pi is running than the one on screen. Nothing the first one said is true for this one, not even its receipts.
    private func change(to id: String) {
        remember(); clear(); enter(id)
    }
    /// What this phone keeps about one system.
    private func enter(_ id: String) {
        system = id; pass = Vault.pass(id)
        if let d = UserDefaults.standard.data(forKey: "receipts@" + id), let r = try? JSONDecoder().decode([Receipt].self, from: d) {
            receipts = r.map { r in guard r.running else { return r }; var r = r; r.state = "unknown"; r.message = "The app was closed before the Pi could say"; return r }
        }
    }
    private func clear() {
        snapshot = nil; cores = []; events = []; news = []; receipts = []; devices = nil; services = []; capabilities = nil; charge = nil; glance = nil; past = nil; refused = nil
        gone = true
        if link != .unpaired { link = .searching }
    }
    private func name(_ what: String) -> String { what + "@" + (system ?? "") }

    /// False only when the system that runs has said so.
    var desktop: Bool { snapshot?.node.desktop != false }
    func knows(_ drive: String) -> Bool { systems.values.contains(drive) }
    /// The other system knows this phone although the one that runs does not.
    var friend: String? { systems.first { $0.key != system }?.value }
    /// What the Pi drew the last time this phone saw it run from that drive.
    func lastSeen(_ drive: String) -> (at: Double, watts: Double)? {
        #if DEBUG
        if isDemo { return drive == "usb" ? (piNow - 90_000, 4.61) : (piNow - 90_000, 1.93) }
        #endif
        guard let id = systems.first(where: { $0.value == drive })?.key, let v = UserDefaults.standard.array(forKey: "seen@" + id) as? [Double], v.count == 2 else { return nil }
        return (v[0], v[1])
    }
    private func remember() { if let s = snapshot, s.node.id == system, let w = s.power.watts { UserDefaults.standard.set([s.capturedAt, w], forKey: name("seen")) } }

    /// Response time, clock difference and which system answers. The first request also pays for opening the connection, so `catchUp` asks once more.
    @discardableResult private func measure(patience: Double = 8) async throws -> Health {
        let api = Wireless(host: host)
        #if DEBUG
        _ = Self.launched
        #endif
        let t0 = Date.now
        var h: Health = try await api.get("/v1/health", patience: patience)
        #if DEBUG
        if Date.now.timeIntervalSince(Self.launched) < UserDefaults.standard.double(forKey: "other") { h.node = .init(id: "other", drive: "usb") } // as if the Pi had started from its other drive
        #endif
        let t1 = Date.now
        guard h.schema == 1 else { throw Trouble.odd("The Pi speaks a newer version. Update the app") }
        roundTrip = t1.timeIntervalSince(t0)
        skew = h.now - (t0.timeIntervalSince1970 + t1.timeIntervalSince1970) / 2
        return h
    }

    private func catchUp(_ api: Wireless) async {
        _ = try? await measure()
        async let c: Capabilities? = try? api.get("/v1/capabilities")
        async let e: Events? = try? api.get("/v1/events", query: ["limit": "100"])
        async let d: Void = refreshDevices()
        async let s: Void = refreshServices()
        async let r: Void = refreshCharge()
        if let c = await c { capabilities = c; staleAfter = c.staleAfterS ?? 12 }
        if let e = await e {
            events = e.events
            let seen = UserDefaults.standard.integer(forKey: name("seenEvent"))
            // What nobody has read yet stays new, however often the connection comes and goes meanwhile.
            if seen > 0 { news = e.events.filter { e in e.id > seen || news.contains { $0.id == e.id } } }
            if let last = e.last { UserDefaults.standard.set(last, forKey: name("seenEvent")) }
        }
        _ = await (d, s, r)
        await settleUnknown(api)
    }

    /// Returns true when the item proves the link is good again.
    private func take(_ item: Wireless.Item) -> Bool {
        switch item {
        case .snapshot(let s): accept(s); return true
        case .event(let e): accept(e)
        case .receipt(let r): accept(r)
        case .beat: // it answers, it just has nothing new to tell
            if link == .searching || link == .lost { link = .stale; trouble = nil }
            return true
        }
        return false
    }

    func accept(_ s: Snapshot) {
        let booted = snapshot.map { $0.node.bootId != s.node.bootId } ?? false
        let now = Date.now.timeIntervalSince1970
        if let old = snapshot, !booted, s.capturedAt < old.capturedAt {
            guard s.seq > old.seq else { return }       // a delayed packet must not overwrite what is already on screen
            skew = s.capturedAt - now                   // the Pi's clock was set back
        }
        skew = max(skew, s.capturedAt - now)            // or forward, because no sample comes from the future
        if booted { Task { if let api { await catchUp(api) } } }
        if abs(s.capturedAt - (snapshot?.capturedAt ?? 0)) > 5 { cores = [] }   // the relief promises one line a second
        snapshot = s
        if booted { for r in receipts where r.action == "reboot" && (r.running || r.state == "unknown") { accept(r) } }
        if let l = s.cpu.load, l.count >= 4 {
            cores.insert(SIMD4(Float(l[0]), Float(l[1]), Float(l[2]), Float(l[3])), at: 0)
            if cores.count > Int(STAGE_HISTORY) { cores.removeLast() }
        }
        trouble = nil; gone = false
        let fresh = (age() ?? 0) <= staleAfter
        if (link == .live) != fresh || link == .searching { link = fresh ? .live : .stale }
    }
    func accept(_ e: PiEvent) {
        guard !events.contains(where: { $0.id == e.id }) else { return }
        events.insert(e, at: 0)
        if events.count > 200 { events.removeLast() }
        if !isDemo { UserDefaults.standard.set(max(e.id, UserDefaults.standard.integer(forKey: name("seenEvent"))), forKey: name("seenEvent")) }
        if e.kind.hasPrefix("usb") || e.kind.hasPrefix("power") { Task { await refreshDevices() } }
        if e.kind.hasPrefix("service") { Task { await refreshServices() } }
        if e.kind.hasPrefix("charge") || e.kind.hasPrefix("power") { Task { await refreshCharge() } }
    }
    func accept(_ r: Receipt) {
        var r = r
        // A start in the minutes after the order was accepted is the proof of a restart.
        if r.action == "reboot", r.running || r.state == "unknown", let at = r.acceptedAt, let start = snapshot?.node.bootedAt, start > at, start - at < 600 { r.state = "done"; r.finishedAt = start; r.message = "The Pi started again" }
        let before = receipts.first { $0.id == r.id }, open = before.map { $0.running || $0.state == "unknown" } ?? true
        if let i = receipts.firstIndex(where: { $0.id == r.id }) { receipts[i] = r } else { receipts.insert(r, at: 0) }
        if receipts.count > 40 { receipts.removeLast() }
        if !r.running, open, r.state != before?.state {
            lastFinished = r
            refused = r.state == "done" ? nil : r
            if refused != nil { Task { try? await Task.sleep(for: .seconds(6)); if refused?.id == r.id { refused = nil } } }
            if r.action == "glance", r.state == "done" { Task { await fetchGlance(r.id) } }
            if r.action == "restart" || r.action == "meter" { Task { await refreshServices() } }
        }
        if !isDemo { UserDefaults.standard.set(try? JSONEncoder().encode(receipts), forKey: name("receipts")) }
    }

    /// Only a live Pi that says it can do something is asked to do it.
    func can(_ action: String) -> Bool { link == .live && capabilities?.actions.first { $0.id == action }?.enabled == true }
    func busy(_ action: String, _ target: String? = nil) -> Bool { receipts.contains { $0.running && $0.action == action && (target == nil || $0.target == target) } }
    func seenNews() { news = [] }
    func refreshDevices() async { if let api, let d: Devices = try? await api.get("/v1/devices") { devices = d } }
    func refreshServices() async { if let api, let s: Services = try? await api.get("/v1/services") { services = s.services } }
    /// The Pi may answer that there is no run. No answer changes nothing.
    func refreshCharge() async {
        guard let api else { return }
        do { let r: ChargeRun? = try await api.get("/v1/charge"); if r?.whole ?? true { charge = r } } catch {}
    }

    func history(from: Double, to: Double, points: Int = 600, fields: [String]) async throws -> History {
        #if DEBUG
        if isDemo { return Demo.history(from: from, to: to, points: points, fields: fields) }
        #endif
        guard let api else { throw Trouble.notPaired }
        let h: History = try await api.get("/v1/history", query: ["from": String(Int(from)), "to": String(Int(to)), "points": String(points), "fields": fields.joined(separator: ",")])
        guard h.whole else { throw Trouble.odd("The Pi sent something this app does not understand") }
        return h
    }

    /// Pull to refresh asks the Pi to read its sensors again. It is a real round trip, not a spinner.
    func refresh() async {
        guard !isDemo else { try? await Task.sleep(for: .seconds(0.7)); return }
        if link != .live { // connecting again reads everything, and a Pi that does not answer cannot be asked for more
            again()
            for _ in 0..<40 where link == .searching { try? await Task.sleep(for: .milliseconds(200)) }
            return
        }
        if !busy("refresh") { _ = await act("refresh") }
        if let api { await catchUp(api) }
    }

    private func fetchGlance(_ id: String) async {
        if let api, let data = try? await api.data("/v1/glance/\(id)"), let image = UIImage(data: data) { glance = image; return }
        if let i = receipts.firstIndex(where: { $0.id == id }) { receipts[i].message = "The picture could not be fetched, ask again" }
    }

    // MARK: Pairing

    func pair(code: String, host: String) async throws {
        let health: Health = try await Wireless(host: host).get("/v1/health")
        let node = try health.running()
        let control = try Signer.make(.control, for: node.id), critical = try Signer.make(.critical, for: node.id)
        let phone = UIDevice.current.name, model = Self.machine
        let body = try JSONEncoder().encode(["code": code, "name": phone, "model": model, "controlKey": control.base64EncodedString(), "criticalKey": critical.base64EncodedString()])
        let answer: Paired = try await Wireless(host: host).send("POST", "/v1/pair", body: body)
        try Vault.keep(Pass(node: node.id, client: answer.clientId, token: answer.token), drive: node.drive)
        try Vault.write("host", Data(host.utf8))
        self.host = host; systems = Vault.systems; drive = node.drive
        if node.id != system { clear() }
        enter(node.id)
        link = .searching; trouble = nil
        again()
    }

    func rename(_ name: String) async throws {
        guard let api else { throw Trouble.notPaired }
        let _: JSON = try await api.send("PATCH", "/v1/clients/me", body: JSONEncoder().encode(["nodeName": name]))
        snapshot?.node.name = name
    }

    /// Forgets the running system here at once, then tells it to drop this phone's keys. Without a connection its list can be cleaned later.
    func unpair() async {
        let old = api
        forgetHere()
        again()
        if let old { let _: JSON? = try? await old.send("DELETE", "/v1/clients/me") }
    }
    private func forgetHere() {
        if let system { Vault.forget(system) }
        for k in ["receipts", "seenEvent", "seen"] { UserDefaults.standard.removeObject(forKey: name(k)) }
        try? FileManager.default.removeItem(at: Self.lastFile)
        systems = Vault.systems; pass = nil; trouble = nil
        link = .unpaired; clear()
    }
    private func again() { loop?.cancel(); watch?.cancel(); loop = nil; watch = nil; start() }

    // MARK: Commands

    /// Signs, sends once and follows one command. It is never sent again, not even after a reconnection.
    @discardableResult
    func act(_ action: String, target: String? = nil, params: [String: String] = [:], level: Signer.Level = .control, reason: String = "") async -> Receipt {
        let id = UUID().uuidString.lowercased()
        var r = Receipt(id: id, action: action, target: target, state: "sending", acceptedAt: piNow, finishedAt: nil, message: nil, proof: nil, unheard: true)
        func fail(_ why: String) -> Receipt { r.state = "failed"; r.finishedAt = piNow; r.message = why; accept(r); return r }
        #if DEBUG
        if isDemo { return await Demo.act(r, on: self) }
        #endif
        guard let api, let boot = snapshot?.node.bootId else { return fail("This phone is not paired, nothing was sent") }
        guard link == .live else { return fail("The Pi is not live, nothing was sent") }
        accept(r)
        do {
            let answer = try await api.order(id, action, target: target, params: params, boot: boot, at: piNow, level: level, reason: reason)
            accept(answer)
            if answer.state == "unknown" { settleSoon(api) } // the Pi has it but was too busy to say more
            return await outcome(of: answer, api)
        } catch {
            if let known = receipts.first(where: { $0.id == id }), known.state != "sending" { return await outcome(of: known, api) } // the stream was faster than the broken answer
            let never = switch error {
            case let e as URLError: [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost].contains(e.code)
            case Trouble.http, is DecodingError: false
            default: true
            }
            if never { return fail(Self.explain(error)) }
            // It may have arrived. Say so and look the receipt up instead of guessing.
            r.state = "unknown"; r.message = "The connection broke before the Pi could answer"; accept(r)
            settleSoon(api)
            return r
        }
    }

    private func outcome(of r: Receipt, _ api: Wireless) async -> Receipt {
        var now = r
        for _ in 0..<40 where now.running {
            if r.action == "shutdown", link == .lost { break } // the silence is the answer
            try? await Task.sleep(for: .milliseconds(500))
            now = receipts.first { $0.id == r.id } ?? now
            if now.running, let polled: Receipt = try? await api.get("/v1/actions/\(r.id)") { accept(polled); now = polled }
        }
        if now.running, link != .live {
            now.state = "unknown"
            now.message = r.action == "shutdown" ? "The Pi went silent, which is all this phone can see" : "The Pi went silent before it could say"
            accept(now)
        }
        return now
    }
    private func settleSoon(_ api: Wireless) { if link == .live { Task { try? await Task.sleep(for: .seconds(2)); await settleUnknown(api) } } }
    /// Commands whose answer got lost are looked up, never repeated.
    private func settleUnknown(_ api: Wireless) async {
        for r in receipts where (r.state == "running" || r.state == "unknown") && (r.acceptedAt ?? 0) > piNow - 86_400 {
            do { accept(try await api.get("/v1/actions/\(r.id)") as Receipt) }
            catch Trouble.refused("not_found", _) { var lost = r; lost.state = "unknown"; lost.message = "The Pi has no record of it"; accept(lost) }
            catch {}
        }
    }

    // MARK: Small things

    #if DEBUG
    private static let launched = Date.now
    #endif
    private static let lastFile = URL.applicationSupportDirectory.appending(path: "last.json")
    private func keep() {
        remember()
        guard let snapshot, let d = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? d.write(to: Self.lastFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private static var machine: String { var u = utsname(); uname(&u); return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }

    static func explain(_ error: Error) -> String {
        switch error {
        case let e as URLError:
            switch e.code {
            case .notConnectedToInternet: "This phone is offline"
            case .cannotFindHost, .dnsLookupFailed: "No such name, Tailscale may be off"
            case .cannotConnectToHost: "The Pi is there, its service is not"
            case .timedOut: "The Pi did not answer in time"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate: "Its certificate could not be verified"
            default: "The connection dropped"
            }
        case Trouble.http(502), Trouble.http(503), Trouble.http(504): "The Pi is there, its service is not"
        case let e as Trouble: e.localizedDescription
        case is DecodingError: "The Pi sent something this app does not understand"
        default: error.localizedDescription
        }
    }

    #if DEBUG
    func demoSet(link: Link, trouble: String? = nil, snapshot: Snapshot?, charge: ChargeRun?, devices: Devices?, services: [Service], capabilities: Capabilities?, events: [PiEvent], news: [PiEvent], cores: [SIMD4<Float>]) {
        drive = snapshot?.node.drive ?? drive
        self.link = link; gone = ![.live, .stale].contains(link); self.trouble = trouble; self.snapshot = snapshot; self.charge = charge; self.devices = devices; self.services = services
        self.capabilities = capabilities; self.events = events; self.news = news; self.cores = cores; roundTrip = 0.034; receipts = []
    }
    func demoClock(_ s: Double) { skew = s }
    func demoLink(_ l: Link, gone g: Bool) { link = l; gone = g; trouble = l == .lost ? "The Pi did not answer in time" : nil }
    func demoGlance(_ image: UIImage) { glance = image }
    #endif
}

// MARK: What the drawing needs to know

extension Pi {
    func drawing(calm: Bool, paper: Bool) -> StageState {
        var d = StageState()
        d.calm = calm; d.paper = paper ? 1 : 0
        switch link {
        case .live: d.link = .live
        case .unpaired: d.link = .dust
        default: d.link = gone || leaving != nil ? .dust : .stale   // the ink is the connection
        }
        guard let s = snapshot else { return d }
        d.charge = s.power.socPct.map { Float($0 / 100) }
        d.volts = s.power.packV.map(Float.init)
        d.adapter = s.power.external
        d.rising = s.power.trend.map { $0.pctPerHour > 0.3 && (s.power.socPct ?? 0) < 100 }
        d.watts = s.power.watts.map(Float.init)
        d.temperature = s.cpu.temperatureC.map(Float.init)
        if let l = s.cpu.load, l.count >= 4 { d.cores = SIMD4(Float(l[0]), Float(l[1]), Float(l[2]), Float(l[3])) }
        d.fan = s.cpu.fanRPM.map(Float.init)
        d.network = Float((s.network?.rxBps ?? 0) + (s.network?.txBps ?? 0))
        d.disk = Float((s.disk?.readBps ?? 0) + (s.disk?.writeBps ?? 0))
        d.throttled = (s.cpu.firmwareFlags ?? 0) & 0xF != 0
        d.history = cores
        func used(_ port: String) -> Float { devices?.usb.contains { $0.port == port } == true ? 1 : 0 }
        d.sticks = V2(used("USB 2"), used("USB 3"))
        d.card = s.node.drive == "sd"
        if let past { // the drawing travels with the finger
            d.replay = true; d.rising = nil; d.today = d.charge
            d.charge = past.soc.map { Float($0 / 100) }
            d.volts = past.volts.map(Float.init)
            d.adapter = past.external
            d.temperature = past.temperature.map(Float.init) ?? d.temperature
            d.watts = past.watts.map(Float.init)
        }
        return d
    }
}
