import Foundation
import TetherCore

/// What the Dynamic Island shows of the Android phone, and when its Live Activity starts, is updated and ended.
/// Pure logic without ActivityKit: `IslandStatus` carries it out and the unit tests pin it (docs/TESTING.md).
enum IslandPolicy {
    /// iOS keeps a Live Activity in the Dynamic Island this long, then it stays on the Lock Screen for four more hours.
    static let islandLifetime: TimeInterval = 8 * 3600
    /// A fresh activity replaces one this long before that limit. Only while the app is in front: iOS lets no app start
    /// a Live Activity from the background, so opening the app is also what brings it back after eight hours.
    static let renewMargin: TimeInterval = 15 * 60
    /// Figures the app confirmed again (it is still running, the link is up) go out once more after this long, which
    /// moves the date from which iOS shows them dimmed.
    static let refreshInterval: TimeInterval = 10 * 60
    /// Shown dimmed when nothing came for this long: the app is not running (swiped away) or the phone is out of reach.
    static let staleAfter: TimeInterval = 30 * 60
    /// ActivityKit has a budget for updates: at least this long between two.
    static let minUpdateGap: TimeInterval = 3
    /// A start iOS refused (too many Live Activities at once) is not asked for again before this long.
    static let retryAfter: TimeInterval = 60

    /// The activity that runs now, as the app knows it.
    struct Running: Equatable {
        var phone: String
        /// When it began; nil when the app found it running at launch without knowing.
        var started: Date?
    }

    enum Action: Equatable {
        /// Nothing to do.
        case keep
        /// New figures for the activity that runs.
        case update(PhoneStatus)
        /// None runs and the app is in front.
        case start(PhoneStatus)
        /// Another phone, or the eight hours nearly over: end the old one and start a fresh one.
        case replace(PhoneStatus)
        /// The switch is off, the pairing is gone, or there is nothing to show.
        case end
    }

    /// The island's mapping of the link state.
    static func islandLink(_ s: TetherLink.State) -> PhoneStatus.Link {
        switch s {
        case .connected: .connected
        case .searching, .unpaired: .searching
        case .connecting, .handshaking: .connecting
        case .poweredOff: .bluetoothOff
        case .unauthorized: .unauthorized
        }
    }

    /// The figures for now. `heard`: when the last `status` message came; `confirmed`: when the app last saw the link
    /// up while running (the figures are then as good as heard then, as long as the link is up).
    static func content(link: TetherLink.State, status: StatusBody, heard: Date?, confirmed: Date?) -> PhoneStatus {
        var c = PhoneStatus()
        c.link = islandLink(link)
        c.battery = min(100, max(0, status.battery))
        c.charging = status.charging
        c.sims = status.sims.sorted { $0.slot < $1.slot }.map {
            PhoneStatus.Sim(slot: $0.slot, name: $0.name, signal: $0.hasService ? min(4, max(0, $0.signal)) : 0,
                            service: $0.hasService, net: $0.net, roaming: $0.roaming)
        }
        // Out of reach, the figures are only as new as the last status: a link that is down confirms nothing.
        c.updated = [heard, link.isConnected ? confirmed : nil].compactMap { $0 }.max()
        return c
    }

    /// What to do for the app's state now. `wanted` is nil while there is nothing to show (not paired, no status yet).
    /// `sent` is what the app last gave the running activity (nil: unknown, e.g. after a relaunch).
    static func action(enabled: Bool, foreground: Bool, phone: String, wanted: PhoneStatus?, running: Running?, sent: PhoneStatus?,
                       now: Date) -> Action {
        guard enabled else { return running == nil ? .keep : .end }
        guard let wanted, !phone.isEmpty else { return running == nil ? .keep : .end }
        guard let running else { return foreground ? .start(wanted) : .keep }
        let nearlyOver = running.started.map { now >= $0 + islandLifetime - renewMargin } ?? true
        if running.phone != phone || (nearlyOver && foreground) { return .replace(wanted) }
        return changed(wanted, sent) ? .update(wanted) : .keep
    }

    /// Whether the island must get the figures again: one differs, or they were confirmed again `refreshInterval` later.
    static func changed(_ wanted: PhoneStatus, _ sent: PhoneStatus?) -> Bool {
        guard let sent else { return true }
        if wanted.link != sent.link || wanted.battery != sent.battery || wanted.charging != sent.charging || wanted.sims != sent.sims { return true }
        if let w = wanted.updated, let s = sent.updated { return w.timeIntervalSince(s) >= refreshInterval }
        return false
    }

    /// Whether to ask for a start again after iOS refused one: at once when the app comes to the front or the switch
    /// was turned on, otherwise only after `retryAfter` (the Android phone's status keeps arriving in between).
    static func shouldRetry(failedAt: Date?, force: Bool, now: Date) -> Bool {
        guard let failedAt else { return true }
        return force || now.timeIntervalSince(failedAt) >= retryAfter
    }

    /// The Dynamic Island's own name for the switch: iPads and iPhones without one show the activity on the Lock Screen.
    static func switchTitle(isPad: Bool) -> String {
        isPad ? String(localized: "Show on the Lock Screen") : String(localized: "Show in the Dynamic Island")
    }
}
