import Foundation
import simd

typealias V3 = SIMD3<Float>
typealias V2 = SIMD2<Float>

/// How a surface answers light. The raw value travels to the shader in `StageVertex.position.w`.
enum Finish: Float {
    case satin = 0, board = 1, metal = 2, cell = 3, lid = 4, gold = 5, port = 6, lamp = 7
}

/// Builds what a technical drawing needs: dark solids that hide whatever is behind them, and the ink on their edges.
/// Units are millimetres, y points up.
struct Drafting {
    private(set) var vertices: [StageVertex] = []
    private(set) var indices: [UInt32] = []
    private(set) var lines: [StageLine] = []
    private(set) var flows: [StageLine] = []
    private(set) var tubes: [Tube] = []

    /// A round bar whose outline depends on where the camera is, so its two long edges are found every frame.
    struct Tube {
        var part: Int, center: V3, axis: V3, radius: Float, half: Float, width: Float, tone: Float, early: Float
    }

    var part = 0
    var finish = Finish.satin
    var width: Float = 1
    var tone: Float = 1
    /// Below zero, this piece is inked before the drawing itself. The shader works out the order of everything else.
    var early: Float = 0

    // MARK: Primitives

    @discardableResult
    private mutating func vertex(_ p: V3, _ n: V3, _ uv: V2) -> UInt32 {
        vertices.append(StageVertex(position: .init(p, finish.rawValue), normal: .init(n, Float(part)),
                                    uv: .init(uv.x, uv.y, early, 0)))
        return UInt32(vertices.count - 1)
    }

    mutating func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, uv: (V2, V2, V2, V2) = (V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1))) {
        let n = simd_normalize(simd_cross(b - a, d - a))
        let i = [vertex(a, n, uv.0), vertex(b, n, uv.1), vertex(c, n, uv.2), vertex(d, n, uv.3)]
        indices += [i[0], i[1], i[2], i[0], i[2], i[3]]
    }

    mutating func line(_ a: V3, _ b: V3, tone t: Float? = nil, width w: Float? = nil, from s: Float = 0) {
        lines.append(StageLine(a: .init(a, s), b: .init(b, s + simd_distance(a, b)),
                               info: .init(Float(part), w ?? width, t ?? tone, early)))
    }

    mutating func path(_ points: [V3], closed: Bool = false, tone t: Float? = nil, width w: Float? = nil) {
        var s: Float = 0
        let all = closed ? points + [points[0]] : points
        for (a, b) in zip(all, all.dropFirst()) {
            line(a, b, tone: t, width: w, from: s)
            s += simd_distance(a, b)
        }
    }

    /// One stretch of an energy path. Its two ends can ride on different layers, so it stretches when the stack opens.
    /// Both part numbers share `info.x`, 256 apart.
    mutating func flow(_ a: V3, _ partA: Int, _ s: Float, _ b: V3, _ partB: Int, _ e: Float, channel: Int, width w: Float) {
        flows.append(StageLine(a: .init(a, s), b: .init(b, e),
                               info: .init(Float(partA + partB * 256), w, Float(channel), early)))
    }

    // MARK: Solids

    /// `base` is the centre of the underside.
    mutating func box(_ base: V3, _ size: V3, solid: Bool = true, edges: Bool = true) {
        let h = size / 2, c = base + V3(0, h.y, 0)
        func p(_ x: Float, _ y: Float, _ z: Float) -> V3 { c + V3(x * h.x, y * h.y, z * h.z) }
        if solid {
            quad(p(-1, 1, 1), p(1, 1, 1), p(1, 1, -1), p(-1, 1, -1))
            quad(p(-1, -1, 1), p(1, -1, 1), p(1, 1, 1), p(-1, 1, 1))
            quad(p(1, -1, 1), p(1, -1, -1), p(1, 1, -1), p(1, 1, 1))
            quad(p(1, -1, -1), p(-1, -1, -1), p(-1, 1, -1), p(1, 1, -1))
            quad(p(-1, -1, -1), p(-1, -1, 1), p(-1, 1, 1), p(-1, 1, -1))
            quad(p(-1, -1, -1), p(1, -1, -1), p(1, -1, 1), p(-1, -1, 1))
        }
        guard edges else { return }
        path([p(-1, 1, 1), p(1, 1, 1), p(1, 1, -1), p(-1, 1, -1)], closed: true)
        path([p(-1, -1, 1), p(1, -1, 1), p(1, -1, -1), p(-1, -1, -1)], closed: true, tone: tone * 0.7)
        for (x, z) in [(-1, 1), (1, 1), (1, -1), (-1, -1)] as [(Float, Float)] { line(p(x, -1, z), p(x, 1, z)) }
    }

    /// Outline of a rounded rectangle in the xz plane, counter clockwise seen from above.
    static func rounded(_ w: Float, _ d: Float, _ r: Float, steps: Int = 6) -> [V2] {
        let r = min(r, min(w, d) / 2)
        var out: [V2] = []
        for (k, (sx, sz)) in ([(1, 1), (1, -1), (-1, -1), (-1, 1)] as [(Float, Float)]).enumerated() {
            let c = V2(sx * (w / 2 - r), sz * (d / 2 - r))
            for i in 0...steps {
                let a = (.pi / 2) * (1 - Float(k)) - (.pi / 2) * Float(i) / Float(steps)
                out.append(c + r * V2(cos(a), sin(a)))
            }
        }
        return out
    }

    /// A plate with rounded corners. Holes are drawn, not cut, since what lies behind them is dark anyway.
    mutating func slab(_ base: V3, _ w: Float, _ d: Float, _ h: Float, radius: Float, steps: Int = 6, uvSpan: V2? = nil) {
        let ring = Self.rounded(w, d, radius, steps: steps)
        let span = uvSpan ?? V2(w, d)
        func at(_ p: V2, _ y: Float) -> V3 { base + V3(p.x, y, p.y) }
        for (y, up) in [(h, Float(1)), (0, Float(-1))] {
            let first = vertex(base + V3(0, y, 0), V3(0, up, 0), V2(0.5, 0.5))
            let rim = ring.map { vertex(at($0, y), V3(0, up, 0), V2($0.x / span.x + 0.5, $0.y / span.y + 0.5)) }
            for i in rim.indices {
                let j = (i + 1) % rim.count
                indices += up > 0 ? [first, rim[i], rim[j]] : [first, rim[j], rim[i]]
            }
        }
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            guard simd_distance(a, b) > 1e-4 else { continue }
            quad(at(a, 0), at(b, 0), at(b, h), at(a, h))
        }
        path(ring.map { at($0, h) }, closed: true)
        path(ring.map { at($0, 0) }, closed: true, tone: tone * 0.75)
    }

    static func circle(_ c: V3, _ r: Float, u: V3 = V3(1, 0, 0), v: V3 = V3(0, 0, 1), steps: Int = 40) -> [V3] {
        (0..<steps).map { let a = Float($0) / Float(steps) * 2 * .pi; return c + r * (cos(a) * u + sin(a) * v) }
    }

    mutating func ring(_ c: V3, _ r: Float, u: V3 = V3(1, 0, 0), v: V3 = V3(0, 0, 1), steps: Int = 40, tone t: Float? = nil, width w: Float? = nil) {
        path(Self.circle(c, r, u: u, v: v, steps: steps), closed: true, tone: t, width: w)
    }

    /// Round bar centred on `center`. uv.x runs 0…1 along the axis, uv.y around it.
    mutating func cylinder(_ center: V3, axis: V3, radius r: Float, length: Float, steps: Int = 40, caps: Bool = true) {
        let u = abs(axis.y) > 0.9 ? V3(1, 0, 0) : simd_normalize(simd_cross(V3(0, 1, 0), axis)), v = simd_cross(axis, u)
        let a = center - axis * length / 2, b = center + axis * length / 2
        var previous: (UInt32, UInt32)?
        for i in 0...steps {
            let t = Float(i) / Float(steps), n = cos(t * 2 * .pi) * u + sin(t * 2 * .pi) * v
            let pair = (vertex(a + r * n, n, V2(0, t)), vertex(b + r * n, n, V2(1, t)))
            if let q = previous { indices += [q.0, pair.0, pair.1, q.0, pair.1, q.1] }
            previous = pair
        }
        if caps {
            for (c, n, x) in [(a, -axis, Float(0)), (b, axis, Float(1))] {
                let hub = vertex(c, n, V2(x, 0.5))
                let rim = Self.circle(c, r, u: u, v: v, steps: steps).map { vertex($0, n, V2(x, 0)) }
                for i in rim.indices {
                    let j = (i + 1) % rim.count
                    indices += simd_dot(n, axis) > 0 ? [hub, rim[i], rim[j]] : [hub, rim[j], rim[i]]
                }
            }
        }
        ring(a, r, u: u, v: v, steps: steps)
        ring(b, r, u: u, v: v, steps: steps)
        tubes.append(Tube(part: part, center: center, axis: axis, radius: r, half: length / 2, width: width, tone: tone, early: early))
    }

    /// A bent cable: many short bars whose outlines join up.
    mutating func cable(_ points: [V3], radius r: Float, sides: Int = 10) {
        var previous: [UInt32] = []
        for (i, p) in points.enumerated() {
            early = -0.36 * Float(i) / Float(points.count - 1) - 0.002 // light arrives from the far end
            let t = simd_normalize(points[min(i + 1, points.count - 1)] - points[max(i - 1, 0)])
            let u = simd_normalize(simd_cross(abs(t.y) > 0.95 ? V3(1, 0, 0) : V3(0, 1, 0), t)), v = simd_cross(t, u)
            let ring = (0...sides).map { k -> UInt32 in
                let a = Float(k) / Float(sides) * 2 * .pi, n = cos(a) * u + sin(a) * v
                return vertex(p + r * n, n, V2(Float(i) / Float(points.count - 1), Float(k) / Float(sides)))
            }
            if !previous.isEmpty {
                for k in 0..<sides { indices += [previous[k], previous[k + 1], ring[k + 1], previous[k], ring[k + 1], ring[k]] }
                let a = points[i - 1], axis = simd_normalize(p - a)
                tubes.append(Tube(part: part, center: (a + p) / 2, axis: axis, radius: r, half: simd_distance(a, p) / 2, width: width, tone: tone, early: early))
            }
            previous = ring
        }
        early = 0
    }

    /// A rectangle that is only ink, used for openings, footprints and small passives.
    mutating func outline(_ c: V3, u: V3, v: V3, tone t: Float? = nil, width w: Float? = nil) {
        path([c - u - v, c + u - v, c + u + v, c - u + v], closed: true, tone: t, width: w)
    }

    /// Copper laid out the way boards are: straight runs and 45 degree corners between two points on the same plane.
    static func trace(_ a: V2, _ b: V2, y: Float, startAlongX: Bool = true) -> [V3] {
        let d = b - a, m = min(abs(d.x), abs(d.y))
        let diag = V2(d.x < 0 ? -m : m, d.y < 0 ? -m : m)
        let straight = abs(d.x) > abs(d.y) ? V2(d.x - diag.x, 0) : V2(0, d.y - diag.y)
        let first = startAlongX == (abs(d.x) > abs(d.y)) ? straight * 0.5 : straight * 0.35
        let p1 = a + first, p2 = p1 + diag
        return [a, p1, p2, b].map { V3($0.x, y, $0.y) }
    }

    /// Parallel traces between two footprints.
    mutating func bus(from a: V2, to b: V2, count: Int, pitch: Float, across: V2, y: Float, tone t: Float = 0.22, width w: Float = 0.5) {
        for i in 0..<count {
            let o = across * pitch * (Float(i) - Float(count - 1) / 2)
            path(Self.trace(a + o, b + o, y: y), tone: t, width: w)
        }
    }
}
