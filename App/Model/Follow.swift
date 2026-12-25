import ActivityKit
import AppIntents
import BackgroundTasks
import SwiftUI
import WidgetKit

/// What the phone shows about the Pi while the app is closed. The widgets read for themselves, the Lock Screen is told from here.
@MainActor @Observable final class Follow {
    static let shared = Follow()
    nonisolated static let task = "com.josecarter.pi5companion.read"

    private(set) var on = false
    @ObservationIgnored private var last = Date.distantPast
    var allowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func begin(_ peek: Peek) throws {
        _ = try Activity.request(attributes: ChargeActivity(), content: ChargeActivity.content(peek))
        look()
    }
    func end() async {
        for a in Activity<ChargeActivity>.activities { await a.end(nil, dismissalPolicy: .immediate) }
        look()
    }
    /// It may have been swiped away or have reached the eight hours iOS allows.
    func look() { on = Activity<ChargeActivity>.activities.contains { $0.activityState == .active || $0.activityState == .stale } }

    /// Every sample passes here, the Lock Screen gets one every fifteen seconds.
    func tell(_ peek: Peek) {
        guard on, Date.now.timeIntervalSince(last) > 15 else { return }
        last = .now
        Task { await ChargeActivity.tell(peek); look() }
    }

    /// When the app leaves the screen the widgets take a fresh reading, and iOS is asked for a moment later on.
    func leave() {
        WidgetCenter.shared.reloadAllTimelines()
        if on { Self.plan() }
    }
    nonisolated static func plan() {
        let r = BGAppRefreshTaskRequest(identifier: task)
        r.earliestBeginDate = .now + 15 * 60
        try? BGTaskScheduler.shared.submit(r)
    }
    /// iOS decides when this runs. It is one reading and nothing else, no command is ever sent from here.
    nonisolated static func wake() async {
        guard !Activity<ChargeActivity>.activities.isEmpty else { return }
        plan()
        await ChargeActivity.readAgain()
    }
}

struct PiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReadPi(), phrases: ["Check \(.applicationName)", "How is \(.applicationName)", "How full is \(.applicationName)"], shortTitle: "Read my Pi", systemImageName: "battery.75percent")
        AppShortcut(intent: FindPi(), phrases: ["Find \(.applicationName)", "Where is \(.applicationName)"], shortTitle: "Find my Pi", systemImageName: "dot.radiowaves.left.and.right")
    }
}
