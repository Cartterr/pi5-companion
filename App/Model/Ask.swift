import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

// What the Lock Screen, Control Center, Siri and Shortcuts may ask the Pi. The same keys as the app, the same rules on the Pi.

extension Wireless {
    /// One real reading for code that runs without the app, with the Pi's clock minus this phone's. The Pi first says which of its systems is running.
    /// It throws when the Pi does not answer, so an old number never passes for a new one.
    @concurrent static func read() async throws -> (Wireless, Snapshot, skew: Double) {
        guard let host = Vault.text("host"), !Vault.systems.isEmpty else { throw Trouble.notPaired }
        let health: Health = try await Wireless(host: host).get("/v1/health")
        let skew = health.now - Date.now.timeIntervalSince1970
        let node = try health.running()
        guard let pass = Vault.pass(node.id) else { throw Trouble.stranger(node.drive) }
        let api = Wireless(host: host, pass: pass)
        return (api, try await api.get("/v1/snapshot"), skew)
    }
}

struct ReadPi: AppIntent {
    static let title: LocalizedStringResource = "Read my Pi"
    static let description = IntentDescription("Asks the Pi how full the cells are and where its power comes from.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Double?> & ProvidesDialog & ShowsSnippetView {
        let (_, s, skew) = try await Wireless.read(), peek = Peek(s, skew: skew)
        await ChargeActivity.tell(peek)
        let words = [peek.soc.map { "\(Say.charge($0)) percent" }, peek.headline(old: false), peek.way.map { "\($0.mode) mode" }, peek.warning].compactMap(\.self).joined(separator: ". ")
        return .result(value: peek.soc, dialog: "\(words)") { PeekSquare(peek: peek, old: false).frame(height: 150).padding().background(Color.night).environment(\.colorScheme, .dark) }
    }
}

struct FindPi: AppIntent {
    static let title: LocalizedStringResource = "Find my Pi"
    static let description = IntentDescription("Blinks the Pi's light for six seconds. With a desktop its screen ripples too.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (api, s, skew) = try await Wireless.read()
        var r = try await api.order(UUID().uuidString.lowercased(), "identify", boot: s.node.bootId, at: Date.now.timeIntervalSince1970 + skew)
        for _ in 0..<20 where r.running { try await Task.sleep(for: .milliseconds(500)); r = try await api.get("/v1/actions/\(r.id)") }
        guard r.state == "done" else { throw Trouble.odd(r.message ?? "The Pi did not confirm it") }
        return .result(dialog: "\(r.message ?? "Done")")
    }
}

/// The button on the Lock Screen and in the widgets. It runs inside the app, without opening it.
struct ReadAgain: LiveActivityIntent {
    static let title: LocalizedStringResource = "Read the Pi again"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await ChargeActivity.readAgain()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// The charge on the Lock Screen and in the Dynamic Island. The phone updates it whenever it talks to the Pi, nothing is pushed.
struct ChargeActivity: ActivityAttributes {
    typealias ContentState = Peek

    /// After this long without a new reading everything is told in the past and loses its colour.
    static let fresh: TimeInterval = 20 * 60
    static func content(_ p: Peek) -> ActivityContent<Peek> { .init(state: p, staleDate: p.readAt + fresh) }

    static func tell(_ p: Peek) async {
        for a in Activity<ChargeActivity>.activities {
            if p.external == true, (p.soc ?? 0) >= 100 { await a.end(content(p)) } // full, iOS keeps it a few hours more
            else { await a.update(content(p)) }
        }
    }
    /// A Pi that does not answer changes nothing but the note about it.
    static func readAgain() async {
        if let (_, s, skew) = try? await Wireless.read() { return await tell(Peek(s, skew: skew)) }
        for a in Activity<ChargeActivity>.activities { var p = a.content.state; p.missed = .now; await a.update(content(p)) }
    }
}

extension Health {
    /// Which system answers. Without its sensors there is nothing to know yet, not even that.
    func running() throws -> Node {
        if let node { return node }
        throw Trouble.odd(version.hasPrefix("1.0") ? "The service on the Pi is older than this app" : "The part of the Pi that reads the sensors is not running")
    }
}
