import CoreGraphics
import CoreText
import Foundation
import simd

/// The four things stacked in José's case, from top to bottom.
enum Layer: Int, CaseIterable, Sendable { case fan, pi, ups, cells }

/// Every piece of the drawing that can move, glow or be picked on its own.
enum Piece: Int, CaseIterable, Sendable {
    case fanFrame, fanRotor
    case board, soc, ram, rp1, pmic, radio, phy, usb2, usb3, ethernet, hdmi, usbc, header, pins, reservedPins, pinMarker, flex, sockets, small, passives, lampStatus, traces, storage, stick2, stick3
    case upsBoard, upsInput, upsJack, upsPorts, upsPower, upsLamps, upsButton, pogo, upsTraces, cable
    case lampCharge, gauge1, gauge2, gauge3, gauge4
    case holders, cell0, cell1, cell2, cell3, terminals
    case landscape

    var layer: Layer {
        switch self {
        case .fanFrame, .fanRotor: .fan
        case .upsBoard, .upsInput, .upsJack, .upsPorts, .upsPower, .upsLamps, .upsButton, .pogo, .upsTraces, .cable, .lampCharge, .gauge1, .gauge2, .gauge3, .gauge4: .ups
        case .holders, .cell0, .cell1, .cell2, .cell3, .terminals: .cells
        default: .pi
        }
    }
    static let cells: [Piece] = [.cell0, .cell1, .cell2, .cell3]
    /// The four battery lights of the X1202 and the pack voltage at which Geekworm says each one turns on.
    static let gauges: [Piece: Float] = [.gauge1: 3.40, .gauge2: 3.55, .gauge3: 3.70, .gauge4: 3.87]
}

/// What drives each moving light in the drawing.
enum Channel: Int, CaseIterable, Sendable {
    case adapter    // cable into the X1202
    case charge     // X1202 down to the cells
    case drain      // cells up to the X1202
    case supply     // X1202 through the pogo pins to the Pi's PMIC
    case core       // PMIC to the processor
    case memory     // processor and RAM
    case southbridge// processor and RP1
    case storage    // RP1 and the USB 3 ports
    case network    // processor and the Wi-Fi module, or Ethernet
    case trace      // the pin being inspected
}

/// José's actual stack, modelled from Raspberry Pi's own model of this board revision and from Geekworm's board outline, assembly and photos of the X1202.
/// Board coordinates are millimetres from the corner next to the SD slot and USB-C, x along the long side.
/// The model has y up and z towards the HDMI side.
struct Twin {
    static let boardSize = V2(85, 56), upsSize = V2(85, 96)
    static let boardTop: Float = 5.9            // above the X1202, 4.5 mm standoffs and a 1.4 mm board
    static let cellY: Float = -12.8
    static let cellRows: [Float] = [17.45, 36.55, 57.35, 76.45]
    static let landscape: Float = 30            // the processor's history floats this far above the board

    static func at(_ x: Float, _ y: Float, _ h: Float = 0) -> V3 { V3(x - 42.5, h, 28 - y) }

    private func at(_ x: Float, _ y: Float, _ h: Float = 0) -> V3 { Self.at(x, y, h) }

    /// Resting height of each layer when the stack is closed.
    static func rest(_ layer: Layer) -> Float {
        switch layer { case .fan: boardTop + 21; case .pi: boardTop; case .ups: 0; case .cells: cellY }
    }

    private(set) var draft = Drafting()

    init() {
        fan(); pi(); ups(); pack(); energy(); landscape()
    }

    private mutating func start(_ piece: Piece, _ finish: Finish = .satin, width: Float = 0.9, tone: Float = 0.75) {
        draft.part = piece.rawValue
        draft.finish = finish
        draft.width = width
        draft.tone = tone
    }

    private mutating func block(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ h: Float, base: Float = 0) {
        draft.box(Self.at((x0 + x1) / 2, (y0 + y1) / 2, base), V3(x1 - x0, h, y1 - y0))
    }

    // MARK: Fan, the insert from the official case

    private mutating func fan() {
        let c = Self.at(33.1, 27)
        start(.fanFrame, width: 1, tone: 0.8)
        // A square frame around a round throat.
        let outer = Drafting.rounded(43, 43, 5, steps: 10), r: Float = 18.6, h: Float = 7
        let n = outer.count
        for i in 0..<n {
            let j = (i + 1) % n
            func inner(_ p: V2) -> V2 { simd_normalize(p) * r }
            let a = outer[i], b = outer[j]
            guard simd_distance(a, b) > 1e-4 else { continue }
            let ia = inner(a), ib = inner(b)
            func p(_ q: V2, _ y: Float) -> V3 { c + V3(q.x, y, q.y) }
            draft.quad(p(a, h), p(b, h), p(ib, h), p(ia, h))
            draft.quad(p(a, 0), p(b, 0), p(b, h), p(a, h))
            draft.quad(p(ib, 0), p(ia, 0), p(ia, h), p(ib, h))
        }
        draft.path(outer.map { c + V3($0.x, h, $0.y) }, closed: true)
        draft.path(outer.map { c + V3($0.x, 0, $0.y) }, closed: true, tone: 0.55)
        draft.ring(c + V3(0, h, 0), r, steps: 72)
        draft.ring(c + V3(0, 0.4, 0), r, steps: 72, tone: 0.35)
        for (x, z) in [(-17.4, -17.4), (17.4, -17.4), (17.4, 17.4), (-17.4, 17.4)] as [(Float, Float)] {
            draft.ring(c + V3(x, h, z), 1.7, steps: 18, tone: 0.6, width: 0.7)
        }
        // Struts that hold the motor.
        for k in 0..<3 {
            let a = Float(k) / 3 * 2 * .pi + 0.5
            draft.line(c + V3(cos(a) * 6, 0.4, sin(a) * 6), c + V3(cos(a) * r, 0.4, sin(a) * r), tone: 0.35)
        }

        start(.fanRotor, width: 0.8, tone: 0.7)
        draft.cylinder(c + V3(0, 3.8, 0), axis: V3(0, 1, 0), radius: 6.6, length: 5.4, steps: 48)
        draft.ring(c + V3(0, 6.5, 0), 4.2, steps: 36, tone: 0.35, width: 0.6)
        for k in 0..<9 {
            let a0 = Float(k) / 9 * 2 * .pi
            func blade(_ t: Float, _ lead: Bool) -> V3 {
                let rad = 6.6 + (17.4 - 6.6) * t, a = a0 + 0.42 * t + (lead ? 0 : 0.40 - 0.06 * t)
                return c + V3(cos(a) * rad, lead ? 6.0 : 1.8, sin(a) * rad)
            }
            let steps = 5
            for i in 0..<steps {
                let t0 = Float(i) / Float(steps), t1 = Float(i + 1) / Float(steps)
                draft.quad(blade(t0, true), blade(t0, false), blade(t1, false), blade(t1, true))
                draft.quad(blade(t1, true), blade(t1, false), blade(t0, false), blade(t0, true))
            }
            let lead = (0...steps).map { blade(Float($0) / Float(steps), true) }, trail = (0...steps).map { blade(Float($0) / Float(steps), false) }
            draft.path(lead + trail.reversed(), closed: true, tone: 0.62, width: 0.75)
        }
    }

    // MARK: Raspberry Pi 5

    private mutating func pi() {
        start(.board, .board, width: 1.2, tone: 1)
        draft.slab(V3(0, -1.4, 0), 85, 56, 1.4, radius: 3)
        start(.board, width: 0.7, tone: 0.55)
        for (x, y) in [(3.5, 3.5), (61.5, 3.5), (3.5, 52.5), (61.5, 52.5)] as [(Float, Float)] {
            draft.ring(at(x, y, 0.02), 1.35, steps: 24); draft.ring(at(x, y, 0.02), 2.85, steps: 32, tone: 0.4)
        }
        for (x, y) in [(3.5, 9.5), (61.5, 46.5)] as [(Float, Float)] { draft.ring(at(x, y, 0.02), 1.5, steps: 24, tone: 0.45) }

        // Processor: a folded lid with a raised band across its middle.
        start(.soc, .satin, width: 0.9, tone: 0.8)
        block(24.7, 14.3, 41.6, 31.2, 1.46)
        start(.soc, .lid, width: 1, tone: 1)
        block(24.7, 17.82, 41.6, 27.68, 0.85, base: 1.46)
        draft.ring(at(25.6, 30.25, 1.48), 0.5, steps: 14, tone: 0.5, width: 0.6)

        start(.ram, width: 0.9, tone: 0.85); block(25.9, 34.2, 40.4, 44.2, 1.0)
        draft.ring(at(39.4, 43.2, 1.02), 0.45, steps: 14, tone: 0.5, width: 0.6)
        start(.rp1, width: 0.9, tone: 0.85); block(52.5, 29.1, 64.5, 41.1, 1.2)
        draft.ring(at(53.5, 40.1, 1.22), 0.4, steps: 14, tone: 0.5, width: 0.6)
        draft.outline(at(58.5, 35.1, 1.22), u: V3(4.4, 0, 0), v: V3(0, 0, 4.4), tone: 0.28, width: 0.6)
        start(.pmic, width: 0.8, tone: 0.8); block(8.2, 12.15, 14.2, 18.15, 0.55)
        draft.ring(at(8.9, 17.45, 0.57), 0.3, steps: 12, tone: 0.5, width: 0.6)

        start(.radio, .metal, width: 0.9, tone: 0.85)
        draft.slab(at(12.3, 42.7), 10.8, 13.0, 1.7, radius: 0.8, steps: 3)
        draft.path([at(7.9, 48.2, 1.72), at(7.9, 37.2, 1.72), at(16.7, 37.2, 1.72), at(16.7, 48.2, 1.72)], closed: true, tone: 0.25, width: 0.6)
        start(.radio, width: 0.6, tone: 0.4)
        draft.path([at(0.6, 41.8, 0.03), at(5.9, 36.9, 0.03), at(5.9, 46.9, 0.03)], closed: true) // the antenna is a bare triangle in the board

        start(.phy, width: 0.8, tone: 0.75)
        let q: Float = 4.24, pc = at(64, 23.5)
        let diamond = [V3(0, 0, q), V3(q, 0, 0), V3(0, 0, -q), V3(-q, 0, 0)].map { pc + $0 }
        let top = diamond.map { $0 + V3(0, 0.85, 0) }
        draft.quad(top[0], top[1], top[2], top[3])
        for i in 0..<4 { let j = (i + 1) % 4; draft.quad(diamond[i], diamond[j], top[j], top[i]); draft.line(diamond[i], top[i]) }
        draft.path(top, closed: true); draft.path(diamond, closed: true, tone: 0.5)

        usbStack(.usb2, y: 47, height: 15.45, openings: [1.45, 10.03], tongues: [(4.77, 5.85), (13.37, 14.43)])
        stick(.stick2, y: 47); stick(.stick3, y: 29)
        usbStack(.usb3, y: 29, height: 15.49, openings: [1.57, 10.07], tongues: [(4.03, 5.89), (12.53, 14.39)])

        // Ethernet. The room for the latch steps down towards the board.
        start(.ethernet, .metal, width: 1, tone: 0.95)
        block(66.63, 2.46, 88.0, 18.03, 13.3)
        opening(x: 88.0, y: 10.25, from: 3.8, to: 10.6, half: 6)
        draft.finish = .port
        draft.quad(at(88.03, 7.12, 2.1), at(88.03, 13.38, 2.1), at(88.03, 13.38, 3.8), at(88.03, 7.12, 3.8))
        draft.quad(at(88.03, 8.25, 0.9), at(88.03, 12.25, 0.9), at(88.03, 12.25, 2.1), at(88.03, 8.25, 2.1))
        draft.finish = .metal
        draft.path([(13.38, 3.8), (13.38, 2.1), (12.25, 2.1), (12.25, 0.9), (8.25, 0.9), (8.25, 2.1), (7.12, 2.1), (7.12, 3.8)].map { at(88.05, Float($0.0), Float($0.1)) }, tone: 0.7)
        draft.finish = .lamp
        for y in [4.2, 16.3] as [Float] { draft.box(at(87.9, y, 1.3), V3(0.4, 1.6, 2.2)) }

        // Front edge.
        start(.hdmi, .metal, width: 0.9, tone: 0.9)
        for x in [25.8, 39.2] as [Float] {
            block(x - 3.25, -1.63, x + 3.25, 6.3, 3.35)
            draft.finish = .port
            draft.quad(at(x - 2.4, -1.66, 0.8), at(x + 2.4, -1.66, 0.8), at(x + 2.7, -1.66, 2.6), at(x - 2.7, -1.66, 2.6))
            draft.finish = .metal
            draft.path([at(x - 2.2, -1.68, 0.7), at(x + 2.2, -1.68, 0.7), at(x + 2.75, -1.68, 1.3), at(x + 2.75, -1.68, 2.65), at(x - 2.75, -1.68, 2.65), at(x - 2.75, -1.68, 1.3)], closed: true, tone: 0.7, width: 0.7)
            for s in [-1.4, 1.4] as [Float] { draft.path([at(x + s - 0.6, 0.6, 3.37), at(x + s - 0.6, 3.4, 3.37), at(x + s + 0.6, 3.4, 3.37), at(x + s + 0.6, 0.6, 3.37)], tone: 0.3, width: 0.6) }
        }
        start(.usbc, .metal, width: 0.9, tone: 0.9)
        shell(x: 11.2, from: -1.2, to: 6.12, w: 8.94, h: 3.26)

        start(.sockets, width: 0.8, tone: 0.7)
        block(16.78, 3.05, 21.13, 6.25, 4.3); block(29.74, 2.25, 35.07, 5.45, 4.3)          // clock battery and debug
        for (x0, y0, x1, y1) in [(17.5, 3.7, 20.4, 5.6), (30.5, 2.9, 34.3, 4.8)] as [(Float, Float, Float, Float)] { draft.path([at(x0, y0, 4.32), at(x1, y0, 4.32), at(x1, y1, 4.32), at(x0, y1, 4.32)], closed: true, tone: 0.35, width: 0.6) }
        block(65.23, 48.97, 68.23, 54.97, 4.3)                                               // fan
        block(0.35, 16.15, 2.95, 20.65, 3.3); block(-0.45, 17.4, 0.35, 19.4, 2.0, base: 0.7) // power button
        block(58.96, 6.96, 64.04, 12.04, 2.54)
        start(.sockets, .gold, width: 0.6, tone: 0.8)
        for (x, y) in [(60.23, 8.23), (62.77, 8.23), (60.23, 10.77), (62.77, 10.77)] as [(Float, Float)] { draft.box(at(x, y, 2.54), V3(0.64, 6, 0.64)) }
        start(.lampStatus, .lamp, width: 0.7, tone: 0.7)
        block(0.16, 12.3, 1.2, 14.3, 1.0)

        start(.flex, width: 0.85, tone: 0.75)
        for x in [48.6, 54.8] as [Float] { block(x - 1.5, 0.14, x + 1.5, 16.84, 3.95); draft.path([at(x + 0.6, 2.4, 3.97), at(x + 1.5, 2.4, 3.97), at(x + 1.5, 14.1, 3.97), at(x + 0.6, 14.1, 3.97)], closed: true, tone: 0.45) }
        block(1.1, 23.14, 4.11, 36.84, 3.95); draft.path([at(2.9, 25.8, 3.97), at(4.1, 25.8, 3.97), at(4.1, 34.2, 3.97), at(2.9, 34.2, 3.97)], closed: true, tone: 0.45)

        header()

        start(.small, width: 0.7, tone: 0.5)
        for x in [6.6, 9.1, 13.3, 15.8] as [Float] { block(x - 1, 20.55, x + 1, 23.35, 1.2) }
        for (x, y) in [(5.35, 17.3), (5.35, 13.9), (17.05, 17.3), (17.05, 13.9)] as [(Float, Float)] { block(x - 1, y - 0.6, x + 1, y + 0.6, 0.8) }
        for x in [8.35, 11.75, 14.35] as [Float] { block(x - 0.6, 8.35, x + 0.6, 10.35, 0.8) }
        block(65.35, 40.35, 69.65, 47.65, 1.9); draft.line(at(65.35, 46.2, 1.92), at(69.65, 46.2, 1.92), tone: 0.4)
        block(59.95, 16.3, 62.45, 19.5, 0.8)

        // Everything else that is soldered to the upper side, from the board's own model. Its ink only appears from close by.
        start(.passives, width: 0.55, tone: 0.55)
        for i in stride(from: 0, to: Passives.top.count, by: 5) {
            let v = (0..<5).map { Float(Passives.top[i + $0]) / 100 }
            block(v[0], v[1], v[2], v[3], v[4])
        }
        block(45.5, 40.75, 46.5, 41.25, 0.35) // of the five places for a memory strap, the one for 16 GB

        start(.storage, .metal, width: 0.9, tone: 0.95)
        draft.box(at(7.95, 28.09, -2.82), V3(11.4, 1.42, 11.95))
        draft.box(at(5.2, 28.09, -2.7), V3(15, 0.8, 11)) // the card itself, which looks out over the edge

        // Copper. Quiet, but it follows the real routes between real parts.
        start(.traces, width: 0.45, tone: 0.24)
        for i in 0..<15 { let x = 26.8 + Float(i) * 0.9; draft.line(at(x, 31.2, 0.03), at(x, 34.2, 0.03)) }
        draft.bus(from: V2(at(41.6, 26).x, at(0, 26).z), to: V2(at(52.5, 33.5).x, at(0, 33.5).z), count: 9, pitch: 0.55, across: V2(0, 1), y: 0.03)
        draft.bus(from: V2(at(64.5, 33).x, at(0, 33).z), to: V2(at(71, 30).x, at(0, 30).z), count: 6, pitch: 0.6, across: V2(0, 1), y: 0.03)
        draft.bus(from: V2(at(64.5, 38.5).x, at(0, 38.5).z), to: V2(at(71, 41).x, at(0, 41).z), count: 4, pitch: 0.6, across: V2(0, 1), y: 0.03)
        draft.bus(from: V2(at(55, 29.1).x, at(0, 29.1).z), to: V2(at(51.7, 17).x, at(0, 17).z), count: 8, pitch: 0.6, across: V2(1, 0), y: 0.03)
        draft.bus(from: V2(at(24.7, 26).x, at(0, 26).z), to: V2(at(4.7, 30).x, at(0, 30).z), count: 6, pitch: 0.6, across: V2(0, 1), y: 0.03)
        draft.bus(from: V2(at(29, 14.3).x, at(0, 14.3).z), to: V2(at(25.8, 6.9).x, at(0, 6.9).z), count: 7, pitch: 0.55, across: V2(1, 0), y: 0.03)
        draft.bus(from: V2(at(37, 14.3).x, at(0, 14.3).z), to: V2(at(39.2, 6.9).x, at(0, 6.9).z), count: 7, pitch: 0.55, across: V2(1, 0), y: 0.03)
        for i in 0..<20 { // RP1 fans out to the header
            let t = Float(i) / 19
            draft.path(Drafting.trace(V2(at(53.2 + t * 8, 41.1).x, at(0, 41.1).z), V2(at(30 + t * 26, 49.8).x, at(0, 49.8).z), y: 0.03, startAlongX: false), tone: 0.17)
        }
    }

    /// A stick in the upper socket of a pair. The Pi says which pair, not which of the two.
    private mutating func stick(_ piece: Piece, y: Float) {
        start(piece, .metal, width: 0.8, tone: 0.8); draft.box(at(84, y, 10.4), V3(12, 4.4, 11.8))
        start(piece, .satin, width: 1, tone: 0.95); draft.slab(at(102.5, y, 8.9), 25, 16.5, 7.4, radius: 2.4)
        draft.path([at(96, y - 5.2, 16.32), at(109, y - 5.2, 16.32), at(109, y + 5.2, 16.32), at(96, y + 5.2, 16.32)], closed: true, tone: 0.35, width: 0.6)
    }
    private mutating func usbStack(_ piece: Piece, y: Float, height: Float, openings: [Float], tongues: [(Float, Float)]) {
        start(piece, .metal, width: 1, tone: 0.95)
        block(70.77, y - 6.55, 88.0, y + 6.55, height)
        for from in openings { opening(x: 88.0, y: y, from: from, to: from + 5.12, half: 6.1) }
        for side in [Float(-1), 1] { // the springs that hold a plug
            let c = y + side * 3.1
            draft.path([at(76.2, c - 1.3, height + 0.02), at(82.6, c - 0.7, height + 0.02), at(82.6, c + 0.7, height + 0.02), at(76.2, c + 1.3, height + 0.02)], tone: 0.3, width: 0.6)
        }
        start(piece, .satin, width: 0.7, tone: 0.8)
        for (low, high) in tongues { draft.box(at(84.68, y, low), V3(6.6, high - low, 9.87)) }
    }

    /// A folded steel shell with round sides, like the one of a USB C socket.
    private mutating func shell(x: Float, from y0: Float, to y1: Float, w: Float, h: Float) {
        let ring = Drafting.rounded(w, h, h / 2, steps: 7).map { V2($0.x, h / 2 - $0.y) }
        func p(_ q: V2, _ y: Float) -> V3 { at(x + q.x, y, q.y) }
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            if simd_distance(a, b) > 1e-3 { draft.quad(p(a, y1), p(b, y1), p(b, y0), p(a, y0)); draft.quad(p(a, y0), p(b, y0), p(b, y1), p(a, y1)) }
        }
        draft.finish = .port
        for i in 1..<(ring.count - 1) where simd_distance(ring[i], ring[i + 1]) > 1e-3 { draft.quad(p(ring[0], y0 + 0.05), p(ring[i], y0 + 0.05), p(ring[i + 1], y0 + 0.05), p(ring[i + 1], y0 + 0.05)); draft.quad(p(ring[0], y0 + 0.05), p(ring[i + 1], y0 + 0.05), p(ring[i], y0 + 0.05), p(ring[i], y0 + 0.05)) }
        draft.finish = .metal
        draft.path(ring.map { p($0, y0) }, closed: true); draft.path(ring.map { p($0, y1) }, closed: true, tone: 0.5)
        draft.path(Drafting.rounded(w - 2.3, 0.7, 0.34, steps: 3).map { p(V2($0.x, h / 2 + $0.y), y0 - 0.02) }, closed: true, tone: 0.6, width: 0.6)
        for q in [V2(-w / 2 + h / 2, h), V2(w / 2 - h / 2, h)] { draft.line(p(q, y0), p(q, y1), tone: 0.35) }
        draft.line(p(V2(-w / 2, h / 2), y0), p(V2(-w / 2, h / 2), y1), tone: 0.6); draft.line(p(V2(w / 2, h / 2), y0), p(V2(w / 2, h / 2), y1), tone: 0.6)
    }

    private mutating func opening(x: Float, y: Float, from: Float, to: Float, half: Float) {
        let e = x + 0.03
        draft.finish = .port
        draft.quad(at(e, y - half, from), at(e, y + half, from), at(e, y + half, to), at(e, y - half, to))
        draft.path([at(e, y - half, from), at(e, y + half, from), at(e, y + half, to), at(e, y - half, to)], closed: true, tone: 0.8, width: 0.8)
        draft.finish = .metal
    }

    private mutating func capsule(x: Float, y: Float, height: Float, half: Float, r: Float) {
        let ring = Drafting.rounded(half * 2 + r * 2 - 1, r * 2, r, steps: 8).map { Self.at(x + $0.x, y, height + $0.y) }
        draft.path(ring, closed: true, tone: 0.8, width: 0.8)
        draft.path(Drafting.rounded(half * 1.35, 0.5, 0.24, steps: 3).map { Self.at(x + $0.x, y - 0.01, height + $0.y) }, closed: true, tone: 0.6, width: 0.6)
    }

    /// Physical pin 1 sits on the inner row next to the SD slot. Odd pins run along the inner row.
    static func pin(_ number: Int) -> V3 {
        at(8.37 + Float((number - 1) / 2) * 2.54, number % 2 == 1 ? 51.23 : 53.77)
    }
    static let claimedPins: Set<Int> = [3, 5, 31, 36]

    private mutating func header() {
        start(.header, width: 0.9, tone: 0.8)
        block(7.1, 49.95, 57.9, 55.05, 2.5)
        for i in 1..<20 { let x = 7.1 + Float(i) * 2.54; draft.line(Self.at(x, 49.93, 2.5), Self.at(x, 49.93, 1.6), tone: 0.3, width: 0.6) }
        for n in 1...40 {
            start(Self.claimedPins.contains(n) ? .reservedPins : .pins, .gold, width: 0.65, tone: 0.8)
            draft.box(Self.pin(n) + V3(0, 2.5, 0), V3(0.64, 6.0, 0.64))
        }
        // One loose marker that slides to whichever pin is being inspected.
        start(.pinMarker, .lamp, width: 1.2, tone: 1)
        draft.box(V3(0, 2.4, 0), V3(1.0, 6.6, 1.0))
        draft.ring(V3(0, 0.05, 0), 2.0, steps: 28)
        draft.line(V3(0, 9.0, 0), V3(0, 18.0, 0))
    }

    // MARK: Geekworm X1202

    private mutating func ups() {
        start(.upsBoard, .board, width: 1.2, tone: 1)
        draft.slab(V3(0, -1.6, -20), 85, 96, 1.6, radius: 3, uvSpan: Self.upsSize)
        start(.upsBoard, width: 0.7, tone: 0.5)
        for (x, y) in [(3.5, 92.5), (61.5, 92.5)] as [(Float, Float)] { draft.ring(at(x, y, 0.02), 1.4, steps: 24); draft.ring(at(x, y, 0.02), 3.1, steps: 32, tone: 0.45) }
        // Standoffs carry the Pi.
        start(.upsBoard, .metal, width: 0.8, tone: 0.65)
        for (x, y) in [(3.5, 3.5), (61.5, 3.5), (3.5, 52.5), (61.5, 52.5)] as [(Float, Float)] {
            draft.cylinder(at(x, y, 2.25), axis: V3(0, 1, 0), radius: 2.7, length: 4.5, steps: 28); draft.ring(at(x, y, 4.52), 1.25, steps: 18)
        }

        start(.upsInput, .metal, width: 1.1, tone: 1)
        block(47.33, -1.5, 56.27, 5.35, 3.2)
        capsule(x: 51.8, y: -1.54, height: 1.6, half: 3.2, r: 1.05)

        start(.upsJack, width: 0.95, tone: 0.8)
        block(82.8, 85, 86.7, 94, 11)
        draft.cylinder(at(77.8, 89.5, 5.6), axis: V3(1, 0, 0), radius: 4.6, length: 10, steps: 36)
        draft.finish = .port
        let bore = (0..<28).map { i -> V3 in let a = Float(i) / 28 * 2 * .pi; return at(86.73, 89.5 + cos(a) * 3.2, 6.5 + sin(a) * 3.2) }
        for i in 1..<27 { draft.quad(bore[0], bore[i], bore[i + 1], bore[i + 1]) }
        draft.path(bore, closed: true)
        draft.ring(at(86.76, 89.5, 6.5), 1.0, u: V3(0, 1, 0), v: V3(0, 0, 1), steps: 16)

        start(.upsPorts, .metal, width: 0.9, tone: 0.8)
        for x in [28.6, 48.3] as [Float] {
            block(x - 6.55, 86, x + 6.55, 96.5, 6.6)
            draft.finish = .port
            let hole = [at(x - 5.6, 96.53, 0.9), at(x + 5.6, 96.53, 0.9), at(x + 5.6, 96.53, 5.8), at(x - 5.6, 96.53, 5.8)]
            draft.quad(hole[0], hole[1], hole[2], hole[3]); draft.path(hole, closed: true, tone: 0.75, width: 0.75)
            draft.finish = .metal
            for s in [Float(-3), 3] { draft.path([at(x + s - 0.8, 95, 6.62), at(x + s - 0.6, 90, 6.62), at(x + s + 0.6, 90, 6.62), at(x + s + 0.8, 95, 6.62)], tone: 0.4, width: 0.6) } // spring fingers
        }
        start(.upsPorts, width: 0.8, tone: 0.68)
        for (x, y) in [(71.46, 80.72), (36.5, 76.25), (24.5, 76.25), (12.5, 91.22)] as [(Float, Float)] { xh(x, y) }

        start(.upsPower, width: 0.9, tone: 0.75)
        for (x, y, h, along) in [(51.93, 63.78, 3.8, true), (54.01, 28.59, 3, false), (38.61, 25.05, 3, false)] as [(Float, Float, Float, Bool)] {
            draft.slab(at(x, y), 10.1, 10.1, h, radius: 1.3, steps: 3)
            for s in [Float(-1), 1] { along ? block(x + s * 5.6 - 0.5, y - 2, x + s * 5.6 + 0.5, y + 2, 0.7) : block(x - 2, y + s * 5.6 - 0.5, x + 2, y + s * 5.6 + 0.5, 0.7) }
        }
        start(.upsPower, width: 0.7, tone: 0.55)
        for (x, y, w, d, h) in [(69.16, 62.65, 6.9, 5.9, 2.3), (74.22, 17.12, 5.9, 6.9, 2.3), (68.42, 89.5, 3.4, 4.4, 2.2), (43.1, 4.48, 3.4, 4.4, 2.2),
                                (56.57, 73.98, 4.9, 3.9, 1.5), (67.1, 27.32, 3.9, 4.9, 1.5), (29.66, 41.89, 3.9, 4.9, 1.5), (12.87, 27, 3.9, 4.9, 1.5),
                                (27.1, 20.3, 3.5, 4.5, 0.9), (54, 13.6, 3.3, 3.3, 0.8), (48.4, 13.3, 3.3, 3.3, 0.8), (16.9, 11, 3.3, 3.3, 0.8), (46.2, 40, 3.3, 3.3, 0.8), (38.9, 44.5, 2, 3, 0.8),
                                (78.41, 65.1, 3.2, 2.5, 0.9), (78.41, 68.7, 3.2, 2.5, 0.9), (78.41, 29, 3.2, 2.5, 0.9), (78.41, 25, 3.2, 2.5, 0.9)] as [(Float, Float, Float, Float, Float)] {
            block(x - w / 2, y - d / 2, x + w / 2, y + d / 2, h)
        }
        for x in [66.27, 63.77, 61.27, 51.57, 49.07, 46.57, 44.07] as [Float] { block(x - 0.8, 71.35, x + 0.8, 74.55, 1.6) }
        for x in [23.25, 20.75, 18.25] as [Float] { block(x - 0.8, 21.6, x + 0.8, 24.8, 1.6) }

        // Two lights say the board and the Pi are on, one that it is charging, four how full the pack is.
        start(.upsLamps, .lamp, width: 0.6, tone: 0.6)
        for y in [46.5, 42] as [Float] { draft.box(at(2, y), V3(1, 0.5, 2.2)) }
        start(.lampCharge, .lamp, width: 0.6, tone: 0.6); draft.box(at(2, 37.5), V3(1, 0.5, 2.2))
        for (piece, y) in [(.gauge1, 73.61), (.gauge2, 69.61), (.gauge3, 65.61), (.gauge4, 61.61)] as [(Piece, Float)] {
            start(piece, .lamp, width: 0.6, tone: 0.6); draft.box(at(2, y), V3(1.2, 0.6, 2.4))
        }

        start(.upsButton, width: 0.8, tone: 0.7)
        block(0, 79.15, 6.8, 86.05, 6.9)
        draft.cylinder(at(-1.7, 82.5, 3.6), axis: V3(1, 0, 0), radius: 1.65, length: 3.4, steps: 22)

        start(.pogo, .gold, width: 0.6, tone: 0.85)
        for (x, y) in [(8.8, 1.8), (13.6, 1.8), (17, 3.5), (25, 1.8), (19.5, 48.1), (22, 40.7), (10.91, 51.23), (13.45, 51.23), (38.85, 51.23), (46.47, 51.23), (51.55, 53.77)] as [(Float, Float)] {
            draft.cylinder(at(x, y, 1.95), axis: V3(0, 1, 0), radius: 0.95, length: 3.9, steps: 14); draft.cylinder(at(x, y, 4.2), axis: V3(0, 1, 0), radius: 0.62, length: 0.6, steps: 12)
        }

        // The cells are soldered through at both ends, plus next to the USB ports.
        start(.upsTraces, .metal, width: 0.6, tone: 0.6)
        for row in Self.cellRows { for x in [Float(82.405), 9.595] { draft.cylinder(at(x, row, 0.35), axis: V3(0, 1, 0), radius: 1.85, length: 0.7, steps: 20) } }
        start(.upsTraces, width: 0.5, tone: 0.2)
        draft.line(at(0.4, 56, 0.02), at(84.6, 56, 0.02), tone: 0.6, width: 0.8) // printed where the Pi ends
        draft.bus(from: V2(at(51.8, 5.4).x, at(0, 5.4).z), to: V2(at(54, 23).x, at(0, 23).z), count: 5, pitch: 1.1, across: V2(1, 0), y: 0.02)

        // The adapter's plug. Its presence follows GPIO6, never the battery.
        start(.cable, .satin, width: 1, tone: 1)
        draft.slab(at(51.8, -8.2, -0.4), 11.0, 13.0, 5.0, radius: 1.6, steps: 4)
    }

    /// A two pin XH socket, open at the top with a notch towards the edge.
    private mutating func xh(_ x: Float, _ y: Float) {
        block(x - 3.75, y - 3, x + 3.75, y + 3, 8.1)
        for s in [Float(-1), 1] { block(x + s * 4.3 - 0.55, y - 1.6, x + s * 4.3 + 0.55, y + 1.6, 4.5) }
        draft.finish = .port
        let inside = [at(x - 2.9, y - 2.1, 8.12), at(x + 2.9, y - 2.1, 8.12), at(x + 2.9, y + 2.1, 8.12), at(x - 2.9, y + 2.1, 8.12)]
        draft.quad(inside[0], inside[1], inside[2], inside[3]); draft.path(inside, closed: true, tone: 0.5, width: 0.6)
        let notch = [at(x - 1.75, y + 3.03, 8.1), at(x - 1.1, y + 3.03, 3.7), at(x + 1.1, y + 3.03, 3.7), at(x + 1.75, y + 3.03, 8.1)]
        draft.quad(notch[0], notch[1], notch[2], notch[3]); draft.path(notch, tone: 0.55, width: 0.6)
        draft.finish = .satin
    }

    // MARK: The pack. Four cells in parallel are one reservoir.

    private mutating func pack() {
        for (row, piece) in zip(Self.cellRows, Piece.cells) {
            start(piece, .cell, width: 1.05, tone: 0.9)
            draft.cylinder(at(46, row), axis: V3(1, 0, 0), radius: 9.17, length: 65, steps: 64, caps: false)
            start(.terminals, .metal, width: 0.8, tone: 0.8)
            for side in [Float(-1), 1] {
                let c = at(46 + side * 32.5, row)
                draft.cylinder(c + V3(side * 0.15, 0, 0), axis: V3(1, 0, 0), radius: 8.7, length: 0.7, steps: 48)
                draft.ring(c + V3(side * 0.52, 0, 0), side > 0 ? 4.1 : 6.6, u: V3(0, 1, 0), v: V3(0, 0, 1), steps: 36, tone: 0.55, width: 0.7)
            }
        }
        // The holder is only hinted at, a solid one would hide the thing that matters.
        start(.holders, width: 0.75, tone: 0.34)
        for pair in [(Self.cellRows[0], Self.cellRows[1]), (Self.cellRows[2], Self.cellRows[3])] {
            let mid = (pair.0 + pair.1) / 2, up = Self.cellY * -1 - 1.6 // the board's lower face, seen from the axis of the cells
            for side in [Float(-1), 1] { draft.box(at(46 + side * 36.2, mid, up - 16), V3(4.7, 16, 39.95), solid: false) }
            for y in [mid - 19.97, mid + 19.97] { draft.line(at(9.8, y, up - 6.2), at(82.2, y, up - 6.2), tone: 0.26) }
        }
    }

    // MARK: Where energy and data really travel

    private mutating func energy() {
        func p(_ piece: Piece, _ x: Float, _ y: Float, _ h: Float) -> (V3, Piece) { (Self.at(x, y, h), piece) }
        // Cable: leaves the plug, drops to the bench and runs out of the picture.
        let cable = (0...56).map { i -> V3 in
            let t = Float(i) / 56
            return Self.at(51.8 + 12 * sin(t * 3) * t - 190 * pow(t, 3), -14.6 - 104 * sin(t * 1.35), 2.1 - 34 * smooth(t * 1.9))
        }
        start(.cable, width: 0.95, tone: 0.8)
        draft.cable(cable, radius: 1.75)
        route(cable.reversed().map { ($0, .cable) } + [p(.cable, 51.8, -8, 2.1), p(.upsInput, 51.8, 0, 1.6)], .adapter, width: 2.4)
        route([p(.upsInput, 51.8, 5.4, 0.25), p(.upsBoard, 51.8, 15, 0.25), p(.upsBoard, 54, 18, 0.25), p(.upsBoard, 54, 23, 0.25)], .adapter, width: 2.4)

        // Out to every cell, and back when there is no adapter.
        for (row, piece) in zip(Self.cellRows, Piece.cells) {
            func wall(_ x: Float) -> (V3, Piece) { (Self.at(x, row - 4.6, 8.05), piece) } // along the glass, facing the eye
            // Coil, charger, fuse, then through the board at the plus end.
            let down: [(V3, Piece)] = [p(.upsBoard, 59.6, 28.6, 0.25), p(.upsBoard, 65, 28.6, 0.25), p(.upsBoard, 69.2, 27.0, 0.25), p(.upsBoard, 76.6, 27.0, 0.25), p(.upsBoard, 80.2, 27.0, 0.25), p(.upsBoard, 80.2, row, 0.25),
                                       p(.upsBoard, 82.4, row, 0.8), p(.upsBoard, 82.4, row, -1.8), wall(78), wall(62), wall(46), wall(32), wall(18)]
            route(down, .charge, width: 1.7)
            route(down.reversed(), .drain, width: 1.7)
        }
        // Up through the pogo pins under the Pi's own USB-C pads.
        for x in [8.8, 13.6] as [Float] {
            route([p(.upsBoard, 49, 26, 0.25), p(.upsBoard, 33.4, 25.0, 0.25), p(.upsBoard, 28.9, 20.6, 0.25), p(.upsBoard, x + 4, 11, 0.25), p(.upsBoard, x, 6.5, 0.25), p(.upsBoard, x, 1.8, 0.25), p(.pogo, x, 1.8, 4.5), p(.board, x, 1.8, -1.4), p(.board, x, 6.4, 0.2), p(.board, 11.2, 11.8, 0.2)], .supply, width: 2.0)
        }
        for (i, x) in ([6.6, 9.15, 13.35, 15.85] as [Float]).enumerated() {
            route([p(.board, 11.2, 18.2, 0.2), p(.board, x, 20.4, 0.2), p(.board, x, 24.2, 0.2), p(.board, x + 1.6, 25.6 + Float(i) * 0.2, 0.2), p(.board, 22.6, 26.8 - Float(i) * 1.5, 0.2), p(.board, 24.6, 26.8 - Float(i) * 1.5, 0.2)], .core, width: 1.4)
        }
        for x in stride(from: Float(27.7), through: 39.4, by: 2.6) { route([p(.board, x, 34, 0.2), p(.board, x, 31.2, 0.2)], .memory, width: 1.3) }
        for i in 0..<3 {
            let o = Float(i) * 1.1
            route(Drafting.trace(V2(Self.at(41.7, 24.8 + o).x, Self.at(0, 24.8 + o).z), V2(Self.at(52.4, 32.3 + o).x, Self.at(0, 32.3 + o).z), y: 0.2).map { ($0, Piece.board) }, .southbridge, width: 1.3)
        }
        route([p(.board, 64.4, 33, 0.2), p(.board, 67, 33, 0.2), p(.board, 69, 31, 0.2), p(.board, 71, 31, 0.2)], .storage, width: 1.6)
        route([p(.board, 24.6, 29, 0.2), p(.board, 21.6, 29, 0.2), p(.board, 18.6, 34, 0.2), p(.board, 16, 35.8, 0.2)], .network, width: 1.5)
    }

    /// The processor's lid enlarged, the way a drawing enlarges a detail. The history of the four cores stands on this frame.
    private mutating func landscape() {
        start(.landscape, width: 0.8, tone: 0.5)
        let h = Self.landscape, corners = [at(0, 0, h), at(85, 0, h), at(85, 56, h), at(0, 56, h)]
        let lid = [at(24.6, 17.3, 2.35), at(41.7, 17.3, 2.35), at(41.7, 28.2, 2.35), at(24.6, 28.2, 2.35)]
        draft.path(corners, closed: true)
        for (a, b) in zip(lid, corners) { draft.line(a, b, tone: 0.22, width: 0.6) }
        for i in 0...4 { let x = Float(i) * 21.25; draft.line(at(x, 0, h), at(x, -3, h), tone: 0.6) }
    }

    private mutating func route(_ points: [(V3, Piece)], _ channel: Channel, width: Float) {
        var s: Float = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let e = s + max(simd_distance(a.0 + V3(0, Self.rest(a.1.layer), 0), b.0 + V3(0, Self.rest(b.1.layer), 0)), 0.01)
            draft.flow(a.0, a.1.rawValue, s, b.0, b.1.rawValue, e, channel: channel.rawValue, width: width)
            s = e
        }
    }

    private func smooth(_ t: Float) -> Float { let x = min(max(t, 0), 1); return x * x * (3 - 2 * x) }
}

/// A plate is what is printed and soldered flat on a board: contact shadows, silkscreen, pads. Drawn once, sampled forever.
enum Plate {
    static let density: CGFloat = 22 // pixels per mm

    static func image(size: V2, _ draw: (Pen) -> Void) -> (bytes: [UInt8], width: Int, height: Int) {
        let w = Int(CGFloat(size.x) * density), h = Int(CGFloat(size.y) * density)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.scaleBy(x: density, y: density) // memory row 0 is the far edge of the board, y grows towards it as printed
            c.setBlendMode(.plusLighter)
            draw(Pen(c: c))
        }
        return (bytes, w, h)
    }

    struct Pen {
        let c: CGContext
        /// Soft darkness around the foot of a part.
        func shadow(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, height: Float) {
            let rect = CGRect(x: CGFloat(x0), y: CGFloat(y0), width: CGFloat(x1 - x0), height: CGFloat(y1 - y0))
            for (spread, alpha) in [(CGFloat(0.9), CGFloat(0.55)), (CGFloat(min(height, 9)) * 0.55 + 0.8, 0.42)] {
                c.saveGState()
                c.setShadow(offset: CGSize(width: 4000, height: 0), blur: spread * Plate.density, color: CGColor(red: alpha, green: 0, blue: 0, alpha: 1))
                c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
                c.fill(rect.offsetBy(dx: -4000 / Plate.density, dy: 0))
                c.restoreGState()
            }
        }
        func silk(_ text: String, _ x: Float, _ y: Float, _ size: CGFloat, weight: CGFloat = 0.3, turn: CGFloat = 0) {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 1, blue: 0, alpha: 1)]))
            c.saveGState()
            c.translateBy(x: CGFloat(x), y: CGFloat(y))
            c.rotate(by: turn)
            c.textMatrix = .identity
            c.textPosition = .zero
            CTLineDraw(line, c)
            c.restoreGState()
        }
        /// The board's own printing, made from Raspberry Pi's STEP model.
        func print(_ file: String, size: V2) {
            guard let url = Bundle.main.url(forResource: file, withExtension: "png"), let data = CGDataProvider(url: url as CFURL),
                  let picture = CGImage(pngDataProviderSource: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
            let all = CGRect(x: 0, y: 0, width: CGFloat(size.x), height: CGFloat(size.y))
            c.saveGState()
            c.clip(to: all, mask: picture)
            c.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1)); c.fill(all)
            c.restoreGState()
        }
        func silkBox(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ w: CGFloat = 0.14) {
            c.setStrokeColor(CGColor(red: 0, green: 0.8, blue: 0, alpha: 1)); c.setLineWidth(w)
            c.stroke(CGRect(x: CGFloat(x0), y: CGFloat(y0), width: CGFloat(x1 - x0), height: CGFloat(y1 - y0)))
        }
        func silkFill(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float) {
            c.setFillColor(CGColor(red: 0, green: 0.8, blue: 0, alpha: 1)); c.fill(CGRect(x: CGFloat(x0), y: CGFloat(y0), width: CGFloat(x1 - x0), height: CGFloat(y1 - y0)))
        }
        func pad(_ x: Float, _ y: Float, _ w: Float, _ h: Float) {
            c.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            c.fill(CGRect(x: CGFloat(x - w / 2), y: CGFloat(y - h / 2), width: CGFloat(w), height: CGFloat(h)))
        }
        func vias(_ x0: Float, _ y0: Float, columns: Int, rows: Int, pitch: Float = 1.15, r: Float = 0.27) {
            c.setFillColor(CGColor(red: 0, green: 0.15, blue: 1, alpha: 1))
            for i in 0..<columns { for j in 0..<rows {
                c.fillEllipse(in: CGRect(x: CGFloat(x0 + Float(i) * pitch - r), y: CGFloat(y0 + Float(j) * pitch - r), width: CGFloat(2 * r), height: CGFloat(2 * r)))
            } }
        }
    }

    static func pi() -> (bytes: [UInt8], width: Int, height: Int) {
        image(size: Twin.boardSize) { p in
            for (x0, y0, x1, y1, h) in [(24.7, 14.3, 41.6, 31.2, 2.3), (25.9, 34.2, 40.4, 44.2, 1), (52.5, 29.1, 64.5, 41.1, 1.2), (6.9, 36.2, 17.7, 49.2, 1.7), (8.2, 12.15, 14.2, 18.15, 0.8),
                                        (66.6, 2.5, 88, 18, 13), (70.8, 22.45, 88, 35.55, 15), (70.8, 40.45, 88, 53.55, 15), (7.1, 50, 57.9, 55, 4), (6.7, -1, 15.7, 6.1, 3), (22.55, -1, 29.05, 6.3, 3),
                                        (35.95, -1, 42.45, 6.3, 3), (47.1, 0.1, 50.1, 16.8, 4), (53.3, 0.1, 56.3, 16.8, 4), (1.1, 23.1, 4.1, 36.8, 4), (59, 7, 64, 12, 3), (16.8, 3, 21.1, 6.2, 4),
                                        (29.7, 2.2, 35.1, 5.4, 4), (65.2, 49, 68.2, 55, 4), (65.3, 40.3, 69.7, 47.7, 2)] as [(Float, Float, Float, Float, Float)] { p.shadow(x0, y0, x1, y1, height: h) }
            for i in stride(from: 0, to: Passives.top.count, by: 5) { // two solder joints under every small part
                let v = (0..<4).map { Float(Passives.top[i + $0]) / 100 }, w = v[2] - v[0], d = v[3] - v[1], cx = (v[0] + v[2]) / 2, cy = (v[1] + v[3]) / 2
                for s in [Float(-1), 1] { w > d ? p.pad(cx + s * w * 0.42, cy, w * 0.38, d * 1.15) : p.pad(cx, cy + s * d * 0.42, w * 1.15, d * 0.38) }
            }
            for y in [35.0, 36.5, 38.0, 39.5, 41.0] as [Float] { p.pad(45.55, y, 0.5, 0.6); p.pad(46.45, y, 0.5, 0.6) }
            for (x, y) in [(17.87, 1.5), (20.41, 1.5), (45, 4.27), (45, 1.7), (2.9, 48.6)] as [(Float, Float)] { p.pad(x, y, 1.4, 1.4) }
            p.print("silk", size: Twin.boardSize)
        }
    }

    static func ups() -> (bytes: [UInt8], width: Int, height: Int) {
        image(size: Twin.upsSize) { p in
            for (x0, y0, x1, y1, h) in [(47.3, -1, 56.3, 5.4, 3), (72.8, 85, 86.7, 94, 11), (41.7, 84.2, 54.9, 96, 7), (22, 84.2, 35.2, 96, 7), (66.6, 77.7, 76.4, 83.7, 8), (31.6, 73.2, 41.4, 79.3, 8),
                                        (19.6, 73.2, 29.4, 79.3, 8), (7.6, 88.2, 17.4, 94.2, 8), (46.9, 58.7, 57, 68.8, 4), (49, 23.5, 59.1, 33.6, 3), (33.6, 20, 43.7, 30.1, 3), (65.7, 59.7, 72.6, 65.6, 2),
                                        (71.3, 13.7, 77.2, 20.6, 2), (54.1, 72, 59, 76, 2), (65.1, 24.9, 69, 29.8, 2), (27.7, 39.4, 31.6, 44.3, 2), (10.9, 24.5, 14.8, 29.5, 2), (25.3, 18, 28.9, 22.6, 1), (0, 79.1, 6.8, 86, 7),
                                        (0.8, 0.8, 6.2, 6.2, 4), (58.8, 0.8, 64.2, 6.2, 4), (0.8, 49.8, 6.2, 55.2, 4), (58.8, 49.8, 64.2, 55.2, 4)] as [(Float, Float, Float, Float, Float)] { p.shadow(x0, y0, x1, y1, height: h) }
            p.silk("SupTronics Technologies", 79.6, 38.9, 2.35, turn: .pi); p.silk("5V UPS Shield", 79.6, 43.6, 2.35, turn: .pi); p.silk("X1202 V1.1", 79.6, 47.5, 2.35, turn: .pi)
            p.silk("PWR In", 50.2, 7.4, 1.8); p.silk("5V Out", 39.8, 69.6, 1.7, turn: .pi); p.silk("5V Out", 27.0, 69.6, 1.7, turn: .pi); p.silk("PSW", 12.9, 84.4, 2.2, turn: .pi)
            p.silk("DC", 82.9, 80.7, 2.0, turn: -.pi / 2); p.silk("6-18V", 84.9, 77.4, 2.0, turn: -.pi / 2)
            p.silk("5V0", 3.1, 48.2, 1.5, turn: -.pi / 2); p.silk("PI5", 3.1, 43.7, 1.5, turn: -.pi / 2); p.silk("CHG", 3.1, 39.4, 1.5, turn: -.pi / 2)
            // The battery printed around the four lights.
            p.silkFill(0.7, 59.3, 1.1, 76.1); p.silkFill(5.8, 59.3, 6.3, 76.1); p.silkFill(1.1, 75.6, 5.8, 76.1); p.silkFill(1.1, 59.3, 5.8, 59.8)
            for y in [59.8, 63.0, 67.0, 71.0, 75.0] as [Float] { p.silkFill(1.1, y, 5.8, min(y + 1.2, 75.6)) }
            p.silkBox(2.2, 57.7, 4.8, 59.3, 0.4)
            for (x, y, w, h) in [(46.6, 58.4, 10.7, 10.8), (48.7, 23.2, 10.7, 10.8), (33.3, 19.7, 10.7, 10.8), (53.5, 70.3, 6.2, 7.4), (9.2, 23.9, 7.4, 6.2), (65.4, 59.3, 7.6, 6.7)] as [(Float, Float, Float, Float)] { p.silkBox(x, y, x + w, y + h) }
            p.vias(44.0, 57.6, columns: 3, rows: 9, pitch: 1.0); p.vias(56.8, 78.4, columns: 7, rows: 8, pitch: 1.05); p.vias(60.0, 32.4, columns: 6, rows: 5, pitch: 1.0)
            p.vias(26.2, 8.4, columns: 16, rows: 7, pitch: 1.05); p.vias(24.0, 26.4, columns: 8, rows: 6, pitch: 1.05); p.vias(61.0, 14.8, columns: 7, rows: 5, pitch: 1.0); p.vias(76.0, 6.6, columns: 5, rows: 3, pitch: 1.6)
            for i in 0..<24 { let a = Float(i) * 2.399; p.pad(34 + cos(a) * (2 + Float(i % 4)), 42.4 + sin(a) * (2.0 + Float(i % 3)), 1.1, 0.6); p.pad(20 + cos(a) * (3 + Float(i % 4)), 15 + sin(a) * (2 + Float(i % 4)), 1.1, 0.6) }
        }
    }
}
