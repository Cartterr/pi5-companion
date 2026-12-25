import SwiftUI

/// The board over its four cells, in the projection of the app and of its icon. The cells are filled to exactly what the gauge said.
struct Stack: View {
    var level: Double?                      // 0…1, nil draws empty glass
    var tint: Color
    var board = true
    /// On a tinted or clear Home Screen only the opacity counts, so energy has to be the brightest thing there.
    var plain = false

    var body: some View {
        Canvas { c, size in
            let s = min(size.width / 152, size.height / (board ? 148 : 112)), mid = CGPoint(x: size.width / 2, y: size.height * (board ? 0.44 : 0.29))
            func at(_ x: Double, _ y: Double, _ z: Double) -> CGPoint { .init(x: mid.x + (x - z) * 0.866 * s, y: mid.y + (x + z) * 0.5 * s - y * s) }
            let hair = StrokeStyle(lineWidth: max(0.75, 0.62 * s), lineCap: .round, lineJoin: .round), ink = Color.ink

            /// Takes away what lies behind a shape, so a line never shows through a part in front of it.
            func hide(_ p: Path) { var b = c; b.blendMode = .destinationOut; b.fill(p, with: .color(.black)) }
            func round(_ x: Double, _ y: Double, _ z: Double, _ r: Double) -> CGAffineTransform { let p = at(x, y, z); return .init(translationX: p.x, y: p.y).rotated(by: .pi / 6).scaledBy(x: r * 0.7071 * s, y: r * 1.2247 * s) }
            func tube(_ z: Double, _ from: Double, _ to: Double, _ r: Double) -> Path {
                Path { p in
                    p.addArc(center: .zero, radius: 1, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false, transform: round(to, -27, z, r))
                    p.addArc(center: .zero, radius: 1, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false, transform: round(from, -27, z, r))
                    p.closeSubpath()
                }
            }
            func disc(_ x: Double, _ z: Double, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)).applying(round(x, -27, z, r)) }

            for z in [-31.5, -10.5, 10.5, 31.5] {
                let body = tube(z, -36, 36, 9.2)
                hide(body)
                c.fill(body, with: .color(ink.opacity(0.07)))
                if let level, level > 0 {
                    let end = -36 + 72 * min(1, max(0.012, level)), fill = tube(z, -36, end, 9.2)
                    let mid = at(0, -27, z), across = CGVector(dx: 5.6 * s, dy: -9.8 * s)      // square to the axis, so the light goes around the cell
                    c.fill(fill, with: .linearGradient(Gradient(colors: [tint, tint, plain ? tint.opacity(0.4) : tint.mix(with: .black, by: 0.42)]), startPoint: .init(x: mid.x + across.dx, y: mid.y + across.dy), endPoint: .init(x: mid.x - across.dx, y: mid.y - across.dy)))
                    if level < 0.97 { c.fill(disc(end, z, 9.2), with: .color(plain ? tint.opacity(0.55) : tint.mix(with: .white, by: 0.28))) }
                }
                c.stroke(body, with: .color(ink.opacity(0.85)), style: hair)
                c.stroke(disc(36, z, 9.2), with: .color(ink.opacity(0.85)), style: hair)
                c.stroke(disc(36, z, 3.4), with: .color(ink.opacity(0.6)), style: hair)
            }
            guard board else { return }

            func plate(_ x: Double, _ y: Double, _ z: Double, _ w: Double, _ d: Double, _ r: Double) -> Path {
                Path { p in
                    let a = x - w / 2, b = x + w / 2, e = z - d / 2, f = z + d / 2
                    p.move(to: at(a + r, y, e)); p.addLine(to: at(b - r, y, e)); p.addQuadCurve(to: at(b, y, e + r), control: at(b, y, e)); p.addLine(to: at(b, y, f - r)); p.addQuadCurve(to: at(b - r, y, f), control: at(b, y, f))
                    p.addLine(to: at(a + r, y, f)); p.addQuadCurve(to: at(a, y, f - r), control: at(a, y, f)); p.addLine(to: at(a, y, e + r)); p.addQuadCurve(to: at(a + r, y, e), control: at(a, y, e)); p.closeSubpath()
                }
            }
            func block(_ x: Double, _ y: Double, _ z: Double, _ w: Double, _ d: Double, _ h: Double) {
                let a = x - w / 2, b = x + w / 2, e = z - d / 2, f = z + d / 2
                func face(_ q: [CGPoint]) -> Path { Path { $0.addLines(q); $0.closeSubpath() } }
                hide(face([at(a, y, e), at(b, y, e), at(b, y - h, e), at(b, y - h, f), at(a, y - h, f), at(a, y, f)]))
                for (p, o) in [(face([at(a, y, e), at(b, y, e), at(b, y, f), at(a, y, f)]), 0.16), (face([at(b, y, e), at(b, y, f), at(b, y - h, f), at(b, y - h, e)]), 0.05), (face([at(a, y, f), at(b, y, f), at(b, y - h, f), at(a, y - h, f)]), 0.09)] {
                    c.fill(p, with: .color(ink.opacity(o))); c.stroke(p, with: .color(ink.opacity(0.8)), style: hair)
                }
            }
            let top = plate(0, 17, 0, 88, 66, 7), under = plate(0, 13.6, 0, 88, 66, 7)
            hide(top); hide(under); hide(Path { $0.addLines([at(-44, 17, 26), at(-37, 17, 33), at(37, 17, 33), at(44, 17, 26), at(44, 13.6, 26), at(37, 13.6, 33), at(-37, 13.6, 33), at(-44, 13.6, 26)]) })
            c.stroke(under, with: .color(ink.opacity(0.35)), style: hair)
            hide(top)
            c.fill(top, with: .color(ink.opacity(0.10))); c.stroke(top, with: .color(ink), style: hair)
            for i in 0..<10 { let p = at(-34 + Double(i) * 6.1, 17, -26.8); c.fill(Path(ellipseIn: CGRect(x: p.x - 0.8 * s, y: p.y - 0.6 * s, width: 1.6 * s, height: 1.2 * s)), with: .color(ink.opacity(0.8))) }
            block(-9, 21, 3, 27, 27, 4)
            block(34.5, 29, -18.5, 17, 14.5, 12); block(34.5, 29, -0.5, 17, 14.5, 12); block(34.5, 26.5, 18.5, 17, 16, 9.5)
        }
        .accessibilityHidden(true)
    }
}
