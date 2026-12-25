import Foundation

// The wire contract, docs/contract.md. A value the Pi could not read is nil and stays nil all the way to the screen.

struct Snapshot: Codable, Equatable, Sendable {
    struct Node: Codable, Equatable, Sendable {
        var id: String, name: String, model: String?, host: String?, bootId: String, bootedAt: Double?, os: String?, kernel: String?
        var drive: String?, desktop: Bool?      // usb, sd or nvme, and whether that system has a screen to show
        /// Where a system lives, for the middle of a sentence.
        static func place(_ drive: String?) -> String { switch drive { case "sd": "the microSD card"; case "usb": "the USB drive"; case "nvme": "the NVMe drive"; default: "another drive" } }
    }
    struct Rail: Codable, Equatable, Sendable, Identifiable {
        var name: String, v: Double?, a: Double?
        var id: String { name }
        var watts: Double? { v.flatMap { v in a.map { v * $0 } } }
    }
    struct Trend: Codable, Equatable, Sendable { var pctPerHour: Double, spanS: Double, samples: Int }
    struct Power: Codable, Equatable, Sendable {
        var input: String?, inputSince: Double?, packV: Double?, socPct: Double?, gaugeAt: Double?, piInputV: Double?, watts: Double?
        var rails: [Rail]?, declaredSupplyMA: Double?, protection: String?, protectionV: Double?, trend: Trend?
        var external: Bool? { switch input { case "external": true; case "battery": false; default: nil } }
    }
    struct CPU: Codable, Equatable, Sendable {
        var temperatureC: Double?, frequencyMHz: Double?, governor: String?, minMHz: Double?, maxMHz: Double?, load: [Double]?, average: [Double]?, fanRPM: Double?, firmwareFlags: Int?
    }
    struct Memory: Codable, Equatable, Sendable { var total: Double?, used: Double?, available: Double?, cached: Double?, swapTotal: Double?, swapUsed: Double? }
    struct Disk: Codable, Equatable, Sendable { var name: String?, label: String?, total: Double?, free: Double?, readBps: Double?, writeBps: Double? }
    struct Network: Codable, Equatable, Sendable { var interface: String?, rxBps: Double?, txBps: Double?, signalDbm: Double?, tailscale: Bool? }
    struct Process: Codable, Equatable, Sendable { var name: String, cpu: Double, memory: Double? }
    struct Charge: Codable, Equatable, Sendable {
        var startedAt: Double, elapsedS: Double, complete: Bool, firstFullAt: Double?
        var recording: Bool?
    }
    struct Source: Codable, Equatable, Sendable { var ok: Bool, at: Double?, error: String? }

    var schema: Int, seq: Int, capturedAt: Double
    var node: Node, power: Power, cpu: CPU, memory: Memory?, disk: Disk?, network: Network?, processes: [Process]?, charge: Charge?
    var sources: [String: Source]?
}

struct History: Codable, Equatable, Sendable {
    struct Extreme: Codable, Equatable, Sendable { var min: [Double]?, max: [Double]? }
    var from: Double, to: Double, every: Double?
    var t: [Double], fields: [String: [Double?]], gaps: [[Double]], boots: [Double]?, extremes: [String: Extreme]?
    /// Every column as long as the time axis. The charts count on it.
    var whole: Bool { fields.values.allSatisfy { $0.count == t.count } && gaps.allSatisfy { $0.count == 2 } }
}

struct ChargeRun: Codable, Equatable, Sendable {
    struct Full: Codable, Equatable, Sendable { var at: Double, elapsedS: Double }
    struct Milestone: Codable, Equatable, Sendable, Identifiable { var pct: Double, at: Double, elapsedS: Double; var id: Double { pct } }
    var startedAt: Double, elapsedS: Double, complete: Bool, firstFull: Full?, samples: Int, errors: Int, disconnects: Int, gaps: Int
    var t: [Double], packV: [Double?], socPct: [Double?], milestones: [Milestone]
    var recording: Bool?
    /// Nothing will be added to it any more, because it reached 100% or because its recorder stopped.
    var over: Bool { complete || recording == false }
    var whole: Bool { packV.count == t.count && socPct.count == t.count }
}

struct Devices: Codable, Equatable, Sendable {
    struct Pin: Codable, Equatable, Sendable, Identifiable {
        var pin: Int, name: String, kind: String, bcm: Int?, mode: String?, pull: String?, level: Int?, consumer: String?, claim: String?, note: String?
        var id: Int { pin }
        /// Nobody owns it. Nil when the Pi could not tell.
        var free: Bool? { kind == "id" || consumer != nil ? false : mode.map { ["input", "unused"].contains($0) } }
    }
    struct USB: Codable, Equatable, Sendable, Identifiable {
        var path: String, parent: String?, port: String?, vendor: String?, product: String?, vid: String?, pid: String?, mbps: Double?
        var classes: [String]?, drivers: [String]?, role: String?
        var id: String { path }
    }
    struct Adapter: Codable, Equatable, Sendable, Identifiable {
        var id: String, kind: String, version: Int, label: String, presence: String, health: String, detail: String?
        var metrics: [String]?, actions: [String]?, claims: [String]?, permissions: [String]?
    }
    struct Hat: Codable, Equatable, Sendable { var vendor: String?, product: String? }
    var at: Double, header: [Pin], usb: [USB], hat: Hat?, adapters: [Adapter]
}

struct Service: Codable, Equatable, Sendable, Identifiable { var id: String, label: String, state: String, since: Double?, restartable: Bool, why: String? }
struct Services: Codable, Sendable { var services: [Service] }

struct PiEvent: Codable, Equatable, Sendable, Identifiable { var id: Int, at: Double, kind: String, severity: String, title: String, detail: String? }
struct Events: Codable, Sendable { var events: [PiEvent], last: Int? }

struct Capabilities: Codable, Equatable, Sendable {
    struct Action: Codable, Equatable, Sendable, Identifiable {
        var id: String, label: String, level: String, risk: String, targets: [String]?, enabled: Bool, why: String?, effect: String?, caution: String?
    }
    var version: String, schema: Int, staleAfterS: Double?, actions: [Action]
}

struct Receipt: Codable, Equatable, Sendable, Identifiable {
    var id: String, action: String, target: String?, state: String, acceptedAt: Double?, finishedAt: Double?, message: String?
    var proof: [String: JSON]?
    var unheard: Bool?          // only ever set by this phone, until the Pi itself has answered
    var running: Bool { state == "running" || state == "sending" }
}

struct Health: Codable, Sendable {
    struct Node: Codable, Equatable, Sendable { var id: String, drive: String? }
    var service: String, version: String, schema: Int, now: Double, node: Node?
}
struct Paired: Codable, Sendable {
    struct Node: Codable, Sendable { var id: String, name: String, model: String?, host: String? }
    var clientId: String, token: String, node: Node
}
struct Refusal: Codable, Sendable { struct Body: Codable, Sendable { var code: String, message: String }; var error: Body }

/// Proof fields differ per action, so they stay loosely typed and are only ever shown.
enum JSON: Codable, Equatable, Sendable {
    case text(String), number(Double), flag(Bool), list([JSON]), object([String: JSON]), none
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .none }
        else if let v = try? c.decode(Bool.self) { self = .flag(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else if let v = try? c.decode([JSON].self) { self = .list(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .flag(let v): try c.encode(v)
        case .list(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .none: try c.encodeNil()
        }
    }
    var shown: String {
        switch self {
        case .text(let v): v
        case .number(let v): v == v.rounded() ? String(Int(v)) : String(format: "%.3f", v)
        case .flag(let v): v ? "yes" : "no"
        case .list(let v): v.map(\.shown).joined(separator: ", ")
        case .object(let v): v.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.shown)" }.joined(separator: ", ")
        case .none: "unknown"
        }
    }
}

/// Bits of `vcgencmd get_throttled`. The low half is now, the high half is since the Pi started. The one that explains the others comes first.
enum Firmware: Int, CaseIterable, Identifiable {
    case undervoltage = 0, hot = 3, throttled = 2, capped = 1
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .undervoltage: "Input voltage too low"
        case .capped: "Clock held back"
        case .throttled: "Slowed down"
        case .hot: "Slowed down by heat"
        }
    }
    var meaning: String {
        switch self {
        case .undervoltage: "The 5 V rail fell below about 4.63 V. A weak adapter or a tired pack can do this."
        case .capped: "The firmware is holding the clock below what was asked for."
        case .throttled: "The firmware slowed the processor to protect it from heat or low voltage."
        case .hot: "The processor passed 80 degrees and gives up speed to cool down."
        }
    }
    func now(_ flags: Int) -> Bool { flags >> rawValue & 1 == 1 }
    func sinceBoot(_ flags: Int) -> Bool { flags >> (rawValue + 16) & 1 == 1 }
}

/// The two systems of this Pi. Which one runs is decided by what is plugged in when it starts, so the phone explains it and never does it.
enum Way: String, CaseIterable, Identifiable {
    case card = "sd", stick = "usb"
    var id: String { rawValue }
    var other: Way { self == .card ? .stick : .card }
    var title: String { self == .card ? "microSD card" : "USB drive" }
    /// What the mode is called, and the drive in one word beside it.
    var mode: String { self == .card ? "Efficiency" : "Desktop" }
    var short: String { self == .card ? "microSD" : "USB" }
    var symbol: String { self == .card ? "leaf.fill" : "desktopcomputer" }
    var purpose: String { self == .card ? "microSD card alone" : "USB drive plugged in" }
    var facts: [String] {
        self == .card ? ["The processor is held at 1.5 GHz", "Wi-Fi rests between messages, so answers can take longer", "No desktop, so nothing to glance at", "Low battery protection works the same"]
            : ["The processor rests at 1.5 GHz and goes up to 2.4 GHz only while there is work", "The desktop with everything installed on it, its battery meter and Glance", "Low battery protection works the same"]
    }
    /// From the other one to this one.
    var steps: [String] {
        ["Shut the Pi down in Control and wait until it is off.",
         self == .card ? "Pull the USB drive out. The microSD card stays where it is." : "Put the USB drive into one of the two blue ports. The microSD card can stay.",
         "Press the button of the X1202 once. Plugging its adapter in starts the Pi too."]
    }
}
