import Foundation

/// A number with a timeline, an explanation and an origin.
enum Metric: String, CaseIterable, Identifiable, Hashable, Sendable {
    case charge, pack, rail, watts, temperature, clock, load, fan, memory
    var id: String { rawValue }

    var title: String {
        switch self {
        case .charge: "Charge"
        case .pack: "Pack voltage"
        case .rail: "5 V input"
        case .watts: "Power used"
        case .temperature: "Temperature"
        case .clock: "Clock"
        case .load: "Load"
        case .fan: "Fan"
        case .memory: "Memory"
        }
    }
    var unit: String {
        switch self {
        case .charge, .load: "%"
        case .pack, .rail: "V"
        case .watts: "W"
        case .temperature: "°C"
        case .clock: "GHz"
        case .fan: "rpm"
        case .memory: "GB"
        }
    }
    var digits: Int { switch self { case .charge, .temperature, .watts: 1; case .pack, .rail, .clock, .memory: 2; case .load, .fan: 0 } }
    /// Name of the column in the Pi's history.
    var field: String {
        switch self {
        case .charge: "socPct"
        case .pack: "packV"
        case .rail: "piInputV"
        case .watts: "watts"
        case .temperature: "temperatureC"
        case .clock: "frequencyMHz"
        case .load: "load"
        case .fan: "fanRPM"
        case .memory: "memory"
        }
    }
    /// From what the Pi stores to what a person reads.
    var factor: Double { switch self { case .load: 100; case .clock: 0.001; case .memory: 1 / 1_073_741_824; default: 1 } }
    var rawUnit: String { switch self { case .load: "from 0 to 1"; case .clock: "MHz"; case .memory: "bytes"; default: unit } }
    /// The smallest range the chart shows, so noise does not look like drama.
    var span: Double { switch self { case .charge: 10; case .pack: 0.2; case .rail: 0.2; case .watts: 3; case .temperature: 12; case .clock: 0.9; case .load: 20; case .fan: 1200; case .memory: 1 } }

    func raw(_ s: Snapshot) -> Double? {
        switch self {
        case .charge: s.power.socPct
        case .pack: s.power.packV
        case .rail: s.power.piInputV
        case .watts: s.power.watts
        case .temperature: s.cpu.temperatureC
        case .clock: s.cpu.frequencyMHz
        case .load: s.cpu.load.flatMap { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) }
        case .fan: s.cpu.fanRPM
        case .memory: s.memory?.used
        }
    }
    func say(_ raw: Double) -> String {
        let n = self == .charge ? Say.charge(raw) : Say.number(raw * factor, digits)
        return unit == "%" ? n + unit : n + " " + unit
    }
    func text(_ s: Snapshot) -> String? { raw(s).map(say) }
    var explains: String {
        switch self {
        case .charge: "How much of the usable energy is left in the four cells together. The Pi counts what goes in and out and checks it against their voltage. At 0% it shuts down. It says nothing about a single cell."
        case .pack: "The voltage of the four cells, which are wired in parallel. Empty is near 3.2 V, full is 4.2 V."
        case .rail: "The voltage that reaches the Pi through the X1202. The Pi warns below about 4.63 V. This is not the voltage of the cells."
        case .watts: "What the Pi's own power chip adds up over its rails. The USB ports, the fan and the losses on the way are not in it."
        case .temperature: "One sensor in the processor. It gives up a little speed at 80 degrees and a lot at 85. This is not the temperature of the cells."
        case .clock: "How fast the four cores are running right now. The Pi slows down by itself when there is little to do."
        case .load: "How busy the four cores were since the reading before, on average."
        case .fan: "The firmware sets the speed from the temperature. The app only reads it."
        case .memory: "Memory that programs really hold. Files the Pi keeps around for speed are not counted."
        }
    }
    var origin: String {
        switch self {
        case .charge: "Worked out on the Pi from the pack voltage, the power it draws and the discharge curve of the EVE 35V cells"
        case .pack: "Fuel gauge on the X1202, I2C bus 1, address 0x36, register 0x02, word divided by 12800"
        case .rail: "vcgencmd pmic_read_adc EXT5V_V"
        case .watts: "vcgencmd pmic_read_adc, volts times amps of every rail, added up"
        case .temperature: "/sys/class/thermal/thermal_zone0/temp, thousandths of a degree"
        case .clock: "/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq, kHz"
        case .load: "/proc/stat, busy time against total time"
        case .fan: "/sys/class/hwmon, fan1_input"
        case .memory: "/proc/meminfo, MemTotal minus MemAvailable"
        }
    }
    /// When the reading on screen was taken, which is not always when the sample was.
    func at(_ s: Snapshot) -> Double { switch self { case .charge, .pack: s.power.gaugeAt ?? s.capturedAt; default: s.sources?[source]?.at ?? s.capturedAt } }
    var source: String { switch self { case .charge, .pack: "gauge"; case .rail, .watts: "firmware"; default: "system" } }
}
