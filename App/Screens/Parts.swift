import SwiftUI

/// What somebody would want to know about the part they just touched.
struct Part {
    var title: String, says: String, metrics: [Metric] = [], pieces: [Piece], place: Place?

    static func of(_ piece: Piece) -> Part {
        switch piece {
        case .fanFrame, .fanRotor: Part(title: "Case fan", says: "The firmware turns it faster as the processor warms up. This app only watches it.", metrics: [.fan, .temperature], pieces: [.fanFrame, .fanRotor], place: .system)
        case .soc: Part(title: "Processor", says: "BCM2712 with four Cortex A76 cores. Each quarter of the lid glows with the work of one core.", metrics: [.temperature, .load, .clock], pieces: [.soc], place: .system)
        case .ram: Part(title: "Memory", says: "LPDDR4X memory next to the processor. What programs are using right now lives here.", metrics: [.memory], pieces: [.ram], place: .system)
        case .rp1: Part(title: "RP1", says: "The chip Raspberry Pi designed for everything that plugs in. USB, Ethernet, cameras and the 40 pins all go through it.", pieces: [.rp1], place: .hardware)
        case .pmic: Part(title: "Power chip", says: "Turns the 5 V from the X1202 into the voltages each part needs, and measures most of them.", metrics: [.rail, .watts], pieces: [.pmic], place: .power)
        case .radio: Part(title: "Wi-Fi and Bluetooth", says: "The radio that keeps the Pi on your network.", pieces: [.radio], place: .system)
        case .phy, .ethernet: Part(title: "Ethernet", says: "Gigabit Ethernet for when Wi-Fi is not enough.", pieces: [.ethernet, .phy], place: .system)
        case .usb2, .stick2: Part(title: "USB 2 ports", says: "Two ports for slower things like keyboards and receivers.", pieces: [.usb2, .stick2], place: .hardware)
        case .usb3, .stick3: Part(title: "USB 3 ports", says: "Two fast ports. Do not unplug the drive the Pi starts from.", pieces: [.usb3, .stick3], place: .hardware)
        case .hdmi: Part(title: "HDMI", says: "Two screens fit here. Glance brings back one picture of what the desktop is showing.", pieces: [.hdmi], place: .control)
        case .usbc: Part(title: "USB C of the Pi", says: "Leave it empty. The power comes from below, through the gold pins of the X1202.", metrics: [.rail], pieces: [.usbc], place: .power)
        case .header, .pins, .reservedPins, .pinMarker: Part(title: "40 pins", says: "Four of them belong to the X1202. Two talk to its gauge, one says if the adapter is there and one controls charging.", pieces: [.header, .pins, .reservedPins], place: .hardware)
        case .flex: Part(title: "Camera, display and PCIe", says: "Connectors for flat cables. They do not report by themselves if something is plugged in.", pieces: [.flex], place: .hardware)
        case .lampStatus: Part(title: "Light of the Pi", says: "Green while the Pi runs. Identify makes it blink so you can tell which one it is.", pieces: [.lampStatus], place: .control)
        case .sockets, .small, .passives: Part(title: "Small sockets", says: "Fan, clock battery, debug port and the power button of the Pi.", pieces: [.sockets], place: .hardware)
        case .storage: Part(title: "Card slot", says: "The microSD card with the second system stays in here. The Pi starts from it when the USB drive is not plugged in.", pieces: [.storage], place: .hardware)
        case .board, .traces, .landscape: Part(title: "Raspberry Pi 5", says: "The computer itself. Tap a part of it to see what it does and how it is doing.", metrics: [.watts, .temperature], pieces: [.board, .soc, .ram, .rp1, .pmic, .radio, .phy, .usb2, .usb3, .ethernet, .hdmi, .usbc, .header, .pins, .reservedPins, .flex, .sockets, .small, .passives, .lampStatus, .traces, .storage], place: .system)
        case .upsInput, .cable: Part(title: "Power input", says: "The adapter plugs in here. The X1202 feeds the Pi and charges the cells at the same time. Never use both inputs at the same time.", pieces: [.upsInput, .cable], place: .power)
        case .upsJack: Part(title: "Round power input", says: "Another way in, for 6 to 18 V. Never use both inputs at the same time. The Pi can tell that an adapter is there, not which input it uses.", pieces: [.upsJack], place: .power)
        case .upsPorts: Part(title: "5 V outputs", says: "Two USB ports and small sockets that power other things. What they draw is not measured.", pieces: [.upsPorts], place: .power)
        case .upsButton: Part(title: "Button of the X1202", says: "After a shutdown, press it or plug the adapter in again to start the Pi. The app cannot do it.", pieces: [.upsButton], place: .control)
        case .upsLamps, .lampCharge, .gauge1, .gauge2, .gauge3, .gauge4: Part(title: "Battery lights", says: "They follow the pack voltage and turn on at 3.40, 3.55, 3.70 and 3.87 V. This holds while the Pi runs on the cells, during a charge they can show something else.", metrics: [.pack], pieces: [.gauge1, .gauge2, .gauge3, .gauge4, .upsLamps, .lampCharge], place: .power)
        case .pogo: Part(title: "Gold pins", says: "Springs that press against the underside of the Pi. Two of them carry all its power.", metrics: [.rail, .watts], pieces: [.pogo], place: .power)
        case .upsBoard, .upsPower, .upsTraces: Part(title: "Geekworm X1202", says: "Keeps the Pi running when the adapter is gone. It charges the cells, measures them and feeds the Pi from below.", metrics: [.rail, .pack], pieces: [.upsBoard, .upsPower, .upsTraces, .upsInput, .upsJack, .upsPorts, .upsButton, .pogo, .upsLamps, .lampCharge, .gauge1, .gauge2, .gauge3, .gauge4], place: .power)
        case .holders, .cell0, .cell1, .cell2, .cell3, .terminals: Part(title: "Four 18650 cells", says: "EVE 35V cells of 3500 mAh wired in parallel, so they behave as one. One gauge reads all four together and cannot tell them apart.", metrics: [.charge, .pack], pieces: [.cell0, .cell1, .cell2, .cell3, .terminals, .holders], place: .power)
        }
    }
}

extension Metric {
    /// The part of the drawing this number is measured at.
    var piece: Piece { switch self { case .charge, .pack: .cell1; case .rail, .watts: .pogo; case .temperature, .load, .clock: .soc; case .fan: .fanFrame; case .memory: .ram } }
}

struct PartCard: View {
    var piece: Piece
    @Binding var sheet: Root.Sheet?
    @Binding var place: Place
    var close: () -> Void
    @Environment(Pi.self) private var pi
    @AccessibilityFocusState private var heard: Bool

    var body: some View {
        let part = Part.of(piece)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(part.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader).accessibilityFocused($heard)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 34, height: 34).reach(8) }.foregroundStyle(Color.ink2).accessibilityLabel("Close")
            }
            Text(here ?? part.says).font(.subheadline).foregroundStyle(Color.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(part.metrics) { m in Reading(metric: m) { sheet = .metric($0) } }
                extra
            }
            if let to = part.place { Button { close(); place = to } label: { Text("Open \(to.rawValue.capitalized)").reach() }.font(.subheadline.weight(.semibold)).foregroundStyle(pi.snapshot?.power.tint ?? .ink).padding(.top, 4).frame(minHeight: 32) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.ink)
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 32))
        .gesture(DragGesture(minimumDistance: 24).onEnded { if $0.translation.height > 40 { close() } })
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
        .onAppear { heard = true }
    }

    /// What is different while the system on the card runs.
    private var here: String? {
        switch piece {
        case .storage where pi.drive == "sd": "The Pi runs from the microSD card in here. Leave it in, it is what the Pi starts from when the USB drive is out."
        case .usb3 where pi.drive == "sd", .stick3 where pi.drive == "sd": "Two fast blue ports. The drive with the desktop goes in one of them before the Pi starts."
        case .hdmi where !pi.desktop: "Two screens fit here. The system that runs now has no desktop to show on them."
        default: nil
        }
    }
    @ViewBuilder private var extra: some View {
        let s = pi.snapshot
        switch piece {
        case .radio: Line("Signal", s?.network?.signalDbm.map { "\(Say.number($0)) dBm" }); Line("Coming in", Say.rate(s?.network?.rxBps)); Line("Going out", Say.rate(s?.network?.txBps))
        case .phy, .ethernet: Line("In use now", s?.network?.interface.map { $0.hasPrefix("wl") ? "Wi-Fi" : "Ethernet" })
        case .usb2, .usb3, .stick2, .stick3:
            let port = piece == .usb2 || piece == .stick2 ? "USB 2" : "USB 3"
            ForEach((pi.devices?.usb ?? []).filter { $0.port == port && $0.classes?.contains("Hub") != true }) { Line($0.product ?? "Something", $0.role == "boot" ? "Starts from here" : $0.vendor) }
        case .upsInput, .cable, .upsJack:
            Line("Adapter", s.map { $0.power.external.map { $0 ? "Connected" : "Not connected" } ?? "Unknown" })
            if let t = s?.power.inputSince { Line("Since", Say.moment(t)) }
        case .storage: Line("Runs from", s?.disk?.label); Button { close(); sheet = .ways } label: { Text("Two ways to run").reach() }.font(.subheadline.weight(.semibold)).foregroundStyle(s?.power.tint ?? .ink).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        default: EmptyView()
        }
    }
}
