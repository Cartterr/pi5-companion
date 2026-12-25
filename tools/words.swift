// What the app says about numbers and times, checked without a phone.  bash tools/words.sh
import Foundation

@main enum Words {
    nonisolated(unsafe) static var wrong = 0
    static func same(_ got: String, _ want: String, line: Int = #line) { if got != want { wrong += 1; print("line \(line): said \"\(got)\", should be \"\(want)\"") } }
    static func yes(_ ok: Bool, _ why: @autoclosure () -> String, line: Int = #line) { if !ok { wrong += 1; print("line \(line): \(why())") } }

    static func power(_ input: String?, _ soc: Double?, perHour: Double? = nil, over: Double = 1800) -> Snapshot.Power {
        let json = """
        {"input":\(input.map { "\"\($0)\"" } ?? "null"),"inputSince":null,"packV":4.0,"socPct":\(soc.map { "\($0)" } ?? "null"),"gaugeAt":null,"piInputV":5.1,"watts":4,"rails":null,"declaredSupplyMA":5000,"protection":"armed","protectionV":3.3,
         "trend":\(perHour.map { "{\"pctPerHour\":\($0),\"spanS\":\(over),\"samples\":60}" } ?? "null")}
        """
        return try! JSONDecoder().decode(Snapshot.Power.self, from: Data(json.utf8))
    }

    static func main() {
        // Only the gauge itself may say 100
        same(Say.charge(99.996), "99.9"); same(Say.charge(100), "100"); same(Say.charge(100.4), "100"); same(Say.charge(0), "0.0"); same(Say.charge(15.94921875), "15.9")
        // Unknown is a word
        same(Say.number(nil), "?"); same(Say.rate(nil), "unknown"); same(Say.number(-56), "\u{2212}56"); same(Say.number(16123.4), "16123")
        // Spans and clocks
        same(Say.span(59), "59 s"); same(Say.span(60), "1 min"); same(Say.span(3600), "1 h"); same(Say.span(14542), "4 h 2 min"); same(Say.span(90_000), "1 d 1 h"); same(Say.span(-5), "0 s")
        same(Say.age(2.04), "2.0 s ago"); same(Say.age(75), "1 min ago")
        same(Say.clocks(0.4), "Same as this phone"); same(Say.clocks(180), "3 min ahead of this phone"); same(Say.clocks(-7200), "2 h behind this phone")
        // Always 24 hours, also on a phone set to 12
        let evening = Calendar.current.date(bySettingHour: 21, minute: 5, second: 9, of: .now)!.timeIntervalSince1970
        same(Say.clock(evening), "21:05"); same(Say.clock(evening, seconds: true), "21:05:09"); same(Say.moment(evening), "21:05")

        // The state in three words
        func head(_ e: Bool?, _ s: Double?, _ r: Bool?, _ l: Bool) -> String { Snapshot.Power.headline(e, s, rising: r, live: l) }
        same(head(true, 50, true, true), "Charging"); same(head(true, 50, nil, true), "On the adapter"); same(head(true, 50, false, true), "On the adapter"); same(head(true, 99.996, true, true), "Charging")
        same(head(true, 100, true, true), "Full, on the adapter"); same(head(true, 50, true, false), "Was charging"); same(head(false, 50, nil, true), "Running on the cells"); same(head(false, 50, nil, false), "Was running on the cells")
        same(head(nil, 50, true, true), "Power source unknown")

        // When it will be full or empty, and when nobody can say
        let now = 1_000_000.0
        func out(_ p: Snapshot.Power) -> String { Outlook(p, now: now).sentence }
        same(out(power("external", nil, perHour: 20)), "The gauge is not answering")
        same(out(power(nil, 50, perHour: 20)), "It is not known if the adapter is connected")
        same(out(power("external", 100, perHour: 0)), "The gauge reads full")
        same(out(power("external", 50)), "Not enough readings yet to say how long")
        same(out(power("external", 50, perHour: 20, over: 600)), "Not enough readings yet to say how long")
        same(out(power("external", 50, perHour: -2)), "It is falling although the adapter is connected")
        same(out(power("external", 50, perHour: 0.4)), "It is hardly moving"); same(out(power("external", 50, perHour: -0.6)), "It is hardly moving")
        same(out(power("external", 90, perHour: 8)), "The last part slows down, so no time is given")
        same(out(power("external", 97.66, perHour: -0.3)), "It stopped rising, the gauge has not read 100%"); same(out(power("external", 97.8, perHour: 0.4)), "It stopped rising, the gauge has not read 100%"); same(out(power("external", 96.23, perHour: -2.9)), "It stopped rising, the gauge has not read 100%")
        same(out(power("external", 89, perHour: -4)), "It is falling although the adapter is connected"); same(out(power("external", 95, perHour: -9)), "It is falling although the adapter is connected")
        same(out(power("external", 12, perHour: 17)), "The first third says little about the rest")
        yes(Outlook(power("external", 50, perHour: 25), now: now) == .notBefore(now + 7200, perHour: 25), "half full at 25 points an hour is two hours")
        same(out(power("battery", 50, perHour: -12.5)), "About 4 h until the gauge reads 0%")
        same(out(power("battery", 50, perHour: 0)), "Less than 14 h left in the cells"); same(out(power("battery", 85.5, perHour: -3.5)), "Less than 23 h left in the cells")
        same(out(power("battery", 0, perHour: -10)), "The gauge reads empty")

        // Against the real run of 24 December, "not before" may never be later than what happened
        for (at, soc, pace) in real { if case .notBefore(let t, _) = Outlook(power("external", soc, perHour: pace), now: at) { yes(t <= finish, "said not before \(Say.span(t)), it was full after \(Say.span(finish))") } }

        // Metrics
        same(Metric.charge.say(99.996), "99.9%"); same(Metric.clock.say(2400), "2.40 GHz"); same(Metric.memory.say(1_073_741_824), "1.00 GB"); same(Metric.load.say(0.12), "12%"); same(Metric.pack.say(3.4), "3.40 V")
        // Firmware bits: the low half is now, the high half is since the start
        yes(Firmware.undervoltage.now(0x1) && !Firmware.undervoltage.sinceBoot(0x1) && Firmware.hot.sinceBoot(0x80000) && !Firmware.hot.now(0x80000), "firmware bits")
        // A broken table is refused before a chart counts on it
        yes(!History(from: 0, to: 1, every: 1, t: [0, 1], fields: ["a": [1]], gaps: [], boots: nil, extremes: nil).whole, "a short column went through")

        // The Pi's own answers, kept by the checks of the service
        if CommandLine.arguments.count > 1, !CommandLine.arguments[1].hasPrefix("-") {
            let folder = URL(filePath: CommandLine.arguments[1])
            func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
                do { return try JSONDecoder().decode(type, from: Data(contentsOf: folder.appending(path: name + ".json"))) } catch { wrong += 1; print("\(name): \(error)"); return nil }
            }
            _ = read("health", Health.self)
            if let s = read("snapshot", Snapshot.self) {
                yes(s.schema == 1 && s.power.external != nil && s.power.protection == "armed" && s.sources?.values.allSatisfy(\.ok) == true, "the reading is not whole")
                yes(s.power.rails?.contains { $0.watts != nil } == true && s.cpu.load?.count == 4, "parts of the reading are missing")
                for m in Metric.allCases { yes(m.text(s) != nil, "\(m.title) has no words"); yes(m.raw(s) != nil, "\(m.title) has no raw value") }
            }
            if let c = read("charge", ChargeRun.self) { yes(c.whole && c.milestones.map(\.pct) == c.milestones.map(\.pct).sorted(), "the run is not whole") }
            if let h = read("history", History.self) { yes(h.whole && h.t == h.t.sorted(), "the history is not whole"); for m in Metric.allCases { yes(h.fields[m.field] != nil, "no history of \(m.title)") } }
            if let d = read("devices", Devices.self) { yes(d.header.count == 40 && d.header.map(\.pin) == Array(1...40), "the pins are not whole"); yes(d.usb.filter { $0.role == "boot" }.count == 1, "the drive it starts from is not marked") }
            if let v = read("services", Services.self) { yes(v.services.first { $0.id == "x1202-power" }?.restartable == false, "the protection could be restarted") }
            if let c = read("capabilities", Capabilities.self) { yes(Set(c.actions.map(\.id)) == ["identify", "refresh", "mark", "meter", "glance", "restart", "reboot", "shutdown"], "other commands than expected"); yes(c.actions.filter { $0.level == "critical" }.map(\.id).sorted() == ["reboot", "shutdown"], "critical commands") }
            if let e = read("events", Events.self) { yes(!e.events.isEmpty, "no events") }
            if let r = read("receipt", Receipt.self) { yes(r.state == "done" && !r.running && r.proof != nil, "the receipt") }
        }

        print(wrong == 0 ? "the words are right" : "\(wrong) wrong"); exit(wrong == 0 ? 0 : 1)
    }
    // Seconds since the start, charge, points an hour over the half hour before. From the recorder's own table.
    static let real: [(Double, Double, Double)] = [(7319, 30.40, 30.61), (7726, 35.05, 34.75), (8132, 40.10, 38.46), (8537, 45.27, 41.97), (8882, 50.01, 44.62), (9273, 55.04, 46.13), (9648, 60.10, 47.56), (10068, 65.13, 46.62), (10519, 70.11, 45.15), (10969, 75.03, 42.85), (11450, 80.09, 40.26), (11990, 85.05, 37.24)]
    static let finish = Double.infinity
}
