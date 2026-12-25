import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct PiWidgets: WidgetBundle {
    var body: some Widget { ChargeWidget(); ChargeLive(); FindControl() }
}

// MARK: Home Screen and Lock Screen

struct Moment: TimelineEntry {
    var date: Date, peek: Peek? = nil, history: History? = nil, trouble: String? = nil
    var stranger: Bool { trouble?.hasPrefix("Open") == true }
    var old: Bool { peek.map { date.timeIntervalSince($0.readAt) > 45 * 60 } ?? false }
}

/// Every reading is one the widget asked the Pi for itself. When the Pi does not answer the last one stays, with its time.
struct Reader: TimelineProvider {
    private static var store: UserDefaults { .standard }

    func placeholder(in context: Context) -> Moment { Moment(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (Moment) -> Void) {
        let chart = context.family == .systemMedium
        Task { completion(await now(chart: chart)) }
    }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Moment>) -> Void) {
        let chart = context.family == .systemMedium
        Task {
            let m = await now(chart: chart)
            var later = m
            later.date = max(m.date, (m.peek?.readAt ?? m.date) + 45 * 60 + 1)
            completion(Timeline(entries: later.date > m.date ? [m, later] : [m], policy: .after(m.date + (m.trouble == nil ? 15 : 8) * 60)))
        }
    }

    private func now(chart: Bool) async -> Moment {
        do {
            let (api, s, skew) = try await Wireless.read()
            let peek = Peek(s, skew: skew), to = Date.now.timeIntervalSince1970 + skew
            var history: History? = chart ? try? await api.get("/v1/history", query: ["from": String(Int(to - 6 * 3600)), "to": String(Int(to)), "points": "160", "fields": "socPct,external"]) : nil
            if history?.whole == false { history = nil }
            Self.store.set(try? JSONEncoder().encode(peek), forKey: "peek")
            return Moment(date: .now, peek: peek, history: history)
        } catch Trouble.notPaired {
            Self.store.removeObject(forKey: "peek")
            #if DEBUG
            if let m = Example.moment { return m }
            #endif
            return Moment(date: .now, trouble: "Open the app to pair")
        } catch Trouble.stranger(let drive) { // the last number belongs to the same cells, but it says nothing about now
            let last = Self.store.data(forKey: "peek").flatMap { try? JSONDecoder().decode(Peek.self, from: $0) }
            return Moment(date: .now, peek: last, trouble: "Open the app to pair with the system on \(Snapshot.Node.place(drive))")
        } catch {
            let last = Self.store.data(forKey: "peek").flatMap { try? JSONDecoder().decode(Peek.self, from: $0) }
            return Moment(date: .now, peek: last, trouble: "The Pi did not answer")
        }
    }
}

#if DEBUG
/// Numbers for looking at the layout in the simulator. The app puts them there when it runs with example data.
enum Example {
    static var moment: Moment? {
        guard let p = Vault.read("example").flatMap({ try? JSONDecoder().decode(Peek.self, from: $0) }) else { return nil }
        return Moment(date: .now, peek: p, history: Vault.read("example.history").flatMap { try? JSONDecoder().decode(History.self, from: $0) })
    }
}
#endif

struct ChargeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "charge", provider: Reader()) { ChargeView(m: $0) }
            .configurationDisplayName("Charge")
            .description("How full the cells are, where the power comes from and when that was read.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
            .contentMarginsDisabled()
    }
}

struct ChargeView: View {
    var m: Moment
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch family {
        case .systemMedium: medium.ground()
        case .accessoryCircular: circular.containerBackground(.clear, for: .widget)
        case .accessoryRectangular: rectangular.containerBackground(.clear, for: .widget)
        case .accessoryInline: Label(m.peek.map { p in (p.soc.map { Say.charge($0) + "% " } ?? "") + p.headline(old: m.old) } ?? "Pi not paired", systemImage: symbol)
        default: PeekSquare(peek: m.peek, old: m.old).padding(15).ground()
        }
    }
    private var symbol: String { m.peek?.external == true ? "bolt.fill" : m.peek?.external == false ? "minus.plus.batteryblock.fill" : "questionmark" }

    private var medium: some View {
        HStack(spacing: 0) {
            PeekSquare(peek: m.peek, old: m.old).padding(15).frame(maxWidth: 164)
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("Last 6 hours").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.ink2); Spacer(); again }
                PeekLine(history: m.history, tint: mode == .fullColor ? (m.old ? .ink3 : m.peek?.tint ?? .ink3) : .white, sources: mode == .fullColor && !m.old).widgetAccentable()
                Text(m.peek?.warning ?? (m.old || m.stranger ? m.trouble : nil) ?? m.peek?.outlook ?? m.trouble ?? "").font(.system(size: 11)).foregroundStyle(m.peek?.warning == nil || mode != .fullColor ? Color.ink2 : .amber).lineLimit(2, reservesSpace: true).minimumScaleFactor(0.85)
            }
            .padding(.vertical, 13).padding(.trailing, 15)
        }
    }
    private var again: some View {
        Button(intent: ReadAgain()) { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink).frame(width: 30, height: 26).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Read again")
    }

    private var circular: some View {
        Gauge(value: m.peek?.soc ?? 0, in: 0...100) { Image(systemName: symbol) } currentValueLabel: { Text(m.peek?.soc.map { String(Int($0)) } ?? "?") }
            .gaugeStyle(.accessoryCircular).widgetAccentable().opacity(m.old ? 0.55 : 1)
            .accessibilityLabel("Charge of the Pi").accessibilityValue((m.peek?.soc.map { Say.charge($0) + "%" } ?? "No reading") + ". " + (m.peek?.read ?? ""))
    }
    private var rectangular: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Image(systemName: symbol).font(.caption2.weight(.bold))
                    Text(m.peek?.soc.map { Say.charge($0) + "%" } ?? "No reading").font(.headline).monospacedDigit()
                }
                .widgetAccentable()
                Text(m.peek.map { $0.headline(old: m.old) } ?? m.trouble ?? "").font(.caption)
                if let p = m.peek { HStack(spacing: 3) { if let w = p.way { Image(systemName: w.symbol).accessibilityLabel("\(w.mode) mode") }; Text(p.read) }.font(.caption2).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            Stack(level: m.peek?.soc.map { $0 / 100 }, tint: m.old ? .ink3 : .white, board: false, plain: true).frame(width: 60, height: 44)
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func ground() -> some View {
        environment(\.colorScheme, .dark).containerBackground(for: .widget) { LinearGradient(colors: [.night.mix(with: .ink, by: 0.07), .night], startPoint: .top, endPoint: .bottom) }.widgetURL(URL(string: "pi5companion://power"))
    }
}

// MARK: Lock Screen and Dynamic Island while it charges

struct ChargeLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ChargeActivity.self) { c in
            ChargeBanner(p: c.state, old: c.isStale).activityBackgroundTint(.night.opacity(0.82)).activitySystemActionForegroundColor(.ink)
        } dynamicIsland: { c in
            let p = c.state, tint = c.isStale ? Color.ink2 : p.tint
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Stack(level: p.soc.map { $0 / 100 }, tint: tint).frame(width: 82, height: 78).padding(.leading, 2) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.headline(old: c.isStale)).font(.subheadline.weight(.semibold)).foregroundStyle(tint).lineLimit(2).minimumScaleFactor(0.8)
                        if let since = p.since { Text("Since \(Say.moment(since.timeIntervalSince1970))").font(.caption).foregroundStyle(Color.ink2).lineLimit(1).minimumScaleFactor(0.8) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 0) { PeekNumber(peek: p, old: c.isStale, size: 34); Text(p.volts.map { Say.number($0, 2) + " V" } ?? "").font(.note).foregroundStyle(Color.ink2) }.padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) { ChargeWords(p: p, old: c.isStale).padding(.horizontal, 6).padding(.bottom, 4) }
            } compactLeading: {
                Stack(level: p.soc.map { $0 / 100 }, tint: tint, board: false).frame(width: 30, height: 22).padding(.leading, 2)
            } compactTrailing: {
                Text(p.soc.map { Say.charge($0) + "%" } ?? "?").font(.system(size: 14, weight: .medium)).monospacedDigit().foregroundStyle(tint)
            } minimal: {
                Text(p.soc.map { String(Int($0)) } ?? "?").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(tint)
            }
            .keylineTint(tint).widgetURL(URL(string: "pi5companion://power"))
        }
        .supplementalActivityFamilies([.small])
    }
}

struct ChargeBanner: View {
    var p: Peek, old: Bool
    @Environment(\.activityFamily) private var family
    var body: some View {
        if family == .small { // the watch and CarPlay
            HStack { PeekNumber(peek: p, old: old, size: 30); Spacer(); VStack(alignment: .trailing) { Text(p.headline(old: old)).font(.caption.weight(.semibold)).foregroundStyle(old ? Color.ink2 : p.tint); Text(p.readAt, style: .time).font(.caption2).foregroundStyle(Color.ink2) } }.padding(10)
        } else {
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    Stack(level: p.soc.map { $0 / 100 }, tint: old ? .ink2 : p.tint).frame(width: 84, height: 80)
                    VStack(alignment: .leading, spacing: 0) {
                        PeekNumber(peek: p, old: old, size: 42).frame(height: 44)
                        Text(p.headline(old: old)).font(.subheadline.weight(.semibold)).foregroundStyle(old ? Color.ink2 : p.tint).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(p.volts.map { Say.number($0, 2) + " V" } ?? "")
                        Text(p.temperature.map { Say.number($0) + " °C" } ?? "")
                        if let w = p.way { Label(w.mode, systemImage: w.symbol).labelIconToTitleSpacing(3) }
                    }
                    .font(.note).foregroundStyle(Color.ink2)
                }
                ChargeWords(p: p, old: old)
            }
            .padding(.horizontal, 16).padding(.vertical, 13).environment(\.colorScheme, .dark)
        }
    }
}

/// What it means and how old it is, with the one thing to do about that.
struct ChargeWords: View {
    var p: Peek, old: Bool
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(p.missed.map { "No answer at \(Say.clock($0.timeIntervalSince1970))" } ?? p.warning ?? (old ? "The phone has not talked to the Pi for a while" : p.outlook)).foregroundStyle(p.missed == nil && p.warning == nil ? Color.ink : .amber).lineLimit(1).minimumScaleFactor(0.75)
                Text("Read \(Text(p.readAt, style: .relative).monospacedDigit()) ago").foregroundStyle(Color.ink2).lineLimit(1)
            }
            .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            Button(intent: ReadAgain()) { Image(systemName: "arrow.clockwise").font(.footnote.weight(.bold)).foregroundStyle(Color.ink).frame(width: 22, height: 22) }.buttonBorderShape(.circle).tint(Color.ink.opacity(0.4)).accessibilityLabel("Read again")
        }
    }
}

// MARK: Control Center, the Action button and the Lock Screen corner

struct FindControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "find") {
            ControlWidgetButton(action: FindPi()) { Label("Find my Pi", systemImage: "dot.radiowaves.left.and.right") } actionLabel: { running in Label(running ? "Asking the Pi" : "Find my Pi", systemImage: "dot.radiowaves.left.and.right") }
        }
        .displayName("Find my Pi")
        .description("Blinks the Pi's light, and ripples on its screen when it has one.")
    }
}
