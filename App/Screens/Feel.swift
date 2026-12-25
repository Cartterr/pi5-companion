import CoreHaptics
import UIKit

/// The app's touch. Each pattern belongs to one thing that really happened.
@MainActor enum Feel {
    private static var engine: CHHapticEngine?
    private static var pull: CHHapticAdvancedPatternPlayer?

    private static func play(_ events: [CHHapticEvent], _ curves: [CHHapticParameterCurve] = []) {
        guard Taste.shared.haptics, CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            if engine == nil {
                engine = try CHHapticEngine()
                engine?.playsHapticsOnly = true
                engine?.isAutoShutdownEnabled = true
                engine?.resetHandler = { Task { @MainActor in engine = nil } }
            }
            try engine?.start()
            try engine?.makePlayer(with: CHHapticPattern(events: events, parameterCurves: curves)).start(atTime: 0)
        } catch { engine = nil }
    }
    private static func tap(_ t: Double, _ strength: Float, _ sharp: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [.init(parameterID: .hapticIntensity, value: strength), .init(parameterID: .hapticSharpness, value: sharp)], relativeTime: t)
    }
    private static func hum(_ t: Double, _ length: Double, _ strength: Float, _ sharp: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous, parameters: [.init(parameterID: .hapticIntensity, value: strength), .init(parameterID: .hapticSharpness, value: sharp)], relativeTime: t, duration: length)
    }

    /// One sample or one pin passed under the finger.
    static func tick(_ strength: Float = 0.45) { play([tap(0, strength, 0.75)]) }
    /// The edge of a gap or a milestone.
    static func edge() { play([tap(0, 0.8, 0.3)]) }
    /// The drawing is complete, the Pi has answered.
    static func arrive() { play([hum(0, 0.32, 0.25, 0.1), tap(0.34, 0.7, 0.35)], [ramp(0, 0.32, 0.1, 1)]) }
    /// The plug goes in with a click and a rising hum, or comes out with a dull thud.
    static func plug(_ on: Bool) {
        on ? play([tap(0, 1, 0.55), tap(0.07, 0.6, 0.8), hum(0.12, 0.55, 0.5, 0.25)], [ramp(0.12, 0.55, 0.2, 1)])
           : play([tap(0, 0.9, 0.15), hum(0.03, 0.45, 0.45, 0.05)], [ramp(0.03, 0.45, 1, 0)])
    }
    /// Rings running out, for Identify.
    static func ripple() { play([tap(0, 1, 0.4), tap(0.16, 0.6, 0.35), tap(0.36, 0.38, 0.3), tap(0.62, 0.22, 0.25)]) }
    static func refuse() { play([tap(0, 0.7, 0.2), tap(0.12, 0.7, 0.2)]) }
    static func done() { play([tap(0, 0.5, 0.6), tap(0.1, 0.9, 0.5)]) }

    private static func ramp(_ t: Double, _ length: Double, _ a: Float, _ b: Float) -> CHHapticParameterCurve {
        .init(parameterID: .hapticIntensityControl, controlPoints: [.init(relativeTime: 0, value: a), .init(relativeTime: length, value: b)], relativeTime: t)
    }
}
