#if DEBUG
import UIKit

/// Deterministic states for looking at the design without a Pi. Only in debug builds, only with `-demo name`, always labelled on screen.
@MainActor enum Demo {
    static var ticker: Task<Void, Never>?
    static let boot = 4_800.0

    static func begin(_ name: String, on pi: Pi) {
        let now = Date.now.timeIntervalSince1970
        if name == "full" { elapsed = known.last!.0; done = true }
        var s = sample(now)
        switch name {
        case "battery": s.power.input = "battery"; s.power.socPct = 62.4; s.power.packV = 3.94; s.power.inputSince = now - 2_640; s.power.trend = .init(pctPerHour: -14.2, spanS: 1800, samples: 120); s.power.piInputV = 5.08
        case "low": s.power.input = "battery"; s.power.socPct = 6.8; s.power.packV = 3.42; s.power.inputSince = now - 12_400; s.power.trend = .init(pctPerHour: -12.1, spanS: 1800, samples: 120)
        case "full": s.power.socPct = 100; s.power.packV = 4.19; s.power.trend = .init(pctPerHour: 0.1, spanS: 1800, samples: 120); s.charge?.complete = true; s.charge?.firstFullAt = now - 600
        case "hot": s.cpu.temperatureC = 82.6; s.cpu.frequencyMHz = 1500; s.cpu.fanRPM = 7800; s.cpu.firmwareFlags = 0xE000E; s.cpu.load = [0.98, 0.94, 1, 0.97]; s.power.watts = 11.8
        case "card":
            s.node.host = "pi5-cpp"; s.node.drive = "sd"; s.node.desktop = false; s.node.kernel = "6.18.50"
            s.power.input = "battery"; s.power.socPct = 87.4; s.power.packV = 4.067; s.power.inputSince = now - 2_880; s.power.trend = .init(pctPerHour: -6.1, spanS: 1800, samples: 120); s.power.watts = 1.93
            s.cpu.temperatureC = 48.2; s.cpu.frequencyMHz = 1500; s.cpu.minMHz = 1500; s.cpu.maxMHz = 1500; s.cpu.governor = "powersave"; s.charge = nil
            s.disk = .init(name: "mmcblk0p2", label: "microSD card", total: 31_138_512_896, free: 7_838_315_315, readBps: 0, writeBps: 12_000)
            s.processes = [.init(name: "mediamtx", cpu: 0.012, memory: 38_000_000), .init(name: "tailscaled", cpu: 0.006, memory: 61_000_000), .init(name: "python3", cpu: 0.003, memory: 27_000_000), .init(name: "systemd", cpu: 0.001, memory: 14_000_000)]
        case "blind": s.power.input = nil; s.power.socPct = nil; s.power.packV = nil; s.power.trend = nil; s.power.inputSince = nil; s.cpu.fanRPM = nil; s.sources?["gauge"] = .init(ok: false, at: nil, error: "The gauge did not answer at 0x36"); s.sources?["adapter"] = .init(ok: false, at: nil, error: "The adapter line could not be read")
        default: break
        }
        if name == "unpaired" { pi.demoSet(link: .unpaired, snapshot: nil, charge: nil, devices: nil, services: [], capabilities: nil, events: [], news: [], cores: []); return }
        if name == "searching" { pi.demoSet(link: .searching, snapshot: nil, charge: nil, devices: nil, services: [], capabilities: nil, events: [], news: [], cores: []); return }
        let lost = name == "lost" || name == "stale"
        if lost { s.capturedAt = now - 754 }
        let cores = (0..<64).map { i -> SIMD4<Float> in
            func n(_ k: Float) -> Float { let t = Float(i); return max(0.03, 0.42 * (0.5 + 0.5 * sin(t * 0.21 * k + k * 2.1)) * (0.55 + 0.45 * sin(t * 0.077 * (k + 1) + k)) * (name == "hot" ? 2.3 : 1)) }
            return SIMD4(n(1), n(2.3), n(1.6), n(3.1))
        }
        let card = name == "card"
        var devices = devices(now), capabilities = capabilities, services = services(now)
        if card {
            devices.usb = []; capabilities.actions.removeAll { ["glance", "meter"].contains($0.id) }
            services = services.filter { ["x1202-power", "tailscaled"].contains($0.id) } + [Service(id: "mediamtx", label: "Rover video", state: "active", since: now - boot, restartable: false, why: "The rover needs it, so it is read only here"),
                                                                                         Service(id: "power-guard", label: "Rover power guard", state: "active", since: now - boot, restartable: false, why: "It protects the rover video when the supply dips")]
        }
        pi.demoSet(link: name == "lost" ? .lost : (lost ? .stale : .live), trouble: name == "lost" ? "The Pi did not answer in time" : nil, snapshot: s, charge: card ? nil : run(now), devices: devices,
                   services: services, capabilities: capabilities, events: events(now), news: name == "charging" || name == "battery" ? Array(events(now).prefix(3)) : [], cores: cores)
        try? Vault.write("example", JSONEncoder().encode(Peek(s, skew: 0))) // the widgets of a debug build show this while no Pi is paired
        try? Vault.write("example.history", JSONEncoder().encode(history(from: now - 6 * 3600, to: now, points: 160, fields: ["socPct", "external"])))
        for (i, r) in [("identify", nil, "done", card ? "The light blinked" : "The screen rippled and the light blinked", 6.2), ("restart", "jellyfin", "done", "Jellyfin is running again", 3.4), ("glance", nil, "failed", "Nobody is logged in to the desktop", 0.4)].enumerated().reversed() as [(Int, (String, String?, String, String, Double))] {
            pi.accept(Receipt(id: "demo-\(i)", action: r.0, target: r.1, state: r.2, acceptedAt: now - Double(i) * 340 - 60, finishedAt: now - Double(i) * 340 - 60 + r.4, message: r.3, proof: nil))
        }
        guard !lost else { return }
        let then = UserDefaults.standard.string(forKey: "then") // something that happens after five seconds, to film it
        ticker = Task {
            var i = 0.0, hot = name == "hot"
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                i += 1
                guard var n = pi.snapshot else { continue }
                n.seq += 1; n.capturedAt = Date.now.timeIntervalSince1970 - 0.2
                switch (then, i) {
                case ("unplug", 5), ("unplug", 13): toggleAdapter(pi); continue
                case ("lost", 5...19): pi.demoLink(.lost, gone: i > 11); continue
                case ("hot", 5): hot = true; n.cpu.temperatureC = 82.6; n.cpu.frequencyMHz = 1500; n.cpu.fanRPM = 7800; n.cpu.firmwareFlags = 0xE000E
                case ("full", 5): n.power.socPct = 100; n.power.packV = 4.2; n.power.trend = nil; pi.accept(PiEvent(id: 200, at: n.capturedAt, kind: "charge.full", severity: "info", title: "The gauge reads 100%", detail: nil))
                default: break
                }
                n.cpu.load = (0..<4).map { c in let k = Double(c) * 1.7 + 1; return max(0.02, min(1, (hot ? 0.9 : 0.24) * (0.6 + 0.5 * sin(i * 0.31 * k + k)) + 0.05)) }
                if !hot, n.cpu.temperatureC != nil { n.cpu.temperatureC = (name == "card" ? 48 : 57.6) + 1.6 * sin(i * 0.07) }
                if let w = n.power.watts { n.power.watts = w + 0.12 * sin(i * 0.4) }
                n.network?.rxBps = 2200 + 1800 * abs(sin(i * 0.3)); n.disk?.writeBps = i.truncatingRemainder(dividingBy: 9) < 2 ? 380_000 : 0
                pi.accept(n)
            }
        }
    }

    static func toggleAdapter(_ pi: Pi) {
        guard var n = pi.snapshot else { return }
        n.power.input = n.power.input == "external" ? "battery" : "external"; n.power.inputSince = Date.now.timeIntervalSince1970; n.power.trend = nil
        n.capturedAt = Date.now.timeIntervalSince1970
        pi.accept(n)
    }

    static func act(_ r: Receipt, on pi: Pi) async -> Receipt {
        var r = r
        pi.accept(r)
        try? await Task.sleep(for: .milliseconds(260))
        r.state = "running"; r.message = "Working"; pi.accept(r)
        try? await Task.sleep(for: .seconds(r.action == "identify" ? 3 : 1))
        r.state = "done"; r.finishedAt = Date.now.timeIntervalSince1970; r.message = r.action == "identify" ? "The screen rippled and the light blinked" : "Done"
        r.proof = r.action == "identify" ? ["light": .text("put back"), "screen": .text("shown")] : [:]
        pi.accept(r)
        if r.action == "glance" { pi.demoGlance(desktop) }
        return r
    }
    /// Stands in for a picture of the Pi's screen.
    static let desktop = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 720)).image { c in
        UIColor(red: 0.10, green: 0.13, blue: 0.20, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        UIColor(white: 1, alpha: 0.10).setFill(); c.fill(CGRect(x: 0, y: 0, width: 1280, height: 34)); UIBezierPath(roundedRect: CGRect(x: 560, y: 120, width: 620, height: 420), cornerRadius: 12).fill()
        ("Example picture" as NSString).draw(at: CGPoint(x: 80, y: 320), withAttributes: [.font: UIFont.systemFont(ofSize: 44, weight: .light), .foregroundColor: UIColor(white: 1, alpha: 0.7)])
    }

    static func sample(_ now: Double) -> Snapshot {
        Snapshot(schema: 1, seq: 1, capturedAt: now - 0.3,
                 node: .init(id: "demo", name: "Pi 5", model: "Raspberry Pi 5 Model B Rev 1.1", host: "pi5", bootId: "demo-boot", bootedAt: now - boot, os: "Debian 13", kernel: "6.18.60", drive: "usb", desktop: true),
                 power: .init(input: "external", inputSince: now - elapsed, packV: at(elapsed).volts, socPct: (at(elapsed).soc * 256).rounded(.down) / 256, gaugeAt: now - 2, piInputV: 5.163, watts: 4.61,
                              rails: [.init(name: "VDD_CORE", v: 0.8712, a: 1.93), .init(name: "3V3_SYS", v: 3.31, a: 0.18), .init(name: "1V8_SYS", v: 1.8, a: 0.22), .init(name: "DDR_VDD2", v: 1.1, a: 0.31),
                                      .init(name: "0V8_SW", v: 0.8, a: 0.42), .init(name: "1V1_SYS", v: 1.1, a: 0.25), .init(name: "3V7_WL_SW", v: 3.7, a: 0.09), .init(name: "HDMI", v: 5.12, a: 0.02)],
                              declaredSupplyMA: 5000, protection: "armed", protectionV: 3.3, trend: .init(pctPerHour: (at(elapsed).soc - at(elapsed - 1800).soc) * 2, spanS: 1800, samples: 120)),
                 cpu: .init(temperatureC: 58.2, frequencyMHz: 1500, governor: "schedutil", minMHz: 1500, maxMHz: 2400, load: [0.22, 0.07, 0.36, 0.12], average: [0.24, 0.24, 0.26], fanRPM: 3597, firmwareFlags: 0),
                 memory: .init(total: 17_001_807_872, used: 1_081_344_000, available: 15_920_463_872, cached: 2_494_562_304, swapTotal: 2_147_467_264, swapUsed: 0),
                 disk: .init(name: "sda", label: "USB boot drive", total: 126_701_535_232, free: 86_973_087_744, readBps: 0, writeBps: 41_230),
                 network: .init(interface: "wlan0", rxBps: 1200, txBps: 5300, signalDbm: -56, tailscale: true),
                 processes: [.init(name: "jellyfin", cpu: 0.021, memory: 312_000_000), .init(name: "labwc", cpu: 0.012, memory: 84_000_000), .init(name: "python3", cpu: 0.009, memory: 46_000_000),
                             .init(name: "tailscaled", cpu: 0.006, memory: 61_000_000), .init(name: "wayvnc", cpu: 0.004, memory: 22_000_000), .init(name: "systemd", cpu: 0.001, memory: 14_000_000)],
                 charge: .init(startedAt: now - elapsed, elapsedS: elapsed, complete: false, firstFullAt: nil),
                 sources: ["adapter": .init(ok: true, at: now, error: nil), "gauge": .init(ok: true, at: now - 2, error: nil), "firmware": .init(ok: true, at: now - 2, error: nil), "system": .init(ok: true, at: now, error: nil)])
    }

    /// The real run of 24 December 2026. Seconds since the adapter was connected, charge, pack voltage.
    static let known: [(Double, Double, Double)] = [
        (0, 0, 3.219), (50, 0, 3.283), (125, 0, 3.335), (381, 0.09, 3.442), (837, 0.80, 3.530), (1700, 1.81, 3.580), (2406, 2.51, 3.631), (3126, 4.46, 3.683), (4027, 7.84, 3.729), (4928, 12.06, 3.765), (5663, 16.20, 3.800),
        (6264, 20.51, 3.836), (6775, 24.81, 3.871), (7198, 29.11, 3.901), (7575, 33.41, 3.926), (7936, 37.58, 3.950), (8252, 41.59, 3.967), (8567, 45.68, 3.985), (8882, 50.01, 4.001), (9198, 54.09, 4.015), (9513, 58.21, 4.030),
        (9828, 62.24, 4.045), (10174, 66.28, 4.065), (10549, 70.44, 4.091), (10924, 74.54, 4.121), (11315, 78.62, 4.152), (11720, 82.70, 4.165), (12230, 86.77, 4.168), (13011, 90.85, 4.169), (13912, 93.70, 4.170), (14813, 95.44, 4.171),
        (15716, 96.55, 4.173), (16617, 97.34, 4.175), (17007, 97.66, 4.175), (17127, 97.81, 4.186), (17308, 97.81, 4.160), (17488, 97.66, 4.156), (18509, 96.71, 4.150), (19575, 96.08, 4.148)]
    /// How far the example run has come. `-elapsed 9850` looks at another moment of it.
    static var elapsed = { let e = UserDefaults.standard.double(forKey: "elapsed"); return e > 0 ? e : 5_640 }()
    static var done = false
    static func at(_ e: Double) -> (soc: Double, volts: Double) {
        guard let i = known.firstIndex(where: { $0.0 >= e }) else { return (known.last!.1, known.last!.2) }
        guard i > 0 else { return (known[0].1, known[0].2) }
        let a = known[i - 1], b = known[i], k = (e - a.0) / (b.0 - a.0)
        return (a.1 + (b.1 - a.1) * k, a.2 + (b.2 - a.2) * k)
    }
    /// When the run passed a step, nil when it has not yet.
    static func passed(_ pct: Double) -> Double? {
        guard let i = known.firstIndex(where: { $0.1 >= pct }), i > 0 else { return nil }
        let a = known[i - 1], b = known[i], e = a.0 + (b.0 - a.0) * (pct - a.1) / (b.1 - a.1)
        return e <= elapsed ? e : nil
    }

    static func history(from: Double, to: Double, points: Int, fields: [String]) -> History {
        let now = Date.now.timeIntervalSince1970, start = now - elapsed
        var t: [Double] = [], f: [String: [Double?]] = Dictionary(uniqueKeysWithValues: fields.map { ($0, []) })
        let step = max(15, (to - from) / Double(points))
        var x = max(from, start - 5_400)
        while x <= min(to, now) {
            let e = x - start
            if !(e > 40 && e < 1_110 && Int(e / step) % 9 != 0) { // the early readings were few and far between
                t.append(x)
                let c = e >= 0 ? at(e) : (soc: max(0, -e / 5_400 * 9), volts: 3.22 + -e / 5_400 * 0.35)
                let wobble = sin(x / 1_400) + 0.5 * sin(x / 530 + 1) + 0.12 * sin(x / 41)
                let v: [String: Double?] = ["socPct": (c.soc * 256).rounded() / 256, "packV": (c.volts * 800).rounded() / 800, "piInputV": 5.162 + 0.004 * wobble, "watts": 4.5 + 0.5 * wobble, "temperatureC": 57 + 2.2 * wobble,
                                            "frequencyMHz": wobble > 0.8 ? 2400 : 1500, "load": max(0.02, 0.16 + 0.1 * wobble), "fanRPM": 3580 + 40 * wobble, "memory": 1.08e9, "external": e >= 0 ? 1 : 0]
                for k in fields { f[k]?.append(v[k] ?? nil) }
            }
            x += step
        }
        var gaps: [[Double]] = []
        for (a, b) in zip(t, t.dropFirst()) where b - a > step * 3 { gaps.append([a, b]) }
        return History(from: from, to: to, every: step, t: t, fields: f, gaps: gaps, boots: [now - boot], extremes: nil)
    }

    static func run(_ now: Double) -> ChargeRun {
        let start = now - elapsed, e = Array(stride(from: 1_129.0, through: elapsed, by: 15))
        var steps = stride(from: 5.0, through: 95, by: 5).compactMap { p in passed(p).map { ChargeRun.Milestone(pct: p, at: start + $0, elapsedS: $0) } }
        if done { steps.append(.init(pct: 100, at: now - 600, elapsedS: elapsed - 600)) }
        return ChargeRun(startedAt: start, elapsedS: elapsed, complete: done, firstFull: done ? .init(at: now - 600, elapsedS: elapsed - 600) : nil, samples: e.count, errors: 0, disconnects: 0, gaps: 0, t: e.map { start + $0 }, packV: e.map { at($0).volts }, socPct: e.map { at($0).soc }, milestones: steps)
    }

    static func devices(_ now: Double) -> Devices {
        let names = ["3V3", "5V", "GPIO2", "5V", "GPIO3", "GND", "GPIO4", "GPIO14", "GND", "GPIO15", "GPIO17", "GPIO18", "GPIO27", "GND", "GPIO22", "GPIO23", "3V3", "GPIO24", "GPIO10", "GND", "GPIO9", "GPIO25", "GPIO11", "GPIO8", "GND",
                     "GPIO7", "ID_SD", "ID_SC", "GPIO5", "GND", "GPIO6", "GPIO12", "GPIO13", "GND", "GPIO19", "GPIO16", "GPIO26", "GPIO20", "GND", "GPIO21"]
        let header = names.enumerated().map { i, n -> Devices.Pin in
            let pin = i + 1, bcm = n.hasPrefix("GPIO") ? Int(n.dropFirst(4)) : (n == "ID_SD" ? 0 : n == "ID_SC" ? 1 : nil)
            let kind = n.hasSuffix("V3") || n == "5V" ? "power" : n == "GND" ? "ground" : n.hasPrefix("ID") ? "id" : "gpio"
            let claimed = [3, 5, 31, 36].contains(pin)
            return .init(pin: pin, name: n, kind: kind, bcm: bcm, mode: pin == 3 ? "SDA1" : pin == 5 ? "SCL1" : pin == 31 || kind == "id" ? "input" : bcm == nil ? nil : "unused",
                         pull: bcm == nil ? nil : (bcm! < 9 ? "up" : "down"), level: claimed && pin != 36 || kind == "id" ? 1 : nil, consumer: pin == 3 || pin == 5 ? "kernel" : nil, claim: claimed ? "geekworm.x1202" : nil,
                         note: pin == 31 ? "High means the adapter is connected" : pin == 36 ? "Charging control, never touched by this app" : pin == 3 || pin == 5 ? "Talks to the fuel gauge" : nil)
        }
        return Devices(at: now, header: header,
                       usb: [.init(path: "1-2", parent: nil, port: "USB 2", vendor: "Huasheng Electronics", product: "USB2.0 HUB", vid: "214b", pid: "7250", mbps: 480, classes: ["Hub"], drivers: ["hub"], role: nil),
                             .init(path: "1-2.1", parent: "1-2", port: "USB 2", vendor: "Logitech, Inc.", product: "Unifying Receiver", vid: "046d", pid: "c52b", mbps: 12, classes: ["HID"], drivers: ["usbhid"], role: nil),
                             .init(path: "4-1", parent: nil, port: "USB 3", vendor: "Silicon Motion", product: "Flash Drive", vid: "090c", pid: "1000", mbps: 5000, classes: ["Mass Storage"], drivers: ["usb-storage"], role: "boot")],
                       hat: nil,
                       adapters: [.init(id: "raspberrypi.pi5", kind: "board", version: 1, label: "Raspberry Pi 5", presence: "detected", health: "ok", detail: "Model B Rev 1.1, 16 GB", metrics: ["temperatureC", "load", "watts"], actions: ["identify"], claims: [], permissions: ["read", "control"]),
                                  .init(id: "geekworm.x1202", kind: "power", version: 1, label: "Geekworm X1202", presence: "configured", health: "ok", detail: "Four 18650 cells in parallel under the Pi", metrics: ["packV", "socPct", "input"], actions: [], claims: ["pin:3", "pin:5", "pin:31", "pin:36"], permissions: ["read"]),
                                  .init(id: "fan", kind: "cooling", version: 1, label: "Case fan", presence: "detected", health: "ok", detail: "Runs by itself, the firmware sets the speed", metrics: ["fanRPM"], actions: [], claims: [], permissions: ["read"]),
                                  .init(id: "flipper", kind: "radio", version: 1, label: "Flipper Zero", presence: "absent", health: "unknown", detail: "Not plugged in", metrics: [], actions: [], claims: [], permissions: [])])
    }

    static func services(_ now: Double) -> [Service] {
        [.init(id: "x1202-power", label: "Low battery protection", state: "active", since: now - boot, restartable: false, why: "It protects the cells, so it is read only here"),
         .init(id: "x1202-charge-20261224", label: "Charge recorder", state: "active", since: now - 4_500, restartable: false, why: "It is timing the charge right now"),
         .init(id: "x1202-meter", label: "Desktop meter", state: "active", since: now - boot, restartable: false, why: "Use its own switch above"),
         .init(id: "tailscaled", label: "Tailscale", state: "active", since: now - boot, restartable: false, why: "This phone reaches the Pi through it"),
         .init(id: "jellyfin", label: "Jellyfin", state: "active", since: now - boot, restartable: true, why: nil), .init(id: "ollama", label: "Ollama", state: "active", since: now - boot, restartable: true, why: nil),
         .init(id: "novnc", label: "Screen sharing in the browser", state: "active", since: now - boot, restartable: true, why: nil), .init(id: "talkbox", label: "Talkbox", state: "active", since: now - boot, restartable: true, why: nil),
         .init(id: "flipper-mcp", label: "Flipper bridge", state: "failed", since: now - 900, restartable: true, why: nil)]
    }

    static let capabilities: Capabilities = {
        func a(_ id: String, _ label: String, _ level: String, _ risk: String, _ effect: String, _ caution: String? = nil) -> Capabilities.Action { .init(id: id, label: label, level: level, risk: risk, targets: nil, enabled: true, why: nil, effect: effect, caution: caution) }
        let c = "The timed charge run is still recording and would be cut short"
        return Capabilities(version: "1.0.0", schema: 1, staleAfterS: 12, actions: [
            a("identify", "Identify", "control", "harmless", "Ripples on the Pi's screen and blinks its light for 6 seconds"), a("refresh", "Read again", "control", "harmless", "Reads every sensor now"),
            a("mark", "Mark this moment", "control", "harmless", "Leaves a note on the timeline"), a("meter", "Desktop meter", "control", "harmless", "Shows or hides the battery meter on the Pi's desktop"),
            a("glance", "Glance", "control", "harmless", "Brings back one picture of the Pi's screen"), a("restart", "Restart a service", "control", "disruptive", "Stops and starts one service"),
            a("reboot", "Restart the Pi", "critical", "critical", "Everything on the Pi stops and starts again", c), a("shutdown", "Shut down the Pi", "critical", "critical", "Everything stops until somebody presses the button on the X1202 or plugs its adapter in again", c)])
    }()

    static func events(_ now: Double) -> [PiEvent] {
        stride(from: 90.0, through: 10, by: -10).compactMap { p in passed(p).map { PiEvent(id: 10 + Int(p), at: now - elapsed + $0, kind: "charge.milestone", severity: "info", title: "Charge passed \(Int(p))%", detail: "\(Say.span($0)) after the adapter was connected") } } +
        [.init(id: 7, at: now - 1_900, kind: "usb.added", severity: "info", title: "Unifying Receiver connected", detail: "USB 2, Logitech"),
         .init(id: 6, at: now - boot, kind: "boot", severity: "info", title: "The Pi started", detail: "Kernel 6.18.60"),
         .init(id: 5, at: now - elapsed, kind: "power.external", severity: "info", title: "Adapter connected", detail: "The pack read 3.219 V"),
         .init(id: 4, at: now - elapsed - 260, kind: "power.low", severity: "warning", title: "Charge below 5%", detail: "Running from the cells"),
         .init(id: 3, at: now - elapsed - 5_400, kind: "power.battery", severity: "notice", title: "Adapter disconnected", detail: "The pack read 3.57 V")]
    }
}
#endif
