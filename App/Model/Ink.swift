import SwiftUI

// What the app and its widgets draw with.

// Ink is neutral. Colour only ever means energy or a warning.
extension Color {
    static let ink = Color(.displayP3, red: 0.93, green: 0.95, blue: 0.98)
    static let ink2 = tone(0.70, 0.92), ink3 = tone(0.50, 0.82), hair = tone(0.15, 0.45)
    /// Ink at a strength, and the strength for Increase Contrast. 0.50 is 4.6 to 1 on every ground here.
    private static func tone(_ a: CGFloat, _ strong: CGFloat) -> Color { Color(uiColor: UIColor { UIColor(displayP3Red: 0.93, green: 0.95, blue: 0.98, alpha: $0.accessibilityContrast == .high ? strong : a) }) }
    static let mint = Color(.displayP3, red: 0.50, green: 0.92, blue: 0.78)
    static let cell = Color(.displayP3, red: 0.52, green: 0.75, blue: 1.0)
    static let amber = Color(.displayP3, red: 1.0, green: 0.71, blue: 0.42)
    static let coral = Color(.displayP3, red: 1.0, green: 0.46, blue: 0.38)
    /// The ground of everything, for places without the app's own colours.
    static let night = Color(.displayP3, red: 0.047, green: 0.055, blue: 0.070)
}

extension Snapshot.Power {
    /// Mint from the wall, blue from the cells, amber when the cells are nearly empty, grey when nobody knows.
    var tint: Color { Self.tint(external, socPct) }
    static func tint(_ external: Bool?, _ soc: Double?) -> Color {
        switch external {
        case true?: .mint
        case false?: (soc ?? 100) < 12 ? .amber : .cell
        case nil: .ink3
        }
    }
}

extension Font {
    static let note = Font.system(.caption, design: .monospaced)
    static let value = Font.system(.body, weight: .medium).monospacedDigit()
    static func numeral(_ size: CGFloat, _ weight: Font.Weight = .light) -> Font { .system(size: size, weight: weight).monospacedDigit() }
}

extension EnvironmentValues { @Entry var old = false }        // the numbers here are not from now

/// A scale made of ticks. Every tick up to the value stands taller and brighter, parts can have their own colour.
struct Ticks: View, Animatable {
    var value: Double                       // 0…1
    var second: Double = 0                  // a dimmer amount after the first, like cached memory
    var color = Color.ink
    var count = 48
    var marks: [Double] = []                // limits worth seeing
    @Environment(\.old) private var old
    nonisolated var animatableData: AnimatablePair<Double, Double> { get { .init(value, second) } set { value = newValue.first; second = newValue.second } }

    var body: some View {
        Canvas { c, size in
            let step = size.width / Double(count - 1)
            for i in 0..<count {
                let u = Double(i) / Double(count - 1), x = Double(i) * step
                let on = value - u + 0.5 / Double(count), dim = value + second - u + 0.5 / Double(count)
                let lit = min(1, max(0, on * Double(count))), half = min(1, max(0, dim * Double(count)))
                let h = size.height * (0.42 + 0.58 * lit)
                let r = CGRect(x: x - 0.75, y: (size.height - h) / 2, width: 1.5, height: h)
                c.fill(Path(roundedRect: r, cornerRadius: 0.75), with: .color(color.opacity(0.16 + 0.30 * half * (1 - lit) + 0.84 * lit)))
            }
            for m in marks {
                var p = Path(); let x = m * size.width
                p.move(to: .init(x: x - 3, y: -1)); p.addLine(to: .init(x: x + 3, y: -1)); p.addLine(to: .init(x: x, y: 3)); p.closeSubpath()
                c.fill(p, with: .color(.amber))
            }
        }
        .frame(height: 16)
        .opacity(old ? 0.6 : 1)
        .accessibilityHidden(true)
    }
}
