import Foundation

/// How the app says numbers and times. Unknown is a word, never a zero.
enum Say {
    static let unknown = "Unknown"

    static func number(_ v: Double?, _ digits: Int = 0) -> String { v.map { $0.formatted(.number.precision(.fractionLength(digits)).grouping(.never)).replacingOccurrences(of: "-", with: "\u{2212}") } ?? "?" }
    static func span(_ seconds: Double) -> String {
        let s = Int(max(0, seconds)), d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60
        if s < 60 { return "\(s) s" }
        if d > 0 { return h > 0 ? "\(d) d \(h) h" : "\(d) d" }
        if h > 0 { return m > 0 ? "\(h) h \(m) min" : "\(h) h" }
        return "\(m) min"
    }
    static func age(_ seconds: Double) -> String {
        seconds < 10 ? "\(seconds.formatted(.number.precision(.fractionLength(1)))) s ago" : "\(span(seconds)) ago"
    }
    /// Always the 24 hour clock, so an evening never reads like a morning.
    private static let day: Locale = { var c = Locale.Components(locale: .current); c.hourCycle = .zeroToTwentyThree; return Locale(components: c) }()
    static func clock(_ t: Double, seconds: Bool = false) -> String {
        let d = Date(timeIntervalSince1970: t), f = Date.FormatStyle(locale: day).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return d.formatted(seconds ? f.second(.twoDigits) : f)
    }
    static func moment(_ t: Double) -> String {
        let d = Date(timeIntervalSince1970: t)
        return Calendar.current.isDateInToday(d) ? clock(t) : d.formatted(Date.FormatStyle(locale: day).weekday(.abbreviated).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
    static func bytes(_ v: Double?) -> String { v.map { ByteCountFormatStyle(style: .memory, allowedUnits: [.kb, .mb, .gb, .tb], spellsOutZero: false).format(Int64($0)) } ?? "?" }
    static func rate(_ v: Double?) -> String { v.map { $0 < 1000 ? "quiet" : bytes($0) + " per s" } ?? "unknown" }
    /// 99.996% is not 100%. Only the gauge itself may say 100.
    static func charge(_ v: Double) -> String { v >= 100 ? "100" : number((v * 10).rounded(.down) / 10, 1) }
    /// The Pi's clock against this phone's.
    static func clocks(_ skew: Double) -> String { abs(skew) < 2 ? "Same as this phone" : "\(span(abs(skew))) \(skew > 0 ? "ahead of" : "behind") this phone" }
    static func percent(_ v: Double?, _ digits: Int = 0) -> String { v.map { number($0, digits) + "%" } ?? "?" }
}

extension Snapshot.Power {
    /// The state in three words. An old reading is told in the past, and charging is only said when readings show it.
    static func headline(_ external: Bool?, _ soc: Double?, rising: Bool?, live: Bool) -> String {
        switch external {
        case true?: (soc ?? 0) >= 100 ? (live ? "Full, on the adapter" : "Was full, on the adapter") : rising ?? false ? (live ? "Charging" : "Was charging") : (live ? "On the adapter" : "Was on the adapter")
        case false?: live ? "Running on the cells" : "Was running on the cells"
        case nil: "Power source unknown"
        }
    }
}

extension Snapshot {
    /// The one thing that is wrong, if something is.
    var warning: String? {
        if let f = cpu.firmwareFlags, let first = Firmware.allCases.first(where: { $0.now(f) }) { return first.title }
        if power.external == false, let c = power.socPct, c < 10 { return "The cells are nearly empty" }
        if power.protection == "off" { return "Low battery protection is off" }
        return nil
    }
}

/// When it will be full or empty, and only when the readings allow saying it.
enum Outlook: Equatable {
    case none(String), notBefore(Double, perHour: Double), lasts(Double, perHour: Double), atMost(Double)

    /// Seconds the cells can feed the Pi per percent. Four cells hold 50.4 Wh and its chips never took less than about 1.9 W, so no promise may go beyond that.
    /// ponytail: written down for these four cells of 3500 mAh, let the Pi tell it when they are ever changed.
    static let longest = 0.504 / 1.9 * 3600

    init(_ p: Snapshot.Power, now: Double) {
        guard let soc = p.socPct else { self = .none("The gauge is not answering"); return }
        guard let external = p.external else { self = .none("It is not known if the adapter is connected"); return }
        if external, soc >= 100 { self = .none("The gauge reads full"); return }
        guard let t = p.trend, t.spanS >= 1200 else { self = .none("Not enough readings yet to say how long"); return }
        if external {
            // After the measured charge ended the gauge fell by up to 2.9 points an hour while the resting cells settled.
            if soc > 90, t.pctPerHour > -6, t.pctPerHour < 1 { self = .none("It stopped rising, the gauge has not read 100%") }
            else if t.pctPerHour < -1 { self = .none("It is falling although the adapter is connected") }
            else if t.pctPerHour < 1 { self = .none("It is hardly moving") }
            else if soc > 85 { self = .none("The last part slows down, so no time is given") }
            // On the measured run of 24 December the estimate fell by hours until 30%. From there on "not before" held at every reading.
            else if soc < 30 { self = .none("The first third says little about the rest") }
            else { self = .notBefore(now + (100 - soc) / t.pctPerHour * 3600, perHour: t.pctPerHour) }
        } else {
            // The gauge can fall slower than the energy leaves.
            let most = soc * Self.longest, s = t.pctPerHour < 0 ? soc / -t.pctPerHour * 3600 : .infinity
            self = s <= most ? .lasts(s, perHour: t.pctPerHour) : .atMost(most)
        }
    }
    var sentence: String {
        switch self {
        case .none(let why): why
        case .notBefore(let at, _): "Not full before \(Say.moment(at)) at this pace"
        case .lasts(let s, _): s < 60 ? "The gauge reads empty" : "About \(Say.span(s)) until the gauge reads 0%"
        case .atMost(let s): "Less than \(Int((s / 3600).rounded(.up))) h left in the cells"
        }
    }
}
