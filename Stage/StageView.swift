#if os(iOS)
@preconcurrency import Metal
import os
import QuartzCore
import SwiftUI
import UIKit

/// The one persistent drawing behind every screen. It draws on its own thread, so layout work never makes it stutter,
/// and everything that wants to change it is handed over with `perform`.
final class Stage: NSObject, @unchecked Sendable {
    static let shared = Stage()

    /// How well it is doing, for the developer view and for measuring on a real phone.
    struct Pace: Sendable { var gpu = 0.0, rate = 0.0, worst = 0.0, turning = 0.0, turns = 0, over = 0, dropped = 0, frames = 0, shown = 0.0 }

    let layer = CAMetalLayer()
    private var loop: CFRunLoop!
    private var link: CADisplayLink!
    private var scene: StageScene!
    private var renderer: StageRenderer!
    private var last: CFTimeInterval = 0, moved: CFTimeInterval = 0, checked: CFTimeInterval = 0
    private var saving = false, warm = false, quick = 0, wasAway = false
    private var pending: MTLCommandBuffer?
    private let gate = DispatchSemaphore(value: 2)      // two pictures in the making, one on the glass
    private let timing = OSAllocatedUnfairLock(initialState: Pace())

    private override init() {
        super.init()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.pixelFormat = .rgba16Float
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        layer.wantsExtendedDynamicRangeContent = true
        layer.isOpaque = true
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            loop = CFRunLoopGetCurrent()
            started.signal()
            do {
                let twin = Twin()
                scene = StageScene(twin: twin)
                renderer = try StageRenderer(device: layer.device!, library: layer.device!.makeDefaultLibrary()!, output: layer.pixelFormat, twin: twin)
                scene.settle()
                link = CADisplayLink(target: self, selector: #selector(tick))
                link.isPaused = true
                link.add(to: .current, forMode: .default)
            } catch { NSLog("The drawing could not start. \(error)") }
            while true { RunLoop.current.run(mode: .default, before: .distantFuture) }
        }
        thread.name = "stage"
        thread.qualityOfService = .userInteractive
        thread.stackSize = 2 << 20
        thread.start()
        started.wait()
    }

    /// Runs on the drawing's thread, in order, before the next picture.
    func perform(_ work: @escaping @Sendable (StageScene) -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in if let scene { work(scene) } }
        CFRunLoopWakeUp(loop)
    }

    /// The picture stops completely when nobody can see it. Stopping waits until the last one was handed over,
    /// because the system does not allow drawing from the background.
    func run(_ on: Bool, saving: Bool = false) {
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            self.saving = saving
            last = 0; wasAway = false
            link?.isPaused = !on
            if !on { pending?.waitUntilScheduled(); pending = nil }
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        if !on { _ = done.wait(timeout: .now() + 0.2) }
    }

    var pace: Pace { timing.withLock { $0 } }
    func resetPace() { timing.withLock { $0 = Pace() } }

    @objc private func tick(_ link: CADisplayLink) {
        // When the graphics chip is behind, this picture is skipped and the next one catches up on time.
        guard gate.wait(timeout: .now()) == .success else { timing.withLock { $0.dropped += 1 }; return }
        let now = link.targetTimestamp
        scene.advance(last == 0 ? 1 / 120 : Float(now - last))
        last = now
        // Full rate while something is moving, a calmer one while only light is travelling, half of it when the phone is hot or saving power.
        if now - checked > 2 { checked = now; let p = ProcessInfo.processInfo; warm = p.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue || p.isLowPowerModeEnabled }
        let busy = scene.busy, away = scene.away, slow = saving || warm
        quick = busy && !slow ? quick + 1 : 0
        if busy { moved = now }
        let range: CAFrameRateRange = slow || away ? .init(minimum: 20, maximum: 30, preferred: 30)
            : busy ? .init(minimum: 80, maximum: 120, preferred: 120)
            : now - moved < 40 ? .init(minimum: 40, maximum: 60, preferred: 60) : .init(minimum: 24, maximum: 40, preferred: 40)
        if link.preferredFrameRateRange != range { link.preferredFrameRateRange = range }
        defer { wasAway = away }
        if away, wasAway { gate.signal(); return } // the last picture stays on the glass
        guard let drawable = layer.nextDrawable() else { gate.signal(); return }
        renderer.draw(scene.frame(), to: drawable.texture) { commands in
            commands.present(drawable) // as soon as it is ready. A fixed time and fewer pixels were both tried on the real iPhone and neither was reliably better
            commands.addCompletedHandler { [gate, timing, fast = quick > 12] c in
                gate.signal()
                let took = (c.gpuEndTime - c.gpuStartTime) * 1000
                timing.withLock { $0.frames += 1; $0.gpu += (took - $0.gpu) * ($0.frames < 20 ? 0.5 : 0.05); if fast { $0.turns += 1; $0.turning += (took - $0.turning) / Double($0.turns) } }
            }
            #if !targetEnvironment(simulator)
            drawable.addPresentedHandler { [timing, fast = quick > 12] d in // the display needs a moment to reach its full rate
                let at = d.presentedTime
                timing.withLock { t in
                    if at == 0 { t.dropped += 1; return }
                    let gap = at - t.shown
                    if t.shown > 0, gap < 0.5 { t.rate += (1 / max(gap, 0.004) - t.rate) * 0.05; if fast, t.frames > 60 { t.worst = max(t.worst, gap * 1000); if gap > 0.0125 { t.over += 1 } } }
                    t.shown = at
                }
            }
            #endif
            pending = commands
        }
    }
}

struct StageView: UIViewRepresentable {
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {}

    final class Surface: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            layer.addSublayer(Stage.shared.layer)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, let screen = window?.screen else { return }
            let metal = Stage.shared.layer, scale = screen.nativeScale
            CATransaction.begin(); CATransaction.setDisableActions(true)
            metal.frame = bounds
            metal.contentsScale = scale
            metal.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
            CATransaction.commit()
            let size = V2(Float(bounds.width), Float(bounds.height)), pixels = Float(scale)
            Stage.shared.perform { $0.size = size; $0.pixels = pixels }
        }
        private var light: Timer?
        override func didMoveToWindow() {
            super.didMoveToWindow(); setNeedsLayout()
            light?.invalidate(); light = nil
            guard window != nil else { return }
            // How much brighter than white the screen can go right now. It changes slowly, with the room and the battery.
            light = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.measureLight() } }
            measureLight()
        }
        private var room: Float = 0
        private func measureLight() {
            guard let screen = window?.screen else { return }
            let now: Float = traitCollection.hdrHeadroomUsageLimit == .active ? 1 : Float(screen.currentEDRHeadroom)
            guard abs(now - room) > 0.01 else { return }
            room = now
            Stage.shared.perform { $0.headroom = now }
        }
    }
}

extension UIColor {
    /// As good as clear. Where a page has no colour at all, iOS cannot tell that it is dark and its glass bars turn light for a moment.
    static let dusk = UIColor(white: 0, alpha: 0.01)
}

/// Fingers on the drawing. It lives inside scroll views, so it only takes the gestures that are meant for the drawing.
struct StageTouch: UIViewRepresentable {
    /// `free` turns the drawing in any direction, `sideways` leaves vertical movement to the page.
    enum Mode { case free, sideways, none }
    var mode = Mode.sideways
    var tapped: (Piece?, CGPoint) -> Void = { _, _ in }
    var held: ((Piece?, CGPoint) -> Void)?
    /// True from the first movement of the drawing, false when the finger leaves it.
    var turning: ((Bool) -> Void)?
    /// Takes a horizontal drag away from the camera, in points since the last call. Used to run along the header.
    var slid: ((CGFloat, UIGestureRecognizer.State) -> Void)?
    /// Heights on the 440 by 956 drawing board where a drag has to begin to be taken away. Anywhere else it still turns the drawing.
    var rail: ClosedRange<CGFloat> = -.infinity ... .infinity
    /// Follows a finger that rested for a moment, nil once it leaves.
    var cut: ((CGPoint?) -> Void)?

    func makeUIView(context: Context) -> Pad { let p = Pad(); p.owner = self; return p }
    func updateUIView(_ view: Pad, context: Context) { view.owner = self }

    final class Pad: UIView, UIGestureRecognizerDelegate {
        var owner: StageTouch! { didSet { pan.isEnabled = owner.mode != .none; pinch.isEnabled = owner.mode != .none && (owner.slid == nil || owner.rail.lowerBound > 0); hold.isEnabled = owner.held != nil || owner.cut != nil; hold.minimumPressDuration = owner.cut == nil ? 0.45 : 0.22 } }
        private let pan = UIPanGestureRecognizer(), pinch = UIPinchGestureRecognizer(), hold = UILongPressGestureRecognizer()
        private let tap = UITapGestureRecognizer(), twice = UITapGestureRecognizer()
        private let tick = UISelectionFeedbackGenerator()
        private var sliding = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isAccessibilityElement = false
            pan.addTarget(self, action: #selector(panned)); pan.delegate = self; pan.maximumNumberOfTouches = 2
            pinch.addTarget(self, action: #selector(pinched)); pinch.delegate = self
            twice.addTarget(self, action: #selector(doubled)); twice.numberOfTapsRequired = 2
            tap.addTarget(self, action: #selector(touched)); tap.require(toFail: twice)
            hold.addTarget(self, action: #selector(heldDown)); hold.minimumPressDuration = 0.45
            [pan, pinch, twice, tap, hold].forEach(addGestureRecognizer)
        }
        required init?(coder: NSCoder) { fatalError() }

        /// The page only scrolls once this pad has decided the movement is not for the drawing.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var up = superview
            while let v = up { if let s = v as? UIScrollView { s.panGestureRecognizer.require(toFail: pan); s.backgroundColor = .dusk }; up = v.superview }
        }
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan else { return true }
            if owner.mode == .free { return true }
            let v = pan.velocity(in: self)
            return abs(v.x) > abs(v.y) * 1.2
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            (g === pan && other === pinch) || (g === pinch && other === pan)
        }

        @objc private func panned() {
            let d = pan.translation(in: self), v = pan.velocity(in: self)
            pan.setTranslation(.zero, in: self)
            if pan.state == .began, let window { sliding = owner.slid != nil && owner.rail.contains((pan.location(in: self).y + window.safeAreaInsets.top) * 956 / window.bounds.height) }
            if sliding { owner.slid?(d.x, pan.state); return }
            let flat: Float = owner.mode == .free ? 1 : 0.25
            switch pan.state {
            case .began, .changed: Stage.shared.perform { $0.drag(V2(Float(d.x), Float(d.y) * flat)) }
            default: Stage.shared.perform { $0.release(V2(Float(v.x), Float(v.y) * flat)) }
            }
            if pan.state != .changed { owner.turning?(pan.state == .began) }
        }
        @objc private func pinched() {
            let f = Float(pinch.scale); pinch.scale = 1
            Stage.shared.perform { $0.pinch(f) }
            if pinch.state != .changed { owner.turning?(pinch.state == .began) }
        }
        @objc private func doubled() { tick.selectionChanged(); Stage.shared.perform { $0.recenter() } }
        @objc private func touched() { pick(tap) { [weak self] in self?.owner.tapped($0, $1) } }
        @objc private func heldDown() {
            if let cut = owner.cut { cut(hold.state == .began || hold.state == .changed ? hold.location(in: nil) : nil); return }
            if hold.state == .began { pick(hold) { [weak self] in self?.owner.held?($0, $1) } }
        }

        private func pick(_ g: UIGestureRecognizer, _ then: @escaping @MainActor (Piece?, CGPoint) -> Void) {
            let p = g.location(in: nil), at = V2(Float(p.x), Float(p.y))
            Stage.shared.perform { scene in
                let piece = scene.pick(at)
                Task { @MainActor in then(piece, p) }
            }
        }
    }
}
#endif
