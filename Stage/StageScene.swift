import Foundation
import simd

/// What the Pi reports, in the terms the drawing understands. Anything the Pi did not say stays nil and is drawn as unknown.
struct StageState: Equatable, Sendable {
    enum Link: Sendable { case dust, stale, live }
    var link = Link.dust
    var charge: Float?              // 0…1, one gauge for the four cells together
    var today: Float?               // the level of now, only while the drawing shows another moment
    var volts: Float?               // pack voltage, lights the same lamps as on the board
    var adapter: Bool?
    var rising: Bool?               // measured trend, nil until there is one
    var replay = false              // a moment of the past, nothing is happening now
    var watts: Float?               // what the Pi's power chip adds up to
    var temperature: Float?
    var cores = SIMD4<Float>.zero
    var fan: Float?                 // rpm
    var network: Float = 0          // bytes per second
    var disk: Float = 0
    var throttled = false
    var card = false                // it started from the microSD card, so that is where its files move
    var sticks = V2(0, 0)           // 1 when something is plugged into the USB 2 and the USB 3 pair
    var calm = false                // Reduce Motion
    var paper: Float = 0            // 1 light appearance, 0 dark
    var history: [SIMD4<Float>] = []// newest first, one per sample
}

/// A camera pose and how open the stack is. Every screen of the app is one of these.
struct Shot: Equatable, Sendable {
    var target = V3(4, 0, -6)
    var place = V2(0.5, 0.5)            // where the target lands, as a fraction of the screen
    var scale: Float = 3                // points per mm on a 440 point wide screen
    var yaw: Float = 38, pitch: Float = 30, fov: Float = 16
    var open = SIMD4<Float>.zero        // extra height of fan, Pi, X1202, cells
    var seen = SIMD4<Float>(repeating: 1)
    var focus: [Piece] = []             // when set, everything else steps back
    var ground: Float = 0               // the CPU landscape
    var floor: Float = 1
    var energy: Float = 1
    var pin: Int?

    static let overview = Shot(target: V3(3, 2, -9), place: V2(0.520, 0.552), scale: 2.80, yaw: 37, pitch: 29,
                               open: SIMD4(50, 29, -12, -50))
    /// Seen from the side, where the split between the wall, the pack and the Pi is plain.
    static let power = Shot(target: V3(4, 2, -16), place: V2(0.5, 0.232), scale: 3.3, yaw: 15, pitch: 8,
                            open: SIMD4(150, 26, 0, -13), seen: SIMD4(0, 1, 1, 1))
    static let system = Shot(target: V3(0, 24, 0), place: V2(0.5, 0.25), scale: 3.35, yaw: 28, pitch: 31,
                             open: SIMD4(130, 0, -120, -180), seen: SIMD4(0, 1, 0, 0), ground: 1, floor: 0)
    static let hardware = Shot(target: V3(-9, 12, -24), place: V2(0.5, 0.21), scale: 6.2, yaw: 200, pitch: 40,
                               open: SIMD4(120, 0, -110, -170), seen: SIMD4(0, 1, 0, 0), floor: 0, energy: 0.4)
    static let control = Shot(target: V3(3, 4, -10), place: V2(0.5, 0.205), scale: 2.9, yaw: 38, pitch: 26)

    /// The macro lens follows whichever pin is being looked at. `turned` looks from the HDMI side instead.
    static func pin(_ number: Int, turned: Bool = false) -> Shot {
        var s = hardware
        let p = Twin.pin(number)
        s.target = V3(p.x * 0.82, 11, -22)
        s.scale = 8.6; s.yaw = turned ? 18 : 198; s.pitch = 38; s.pin = number
        if turned { s.place.y = 0.185 } // from this side the board hangs below its pins
        return s
    }
}

/// Closed form damped spring. It never overshoots because a frame came late.
struct Spring<S: SIMD> where S.Scalar == Float {
    var x: S, v = S.zero, target: S
    var response: Float, damping: Float

    init(_ x: S, response: Float = 0.7, damping: Float = 0.9) { self.x = x; target = x; self.response = response; self.damping = damping }

    mutating func step(_ dt: Float) {
        let w = 2 * Float.pi / response, z = min(damping, 0.9999), a = x - target
        let wd = w * (1 - z * z).squareRoot(), e = exp(-z * w * dt), c = cos(wd * dt), s = sin(wd * dt)
        let b = (v + a * (z * w)) / wd
        let next = (a * c + b * s) * e
        v = ((b * c - a * s) * wd - (a * c + b * s) * (z * w)) * e
        x = target + next
    }
    var settled: Bool { let d = x - target; return (d * d).sum() < 1e-6 && (v * v).sum() < 1e-5 }
}

/// Linear light in Display P3. Ink is neutral. Colour means energy.
enum Tint {
    static let ink = V3(0.56, 0.63, 0.74), mint = V3(0.10, 0.86, 0.55), blue = V3(0.17, 0.46, 1.0)
    static let amber = V3(1.0, 0.45, 0.09), coral = V3(1.0, 0.17, 0.07), unknown = V3(0.40, 0.47, 0.56)
    static func heat(_ celsius: Float) -> V3 {
        let cool = V3(0.55, 0.60, 0.62), warm = V3(0.90, 0.80, 0.66)
        if celsius < 64 { return simd_mix(cool, warm, V3(repeating: simd_clamp((celsius - 44) / 20, 0, 1))) }
        if celsius < 72 { return simd_mix(warm, amber, V3(repeating: (celsius - 64) / 8)) }
        return simd_mix(amber, coral, V3(repeating: simd_clamp((celsius - 74) / 6, 0, 1)))
    }
}

/// Turns the Pi's state and the user's fingers into one frame. Owned by whichever thread draws.
final class StageScene {
    let twin: Twin
    private let bounds: [(min: V3, max: V3)]
    private let faces: [[(a: V3, b: V3, c: V3)]]   // of each piece, to find what a finger touches

    var state = StageState() { didSet {
        if !state.replay, !oldValue.replay, state.link == .live, oldValue.link == .live, state.adapter != oldValue.adapter, oldValue.adapter != nil, let on = state.adapter { surge(on) }
        if state.throttled, !oldValue.throttled, state.link == .live { sweep(Tint.amber); ping(.soc, color: Tint.coral) }
        if state.history.first != oldValue.history.first || state.history.count != oldValue.history.count { sampleAge = 0 }
    } }
    var samplePeriod: Float = 1             // seconds between two entries of the history
    var size = V2(440, 956)                 // points
    var pixels: Float = 3
    var headroom: Float = 1                 // how much brighter than white the screen can go right now
    private var shine: Float = 1            // the same, without its steps
    var cornerRadius: Float = 62            // ponytail: the iPhone 16 Pro Max. UIView.effectiveRadius(corner:) knows it for any other phone
    var leaders: [(piece: Piece, offset: V3, label: V2, side: Float)] = []
    var leaderAlpha = Spring(SIMD2<Float>(0, 0), response: 0.5, damping: 1)
    private(set) var shot = Shot.overview

    private var camera: Spring<SIMD4<Float>>    // target xyz, scale
    private var lens: Spring<SIMD4<Float>>      // yaw, pitch, fov, ground
    private var place: Spring<SIMD2<Float>>
    private var open: Spring<SIMD4<Float>>
    private var seen: Spring<SIMD4<Float>>
    private var rest: Spring<SIMD4<Float>>      // floor, energy, focus, link
    private var level = Spring(SIMD2<Float>(0, 0), response: 1.6, damping: 1)       // charge, meniscus
    private var cores = Spring(SIMD4<Float>.zero, response: 0.9, damping: 1)
    private var climate = Spring(SIMD4<Float>(45, 0, 0, 0), response: 1.6, damping: 1) // temperature, watts, network, disk
    private var plug = Spring(SIMD2<Float>(0, 0), response: 0.55, damping: 0.72)    // 1 plugged in
    private var sticks = Spring(SIMD2<Float>(0, 0), response: 0.55, damping: 0.72)  // plugged into USB 2 and USB 3
    private var tint = Spring(SIMD4<Float>(0, 0, 0, 0), response: 0.9, damping: 1)  // colour of the energy, w how much of it there is
    private var rotor: Float = 0, rotorSpeed: Float = 0
    private var focusAmount = [Float](repeating: 1, count: Piece.allCases.count)
    private var sliceAt = Spring(SIMD2<Float>(0, 0), response: 0.22, damping: 0.9)
    /// Which second of the last minute lies under a finger on the relief.
    func second(at p: V2) -> Int {
        let u = matrices(), far = u.inverse * simd_float4(p.x / size.x * 2 - 1, 1 - p.y / size.y * 2, 0.5, 1)
        let dir = V3(far.x, far.y, far.z) / far.w - u.eye, z = u.eye.z + dir.z * (height(.pi) + Twin.landscape - u.eye.y) / dir.y
        return Int(simd_clamp((0.5 - z / 56) * 62, 0, 61))
    }
    /// Cuts the relief at one second of the last minute. Nil puts it together again.
    func slice(_ sample: Int?) { if let sample { if sliceAt.target.y == 0 { sliceAt.x.x = Float(sample) }; sliceAt.target = V2(Float(sample), 1) } else { sliceAt.target.y = 0 } }
    private var pinSpot = Spring(SIMD4<Float>(0, 0, 0, 0), response: 0.32, damping: 0.78)
    private var phases = [Double](repeating: 0, count: Channel.allCases.count)
    private var reveal: Float = -0.4
    private var contact = V3.zero
    private var sampleAge: Float = 0
    private var edge = (age: Float(9), color: V3.zero)
    private var waves: [(piece: Piece, age: Float, color: V3, strength: Float)] = []
    private var comets: [(from: V2, bend: V2, to: Piece, age: Float, color: V3)] = []
    private var time: Float = 0
    private var blinkUntil: Float = -1
    private var lift = Spring(SIMD2<Float>(0, 0), response: 0.45, damping: 0.9)     // 1 while the drawing has left the page for that
    var held: Float?                            // 0…1 of a button that turns the Pi off, pulls the ink back to the wall
    private var scroll: Float = 0, sinceScroll: Float = 99
    /// How far down the glass the drawing stands, with the page it is printed on.
    private var top: Float { place.x.y - scroll * (1 - lift.x.x) / size.y }
    /// The page was scrolled until only the ground is left, and nothing else moves on the glass.
    var away: Bool { top < -0.4 && edge.age > 2.4 && comets.isEmpty }

    // Fingers
    private var orbit = Spring(SIMD2<Float>(0, 0), response: 0.9, damping: 0.92)
    private var spin = V2(0, 0)
    private var sinceTouch: Float = 99
    private var touching = false
    private var spread = Spring(SIMD2<Float>(1, 1), response: 0.6, damping: 0.75)

    init(twin: Twin, shot: Shot = .overview) {
        self.twin = twin
        var b = [(min: V3, max: V3)](repeating: (V3(repeating: 1e9), V3(repeating: -1e9)), count: Piece.allCases.count)
        for v in twin.draft.vertices {
            let i = Int(v.normal.w), p = V3(v.position.x, v.position.y, v.position.z)
            b[i] = (simd_min(b[i].min, p), simd_max(b[i].max, p))
        }
        bounds = b
        var f = [[(a: V3, b: V3, c: V3)]](repeating: [], count: Piece.allCases.count)
        let v = twin.draft.vertices, order = twin.draft.indices
        func corner(_ i: Int) -> V3 { let p = v[Int(order[i])].position; return V3(p.x, p.y, p.z) }
        for i in stride(from: 0, to: order.count - 2, by: 3) { f[Int(v[Int(order[i])].normal.w)].append((corner(i), corner(i + 1), corner(i + 2))) }
        faces = f
        camera = Spring(.init(shot.target, shot.scale), response: 1.05, damping: 0.95)
        lens = Spring(.init(shot.yaw, shot.pitch, shot.fov, shot.ground), response: 1.05, damping: 0.95)
        place = Spring(shot.place, response: 1.05, damping: 0.95)
        open = Spring(shot.open, response: 0.95, damping: 0.82)
        seen = Spring(shot.seen, response: 0.35, damping: 1)
        rest = Spring(.init(shot.floor, shot.energy, 0, 0), response: 0.8, damping: 1)
        self.shot = shot
    }

    // MARK: Direction

    func go(to next: Shot, animated: Bool = true) {
        shot = next
        camera.response = 1.05; lens.response = 1.05; place.response = 1.05; open.response = 0.95
        camera.target = .init(next.target, next.scale)
        lens.target = .init(next.yaw, next.pitch, next.fov, next.ground)
        // Turn the short way round.
        lens.target.x += ((lens.x.x - next.yaw) / 360).rounded() * 360
        place.target = next.place
        open.target = next.open
        seen.target = next.seen
        rest.target.x = next.floor; rest.target.y = next.energy
        recenter()
        if let pin = next.pin { pinSpot.target = .init(Twin.pin(pin), 1); if pinSpot.x.w < 0.02 { pinSpot.x = .init(Twin.pin(pin), pinSpot.x.w) } } else { pinSpot.target.w = 0 }
        guard !animated || state.calm else { return }
        camera.x = camera.target; lens.x = lens.target; place.x = place.target; open.x = open.target; seen.x = seen.target
        camera.v = .zero; lens.v = .zero; place.v = .zero; open.v = .zero; seen.v = .zero
        rest.x.x = rest.target.x; rest.x.y = rest.target.y; pinSpot.x = pinSpot.target; pinSpot.v = .zero
    }

    /// Between two views with the finger, 0 the one, 1 the other.
    func lean(_ a: Shot, _ b: Shot, _ k: Float) {
        func mix(_ x: SIMD4<Float>, _ y: SIMD4<Float>) -> SIMD4<Float> { x + (y - x) * k }
        let turn = ((a.yaw - b.yaw) / 360).rounded() * 360, whole = ((lens.x.x - a.yaw) / 360).rounded() * 360
        camera.target = mix(.init(a.target, a.scale), .init(b.target, b.scale)); place.target = a.place + (b.place - a.place) * k
        lens.target = mix(.init(a.yaw, a.pitch, a.fov, a.ground), .init(b.yaw + turn, b.pitch, b.fov, b.ground)); lens.target.x += whole
        open.target = mix(a.open, b.open); seen.target = mix(a.seen, b.seen)
        rest.target.x = a.floor + (b.floor - a.floor) * k; rest.target.y = a.energy + (b.energy - a.energy) * k
        camera.response = 0.22; lens.response = 0.22; place.response = 0.22; open.response = 0.22
        shot = k < 0.5 ? a : b; pinSpot.target.w = 0; leaderAlpha.target = .zero
    }

    /// Comes closer to a few parts and lets everything else step back.
    func inspect(_ pieces: [Piece], place: V2 = V2(0.5, 0.33)) {
        guard !pieces.isEmpty else { return }
        var s = Shot.overview, lo = V3(repeating: 1e9), hi = -lo
        for p in pieces {
            let lift = V3(0, Twin.rest(p.layer) + s.open[p.layer.rawValue], 0), b = bounds[p.rawValue]
            lo = simd_min(lo, b.min + lift); hi = simd_max(hi, b.max + lift)
        }
        s.target = (lo + hi) / 2; s.place = place; s.focus = pieces
        s.scale = simd_clamp(300 / simd_length(hi - lo), 2.9, 8)
        if pieces == [.storage] { s.yaw = -52; s.pitch = -7; s.floor = 0 } // the card sits under the board and looks out over its edge
        go(to: s)
    }

    /// Shows a part above a sheet, wherever the page was scrolled to, and goes back to the same view afterwards.
    func lend(_ pieces: [Piece]) {
        kept = kept ?? (shot, leaderAlpha.target)
        inspect(pieces, place: V2(0.5, 0.21 + scroll / size.y)); leaderAlpha.target = .zero
    }
    func giveBack() { if let k = kept { go(to: k.shot); leaderAlpha.target = k.labels; kept = nil } }
    /// The Pi can come back while a sheet has the drawing. The pointers then wait until it is given back.
    func point(_ on: Bool) { if kept != nil { kept?.labels = on ? .one : .zero } else { leaderAlpha.target = on ? .one : .zero } }
    private var kept: (shot: Shot, labels: SIMD2<Float>)?

    /// The pin closest to a finger, for tapping straight on the header.
    func pin(near point: V2) -> Int? {
        let m = matrices().viewProj, up = V3(0, height(.pi) + 6, 0)
        let all = (1...40).map { n -> (Int, Float) in
            let c = m * simd_float4(Twin.pin(n) + up, 1)
            return (n, simd_distance(V2((c.x / c.w * 0.5 + 0.5) * size.x, (0.5 - c.y / c.w * 0.5) * size.y), point))
        }
        return all.min { $0.1 < $1.1 }.flatMap { $0.1 < 44 ? $0.0 : nil }
    }

    /// Skips every transition. Used for the first frame, for Reduce Motion and by the look development tool.
    func settle() {
        apply()
        go(to: shot, animated: false)
        level.x = level.target; cores.x = cores.target; climate.x = climate.target; plug.x = plug.target; sticks.x = sticks.target; sliceAt.x = sliceAt.target; tint.x = tint.target; rest.x = rest.target
        reveal = state.link == .dust ? -0.4 : 2; shine = headroom
        leaderAlpha.x = leaderAlpha.target
        for p in Piece.allCases { focusAmount[p.rawValue] = shot.focus.isEmpty || shot.focus.contains(p) ? 1 : 0.22 }
        rotorSpeed = (state.fan ?? 0) / 60 * 2 * .pi
    }

    /// The drawing is printed on the page. `turning` is for a change of page, where the camera has to catch up instead of jumping.
    /// Only the page that appeared last counts, the one before it may still be coasting.
    func scrolled(_ points: Float, by page: UUID? = nil, turning: Bool = false) {
        if turning { if !state.calm { place.x.y += (points - scroll) / size.y }; reader = page } else if page != reader { return }
        if points != scroll { sinceScroll = 0 }
        scroll = points
    }
    private var reader: UUID?

    // MARK: Fingers

    func drag(_ delta: V2) {
        touching = true; sinceTouch = 0
        orbit.x += V2(-delta.x * 0.42, delta.y * 0.24)
        orbit.x.y = simd_clamp(orbit.x.y, -24 - lens.target.y * 0.3, 52)
        orbit.target = orbit.x; orbit.v = .zero; spin = .zero
    }
    func release(_ velocity: V2) { touching = false; sinceTouch = 0; spin = V2(-velocity.x * 0.42, velocity.y * 0.24) }
    func pinch(_ factor: Float) { sinceTouch = 0; spread.x = simd_clamp(spread.x * factor, V2(repeating: 0), V2(repeating: 1.7)); spread.target = spread.x; spread.v = .zero }
    func recenter() { orbit.target = V2((orbit.x.x / 360).rounded() * 360, 0); orbit.response = 1.05; spin = .zero; spread.target = SIMD2(1, 1); sinceTouch = 99 }

    /// The part under a finger. The exact spot first, then a little around it, because a finger is wider than a pin.
    func pick(_ point: V2) -> Piece? {
        let u = matrices()
        var plate: Piece?
        for (radius, count) in [(Float(0), 1), (9, 6), (17, 10)] {
            var best: (piece: Piece, near: Float)?
            for i in 0..<count {
                let a = Float(i) / Float(count) * 2 * .pi
                guard let hit = cast(point + V2(cos(a), sin(a)) * radius, u.inverse, u.eye) else { continue }
                switch hit.piece {
                case .board, .passives, .small, .traces: plate = plate ?? .board
                case .upsBoard, .upsPower, .upsTraces: plate = plate ?? .upsBoard
                case .holders: plate = plate ?? .holders
                default: if hit.near < best?.near ?? .infinity { best = hit }
                }
            }
            if let best { return best.piece }
        }
        return plate
    }
    /// The first surface a line of sight meets.
    private func cast(_ p: V2, _ inverse: simd_float4x4, _ eye: V3) -> (piece: Piece, near: Float)? {
        let far = inverse * simd_float4(p.x / size.x * 2 - 1, 1 - p.y / size.y * 2, 0.5, 1), dir = simd_normalize(V3(far.x, far.y, far.z) / far.w - eye)
        var best: (piece: Piece, near: Float)?
        for piece in Piece.allCases where piece != .landscape && piece != .pinMarker && !faces[piece.rawValue].isEmpty && presence(piece) > 0.5 {
            let b = bounds[piece.rawValue], from = eye - V3(0, height(piece.layer), 0)
            let t0 = (b.min - from) / dir, t1 = (b.max - from) / dir
            guard simd_max(t0, t1).min() > max(simd_min(t0, t1).max(), 0) else { continue }
            for f in faces[piece.rawValue] {
                let e1 = f.b - f.a, e2 = f.c - f.a, h = simd_cross(dir, e2), det = simd_dot(e1, h)
                guard abs(det) > 1e-9 else { continue }
                let s = from - f.a, x = simd_dot(s, h) / det
                guard x >= 0, x <= 1 else { continue }
                let q = simd_cross(s, e1), y = simd_dot(dir, q) / det
                guard y >= 0, x + y <= 1 else { continue }
                let near = simd_dot(e2, q) / det
                if near > 0, near < best?.near ?? .infinity { best = (piece, near) }
            }
        }
        return best
    }

    /// Where a part is on screen right now, in points.
    func project(_ piece: Piece) -> V2 {
        let u = matrices(), c = u.viewProj * simd_float4(centre(piece), 1)
        return V2((c.x / c.w * 0.5 + 0.5) * size.x, (0.5 - c.y / c.w * 0.5) * size.y)
    }

    // MARK: Events

    /// A command leaves the finger and flies to the part it is for.
    func send(from point: V2, to piece: Piece, color: V3 = Tint.ink * 1.6) {
        guard !state.calm else { return }
        let to = project(piece), mid = (point + to) / 2, d = to - point
        comets.append((point, mid + V2(-d.y, d.x) * 0.28, piece, 0, color))
        if comets.count > 4 { comets.removeFirst() }
    }
    /// The light on the board, in step with what Identify does to the real one.
    func blink(for seconds: Float) { blinkUntil = time + seconds }
    /// Rings out of a part once the Pi has confirmed something happened there.
    func ping(_ piece: Piece, color: V3, strength: Float = 1) {
        waves.append((piece, 0, color, strength))
        if waves.count > Int(STAGE_WAVES) { waves.removeFirst() }
    }
    func sweep(_ color: V3) { edge = (0, color) }
    private func surge(_ on: Bool) {
        edge = (0, on ? Tint.mint : Tint.blue)
        ping(on ? .upsInput : .cell1, color: on ? Tint.mint : Tint.blue, strength: 0.8)
    }

    // MARK: Time

    /// True while something is still moving, so the caller knows whether it can slow down.
    private(set) var busy = true

    private func apply() {
        let s = state
        level.target = V2(s.charge ?? 0, s.charge == nil ? 0 : 1)
        level.response = s.today == nil ? 1.6 : 0.2; tint.response = s.today == nil ? 0.9 : 0.2 // under a finger it follows the finger
        cores.target = s.cores
        climate.target = .init(s.temperature ?? 40, s.watts ?? 0, min(1, log10(1 + s.network / 2000) / 3), min(1, log10(1 + s.disk / 20000) / 3))
        plug.target = V2(repeating: s.adapter == true ? 1 : 0)
        sticks.target = s.sticks
        let color = switch s.adapter {
        case true?: Tint.mint
        case false?: (s.charge ?? 1) < 0.12 ? Tint.amber : Tint.blue
        case nil: Tint.unknown
        }
        // An old reading keeps its level but loses its colour. Nobody knows if that energy is still moving.
        tint.target = s.link == .live ? .init(color, s.adapter == nil ? 0.25 : 1) : .init(simd_mix(color, Tint.unknown, V3(repeating: 0.86)), 0.42)
        rest.target.w = s.link == .live ? 1 : (s.link == .stale ? 0.12 : 0)
    }

    func advance(_ step: Float) {
        let dt = min(step, 1.0 / 20)
        time += dt; sinceTouch += dt; sinceScroll += dt; shine += (headroom - shine) * min(1, dt * 4)
        apply()
        camera.step(dt); lens.step(dt); place.step(dt); open.step(dt); seen.step(dt); rest.step(dt)
        level.step(dt); cores.step(dt); climate.step(dt); plug.step(dt); tint.step(dt); pinSpot.step(dt); leaderAlpha.step(dt); sliceAt.step(dt); sticks.step(dt); lift.target.x = held == nil ? 0 : 1; lift.step(dt)

        if !touching {
            if simd_length(spin) > 1 {
                orbit.x += spin * dt; spin *= exp(-3.2 * dt); orbit.target = orbit.x
                orbit.x.y = simd_clamp(orbit.x.y, -24 - lens.target.y * 0.3, 52)
            } else if sinceTouch > 3.2 {
                if sinceTouch < 90 { orbit.target = V2((orbit.x.x / 360).rounded() * 360, 0); orbit.response = 2.4; spread.target = V2(1, 1) } // left alone it turns back slowly
                orbit.step(dt)
            }
        }
        spread.step(dt)

        // Ink runs out from the power input when the Pi answers, and is pulled back when it goes quiet.
        if let held { reveal += (1.36 - 1.76 * held - reveal) * min(1, dt * 10) }
        else { reveal = state.link == .dust ? max(-0.4, min(reveal, 1.36) - dt * 1.3) : min(2, reveal + dt * (state.calm ? 9 : lift.x.x > 0.01 ? 4 : 0.78)) }
        sampleAge += dt

        let wanted = (state.link == .live ? state.fan ?? 0 : 0) / 60 * 2 * .pi
        rotorSpeed += (wanted - rotorSpeed) * min(1, dt * 1.4)
        if !state.calm { rotor = (rotor + rotorSpeed * dt * 0.012).truncatingRemainder(dividingBy: 2 * .pi) } // slowed down, a real 3600 rpm strobes

        let e = min(1, dt * 7)
        for p in Piece.allCases {
            let to: Float = shot.focus.isEmpty || shot.focus.contains(p) ? 1 : 0.22
            focusAmount[p.rawValue] += (to - focusAmount[p.rawValue]) * e
        }

        let w = climate.x.y
        let speeds: [Channel: Float] = [.adapter: 95, .charge: 62, .drain: 26 + 11 * w, .supply: 24 + 11 * w, .core: 26 + 90 * (cores.x.sum() / 4), .memory: 40,
                                        .southbridge: 30 + 60 * max(climate.x.z, state.card ? 0 : climate.x.w), .storage: 130 * climate.x.w, .network: 130 * climate.x.z, .trace: 46]
        if !state.calm { for (c, v) in speeds { phases[c.rawValue] += Double(v * dt * rest.x.w) } }

        edge.age += dt
        for i in waves.indices { waves[i].age += dt }
        waves.removeAll { $0.age > 1.7 }
        for i in comets.indices { comets[i].age += dt }
        comets.removeAll { $0.age > 1.25 }
        busy = touching || sinceTouch < 6 || sinceScroll < 0.3 || !waves.isEmpty || !comets.isEmpty || edge.age < 2.4 || (reveal > -0.4 && reveal < 2)
            || !camera.settled || !lens.settled || !place.settled || !orbit.settled || !level.settled || !sliceAt.settled || !open.settled || !seen.settled || !plug.settled || !leaderAlpha.settled || !pinSpot.settled
    }

    // MARK: Geometry of the moment

    private func height(_ layer: Layer) -> Float { Twin.rest(layer) + open.x[layer.rawValue] * spread.x.x }
    private func centre(_ piece: Piece) -> V3 { let b = bounds[piece.rawValue]; return (b.min + b.max) / 2 + V3(0, height(piece.layer), 0) }
    private func presence(_ piece: Piece) -> Float {
        let base = seen.x[piece.layer.rawValue]
        switch piece {
        case .cable: return base * simd_clamp(plug.x.x, 0, 1)
        case .pinMarker: return base * pinSpot.x.w
        case .stick2: return base * simd_clamp(sticks.x.x, 0, 1)
        case .stick3: return base * simd_clamp(sticks.x.y, 0, 1)
        case .landscape: return base * simd_smoothstep(0.55, 0.95, lens.x.w) // gone before the camera has left
        default: return base
        }
    }

    private func matrices() -> (viewProj: simd_float4x4, inverse: simd_float4x4, eye: V3, distance: Float) {
        let fit = min(size.x / 440, size.y / 956)
        let sway: Float = state.calm ? 0 : 1
        let yaw = (lens.x.x + orbit.x.x + sin(time * 0.37) * 1.3 * sway) * .pi / 180
        let pitch = (simd_clamp(lens.x.y + orbit.x.y + sin(time * 0.29 + 1) * 0.5 * sway, -8, 88)) * .pi / 180
        let fov = lens.x.z * .pi / 180
        let distance = size.y / (camera.x.w * fit) / 2 / tan(fov / 2)
        let target = V3(camera.x.x, camera.x.y, camera.x.z)
        let dir = V3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        let eye = target + dir * distance
        let z = dir, x = simd_normalize(simd_cross(V3(0, 1, 0), z)), y = simd_cross(z, x)
        let view = simd_float4x4(columns: (.init(x.x, y.x, z.x, 0), .init(x.y, y.y, z.y, 0), .init(x.z, y.z, z.z, 0),
                                           .init(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
        let near = max(distance - 330, 40), far = distance + 420, f = 1 / tan(fov / 2)
        let at = V2(place.x.x * 2 - 1, 1 - top * 2)
        let projection = simd_float4x4(columns: (.init(f * size.y / size.x, 0, 0, 0), .init(0, f, 0, 0),
                                                 .init(-at.x, -at.y, far / (near - far), -1), .init(0, 0, near * far / (near - far), 0)))
        let vp = projection * view
        return (vp, vp.inverse, eye, distance)
    }

    // MARK: The frame

    func frame() -> StageFrame {
        var f = StageFrame()
        let m = matrices(), s = state
        let live = rest.x.w, paper = s.paper
        let energy = V3(tint.x.x, tint.x.y, tint.x.z), amount = tint.x.w
        let heat = Tint.heat(climate.x.x), hot = simd_clamp((climate.x.x - 40) / 45, 0, 1)

        let ink = simd_mix(Tint.ink, V3(0.055, 0.070, 0.095), V3(repeating: paper))
        let body = simd_mix(V3(0.0125, 0.0150, 0.0195), V3(0.70, 0.725, 0.75), V3(repeating: paper))

        let reading: V3 = s.card ? ink * ((0.25 + 0.9 * climate.x.w) * live) : .zero // the card in its slot

        // Parts
        f.parts = Piece.allCases.map { piece in
            var p = StagePart()
            var model = matrix_identity_float4x4
            model.columns.3 = .init(0, height(piece.layer), 0, 1)
            let stale: Float = s.link == .stale ? 0.55 : 1
            let focus = focusAmount[piece.rawValue], here = presence(piece)
            p.body = .init(body, here)
            p.line = .init(ink, here * focus * stale)
            p.glow = .zero
            switch piece {
            case .fanRotor:
                let c = Twin.at(33.1, 27), r = simd_float4x4(simd_quatf(angle: -rotor, axis: V3(0, 1, 0)))
                model = translation(c + V3(0, height(.fan), 0)) * r * translation(-c)
            case .cell0, .cell1, .cell2, .cell3:
                let moving: Float = s.adapter == nil ? 0 : (s.adapter == true ? 1 : 0.35)
                p.glow = .init(energy * (0.55 + 0.45 * focus) * amount, 0)
                p.aux = .init(level.x.x, moving * live, 1.7 * level.x.y, s.today ?? 0)
                p.body = .init(body * 1.25, here)
            case .soc:
                p.glow = .init(heat * (0.75 + 1.1 * hot) * live, hot)
            case .cable:
                model.columns.3.z += (1 - plug.x.x) * 26
                p.glow = .init(energy * 0.10 * live, 0)
                p.aux.y = 2.1
            case .storage: p.glow = .init(reading, 0)
            case .stick2: model.columns.3.x += (1 - sticks.x.x) * 26
            case .stick3: model.columns.3.x += (1 - sticks.x.y) * 26
            case .upsInput:
                p.glow = .init(energy * 0.35 * plug.x.x * live, 0)
            case .upsLamps:
                p.glow = .init(energy * 1.5 * live, 0)
            case .lampCharge:
                p.glow = .init(energy * 1.5 * live * plug.x.x, 0)
            case .gauge1, .gauge2, .gauge3, .gauge4:
                p.glow = .init(energy * ((s.volts ?? 0) >= Piece.gauges[piece]! ? 2.2 : 0.04) * live, 0)
            case .ethernet:
                p.glow = .init(Tint.amber * 0.0, 0)
            case .reservedPins:
                p.glow = .init(energy * 0.25 * live, 0)
                p.body = .init(simd_mix(V3(0.060, 0.044, 0.016), V3(0.60, 0.47, 0.20), V3(repeating: paper)), here)
            case .pins, .pogo:
                p.body = .init(simd_mix(V3(0.050, 0.037, 0.014), V3(0.62, 0.50, 0.24), V3(repeating: paper)), here)
            case .pinMarker:
                model = translation(V3(pinSpot.x.x, height(.pi) + pinSpot.x.y, pinSpot.x.z))
                p.glow = .init(energy * 2.2 * pinSpot.x.w, 0)
                p.line = .init(energy * 1.4, pinSpot.x.w)
            case .upsBoard:
                p.aux.w = 1
            case .lampStatus: // green while the Pi runs, and it blinks when somebody asks which one it is
                let on: Float = time < blinkUntil ? (sin(time * 2 * .pi * 2) > 0 ? 3.2 : 0) : 1.7
                p.glow = .init(Tint.mint * on * live, 0)
            case .passives:
                p.line.w *= simd_smoothstep(3.4, 5.6, camera.x.w)
            case .traces, .upsTraces:
                p.line.w *= 0.9
            default: break
            }
            if !shot.focus.isEmpty, shot.focus.contains(piece) { p.aux.x = max(p.aux.x, piece.layer == .cells ? p.aux.x : (focus - 0.22) / 0.78) }
            p.model = model
            return p
        }

        // Energy
        func light(_ c: V3, _ k: Float, spacing: Float, length: Float, rest: Float, _ channel: Channel) -> StageFlow {
            StageFlow(color: .init(c, k), motion: .init(Float(phases[channel.rawValue].truncatingRemainder(dividingBy: Double(spacing))), spacing, length, rest))
        }
        let on = plug.x.x, off = 1 - simd_clamp(on, 0, 1), known = amount * self.rest.x.y * live
        let watts = simd_clamp(climate.x.y / 12, 0.12, 1)
        let charging: Float = s.adapter == true && s.rising == true ? 1 : 0
        f.flows = Channel.allCases.map { c in
            switch c {
            case .adapter: light(energy, 1.9 * simd_clamp(on, 0, 1) * known, spacing: 46, length: 15, rest: 0.16, c)
            case .charge: light(energy, 1.7 * charging * simd_clamp(on, 0, 1) * known, spacing: 34, length: 11, rest: 0.13, c)
            case .drain: light(energy, 1.7 * off * known, spacing: 34, length: 11, rest: 0.13, c)
            case .supply: light(energy, (1.1 + 1.3 * watts) * known, spacing: 26, length: 9, rest: 0.18, c)
            case .core: light(energy, (0.8 + 1.4 * cores.x.sum() / 4) * known, spacing: 17, length: 6, rest: 0.15, c)
            case .memory: light(ink, 0.7 * known, spacing: 9, length: 2.2, rest: 0.10, c)
            case .southbridge: light(ink, (0.35 + 1.1 * max(climate.x.z, s.card ? 0 : climate.x.w)) * known, spacing: 14, length: 4, rest: 0.10, c)
            case .storage: light(ink, s.card ? 0 : 2.0 * climate.x.w * known, spacing: 12, length: 4, rest: 0.05, c)
            case .network: light(ink, 2.0 * climate.x.z * known, spacing: 12, length: 4, rest: 0.05, c)
            case .trace: light(energy, 0, spacing: 20, length: 6, rest: 0.2, c)
            }
        }

        // The pin being looked at: down its own pad and across to the chip that serves it.
        if pinSpot.x.w > 0.01, let pin = shot.pin, ![1, 2, 4, 6, 9, 14, 17, 20, 25, 30, 34, 39].contains(pin) {
            let start = Twin.pin(pin), end = Twin.at(53.2 + 8 * Float((pin - 1) / 2) / 19, 40.9), lane = start.x + (pin % 2 == 0 ? 1.27 : 0), out = Twin.at(0, 46.4).z
            var path: [V3] = Drafting.trace(V2(end.x, end.z), V2(lane, out), y: 0.25, startAlongX: false).reversed()
            path.insert(contentsOf: [start + V3(0, 8.4, 0), start + V3(0, 0.25, 0), V3(lane, 0.25, start.z)], at: 0)
            var d: Float = 0
            for (a, b) in zip(path, path.dropFirst()) {
                let e = d + simd_distance(a, b), part = Float(Piece.board.rawValue * 257)
                f.wires.append(StageLine(a: .init(a, d), b: .init(b, e), info: .init(part, 2.2, Float(Channel.trace.rawValue), 0)))
                d = e
            }
            f.flows[Channel.trace.rawValue].color = .init(energy, 1.7 * pinSpot.x.w * live)
        }

        // Labels hang from hairlines
        let labels = leaderAlpha.x.x
        if labels > 0.004 {
            f.leaders = leaders.map { StageLeader(anchor: .init($0.offset + pivot($0.piece), Float($0.piece.rawValue)), label: .init($0.label.x, $0.label.y - scroll, labels, $0.side)) }
        }
        f.comets = comets.map { c in
            let to = project(c.to)
            return StageComet(from: .init(c.from.x, c.from.y, c.bend.x, c.bend.y), to: .init(to.x, to.y, c.age * 1.35, 1), color: .init(c.color, 0))
        }
        f.rows = min(s.history.count, Int(STAGE_HISTORY))
        for i in 0..<f.rows { f.history[i] = s.history[i] }

        // Everything the whole picture shares
        var u = StageUniforms()
        u.viewProj = m.viewProj; u.invViewProj = m.inverse; u.eye = .init(m.eye, 1)
        u.size = size * pixels; u.scale = pixels; u.time = s.calm ? 0 : time
        u.link = live; u.reveal = reveal
        // Power comes from the wall, or from the cells when there is no wall.
        if reveal < -0.3 { contact = s.adapter == false ? Twin.at(46, 47, height(.cells)) : Twin.at(51.8, -2, height(.ups)) }
        u.contact = .init(contact, 128)
        u.floorY = height(.cells) - 15; u.floorAlpha = self.rest.x.x * (seen.x.w * 0.85 + 0.15)
        u.ink = .init(ink, 1)
        u.paper0 = .init(simd_mix(V3(0.0072, 0.0092, 0.0128), V3(0.80, 0.825, 0.85), V3(repeating: paper)), 1)
        u.paper1 = .init(simd_mix(V3(0.0015, 0.0019, 0.0028), V3(0.62, 0.65, 0.69), V3(repeating: paper)), 1)
        u.pool = .init(energy * amount, (0.020 + 0.050 * level.x.x) * live)
        let at = V2(place.x.x, top) * size * pixels
        u.center = .init(at.x, at.y, paper, m.distance)
        u.cornerRadius = cornerRadius
        let t = edge.age / 1.9
        u.edge = .init(edge.color, t < 1 && !s.calm ? 1.5 * sin(min(t, 1) * .pi).squareRoot() * (1 - t * 0.4) : 0)
        u.edgePhase = simd_clamp(t * 1.5, 0, 1)
        withUnsafeMutablePointer(to: &u.waves) { p in p.withMemoryRebound(to: simd_float4.self, capacity: Int(STAGE_WAVES)) { w in
            for i in 0..<Int(STAGE_WAVES) { w[i] = .init(0, 0, 0, -1) }
            for (i, wave) in waves.enumerated() { w[i] = .init(centre(wave.piece), 150 * (1 - exp(-wave.age * 1.7))) }
        } }
        withUnsafeMutablePointer(to: &u.waveColor) { p in p.withMemoryRebound(to: simd_float4.self, capacity: Int(STAGE_WAVES)) { w in
            for (i, wave) in waves.enumerated() { w[i] = .init(wave.color, wave.strength * 1.6 * pow(max(0, 1 - wave.age / 1.6), 1.6)) }
        } }
        withUnsafeMutablePointer(to: &u.waveScreen) { p in p.withMemoryRebound(to: simd_float4.self, capacity: Int(STAGE_WAVES)) { w in
            for (i, wave) in waves.enumerated() where !s.calm {
                let c = project(wave.piece) * pixels
                w[i] = .init(c.x, c.y, 150 * (1 - exp(-wave.age * 1.7)) * camera.x.w * pixels, wave.strength * pow(max(0, 1 - wave.age / 1.3), 2))
            }
        } }
        let cellsAt = Twin.at(13.5 + 32.5 * level.x.x, 47, height(.cells)), socAt = Twin.at(33.1, 22.7, height(.pi) + 4), plugAt = Twin.at(51.8, 2, height(.ups) + 3)
        let load = cores.x.sum() / 4
        withUnsafeMutablePointer(to: &u.lamps) { p in p.withMemoryRebound(to: simd_float4.self, capacity: Int(STAGE_LAMPS)) { w in
            w[0] = .init(cellsAt, 17 + 24 * level.x.x); w[1] = .init(socAt, 8.5); w[2] = .init(plugAt, 8)
        } }
        withUnsafeMutablePointer(to: &u.lampColor) { p in p.withMemoryRebound(to: simd_float4.self, capacity: Int(STAGE_LAMPS)) { w in
            w[0] = .init(energy * amount * min(1, level.x.x * 5) * 1.25 * live * seen.x.w, 0)
            w[1] = .init(heat * (0.35 + 1.6 * load + 0.8 * hot) * live * seen.x.y, 0)
            w[2] = .init(energy * plug.x.x * 0.9 * live * seen.x.z, 0)
        } }
        u.cores = cores.x
        u.bloom = 0.085
        u.headroom = shine
        u.terrain = lens.x.w * live
        u.terrainShift = s.calm ? 0 : min(1, sampleAge / max(samplePeriod, 0.1))
        u.terrainSize = .init(85, 26, 56, height(.pi) + Twin.landscape)
        u.slice = .init(sliceAt.x.x, sliceAt.x.y, 0, 0)
        u.terrainLow = .init(ink, 1)
        u.terrainHigh = .init(heat * 1.2, 1)
        f.uniforms = u
        return f
    }

    /// Leaders are written relative to the middle of the top of a part.
    private func pivot(_ piece: Piece) -> V3 { let b = bounds[piece.rawValue]; return V3((b.min.x + b.max.x) / 2, b.max.y, (b.min.z + b.max.z) / 2) }
    private func translation(_ t: V3) -> simd_float4x4 { var m = matrix_identity_float4x4; m.columns.3 = .init(t, 1); return m }
}
