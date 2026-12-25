import SwiftUI

extension Color { static let paper = Color.night }

/// Settings that change how the app feels, read by everything that moves.
@MainActor @Observable final class Taste {
    static let shared = Taste()
    var haptics = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true { didSet { UserDefaults.standard.set(haptics, forKey: "haptics") } }
    var developer = UserDefaults.standard.bool(forKey: "developer") { didSet { UserDefaults.standard.set(developer, forKey: "developer") } }
    var saving = UserDefaults.standard.bool(forKey: "saving") { didSet { UserDefaults.standard.set(saving, forKey: "saving") } }
    /// The one number that stays at the bottom of every screen.
    var pinned = Metric(rawValue: UserDefaults.standard.string(forKey: "pinned") ?? "") { didSet { UserDefaults.standard.set(pinned?.rawValue, forKey: "pinned") } }
}

extension EnvironmentValues {
    @Entry var board = CGSize(width: 440, height: 956)  // the whole screen
}

extension Shot {
    static func fit(_ board: CGSize) -> CGFloat { min(board.width / 440, board.height / 956) }
    /// Where a point of the 440 by 956 drawing board lands on this screen.
    func spot(_ p: V2, _ board: CGSize) -> CGPoint {
        let k = Self.fit(board), x = CGFloat(place.x), y = CGFloat(place.y)
        return CGPoint(x: x * board.width + (CGFloat(p.x) - x * 440) * k, y: y * board.height + (CGFloat(p.y) - y * 956) * k)
    }
}

/// A scrolling screen under the drawing. The drawing is printed on the page, so it leaves with it.
struct Page<Content: View>: View {
    var clear: CGFloat                      // how much of a 956 point tall screen belongs to the drawing
    var touch = StageTouch()
    @ViewBuilder var content: Content
    @Environment(Pi.self) private var pi
    @State private var offset: CGFloat = 0
    @State private var position = ScrollPosition()
    @State private var shown = false
    @State private var id = UUID()
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        GeometryReader { g in
            let board = CGSize(width: g.size.width, height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom), fit = Shot.fit(board)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    touch.frame(height: max(60, clear * fit - g.safeAreaInsets.top)).accessibilityHidden(true)
                    content.environment(\.board, board).environment(\.old, pi.link != .live).padding(.horizontal, 20).opacity(shown ? 1 : 0).offset(y: shown || calm ? 0 : 8)
                }
                .padding(.bottom, 28)
            }
            .scrollPosition($position)
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .refreshable { await pi.refresh() }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                offset = y
                let me = id; Stage.shared.perform { $0.scrolled(Float(y), by: me) }
            }
            .overlay(alignment: .top) { EdgeFade(height: g.safeAreaInsets.top + 34, past: offset - clear * fit + g.safeAreaInsets.top + 40) }
            .overlay(alignment: .bottom) { EdgeFade(height: g.safeAreaInsets.bottom + 34, up: true).offset(y: g.safeAreaInsets.bottom) }
        }
        .onDisappear { shown = false }
        .onAppear {
            withAnimation(.smooth(duration: 0.35).delay(0.22)) { shown = true }
            let y = Float(offset), me = id; Stage.shared.perform { $0.scrolled(y, by: me, turning: true) }
            #if DEBUG
            let to = UserDefaults.standard.double(forKey: "scroll")
            if to > 0 { Task { try? await Task.sleep(for: .seconds(0.8)); position.scrollTo(y: to) } }
            #endif
        }
        .background(ClearBackdrop())
    }
}

/// Words fade out before they reach the clock above and the bars below, so both stay readable.
private struct EdgeFade: View {
    var height: CGFloat, past: CGFloat = 40, up = false
    var body: some View {
        LinearGradient(stops: [Gradient.Stop(color: .paper, location: 0.55), Gradient.Stop(color: .paper.opacity(0.9), location: 0.68), Gradient.Stop(color: .paper.opacity(0), location: 1)], startPoint: up ? .bottom : .top, endPoint: up ? .top : .bottom)
            .frame(height: height).ignoresSafeArea(edges: up ? [] : .all).allowsHitTesting(false).accessibilityHidden(true)
            .opacity(min(1, max(0, past / 40)))
    }
}

/// The tab controller paints its own background over the drawing. This finds those views and makes them clear.
struct ClearBackdrop: UIViewRepresentable {
    final class Finder: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); clear(); DispatchQueue.main.async { [weak self] in self?.clear() } }
        override func layoutSubviews() { super.layoutSubviews(); clear() }
        private func clear() {
            var up = superview
            while let v = up, !(v is UIWindow) { if v.backgroundColor != nil, v.backgroundColor != .dusk { v.backgroundColor = .dusk }; up = v.superview }
        }
    }
    func makeUIView(context: Context) -> Finder { let f = Finder(); f.isUserInteractionEnabled = false; return f }
    func updateUIView(_ v: Finder, context: Context) { v.setNeedsLayout() }
}

/// A part of a page. A hairline with a short heavier start, the way a drawing marks where a dimension begins.
struct Chapter<Content: View, Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.hair).frame(height: 1 / 3)
                Rectangle().fill(Color.ink2).frame(width: 22, height: 1)
            }
            .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.weight(.semibold)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                trailing
            }
            content
        }
        .padding(.top, 30)
    }
}
extension Chapter where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) { self.init(title: title, trailing: { EmptyView() }, content: content) }
}

extension DynamicTypeSize {
    /// Side by side, or one above the other when the letters are very large.
    var row: AnyLayout { isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6)) }
}

/// One reading. Tapping it explains it in a sentence, and shows where it came from when that is wanted.
struct Reading: View {
    var metric: Metric
    var opened: (Metric) -> Void
    @Environment(Pi.self) private var pi
    @Environment(\.old) private var old
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let s = pi.snapshot, side = !type.isAccessibilitySize
        Button { opened(metric) } label: {
            type.row {
                Text(metric.title).foregroundStyle(Color.ink2)
                if side { Spacer(minLength: 8) }
                Text(s.flatMap(metric.text) ?? "No reading").font(.value).foregroundStyle(s.flatMap(metric.text) == nil ? Color.ink3 : old ? .ink2 : .ink).contentTransition(.numericText())
                if side { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.ink3).accessibilityHidden(true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 1 / 3) }
        .accessibilityHint("Shows its timeline")
    }
}

/// A plain line of label and value for things without a timeline.
struct Line: View {
    var label: String, value: String?, note: String?
    @Environment(\.old) private var old
    @Environment(\.dynamicTypeSize) private var type
    init(_ label: String, _ value: String?, note: String? = nil) { self.label = label; self.value = value; self.note = note }
    var body: some View {
        let side = !type.isAccessibilitySize
        VStack(alignment: .leading, spacing: 3) {
            type.row {
                Text(label).foregroundStyle(Color.ink2)
                if side { Spacer(minLength: 12) }
                Text(value ?? "No reading").font(.value).foregroundStyle(value == nil ? Color.ink3 : old ? .ink2 : .ink).multilineTextAlignment(side ? .trailing : .leading).contentTransition(.numericText())
            }
            if let note { Text(note).font(.footnote).foregroundStyle(Color.ink3) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 1 / 3) }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// A finger needs about 44 points. What is drawn may be smaller, what reacts may not.
    func reach(_ extra: CGFloat = 10) -> some View { padding(extra).contentShape(.rect).padding(-extra) }
}
