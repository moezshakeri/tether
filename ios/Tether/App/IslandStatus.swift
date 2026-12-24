import ActivityKit
import TetherCore
import UIKit

/// What the Link tab says of the Dynamic Island's Live Activity.
enum IslandShowing: Equatable {
    /// The switch is off.
    case off
    /// Paired, but there is nothing to show yet, or the app has to come to the front before iOS lets it start the activity.
    case waiting
    case showing
    /// Live Activities are turned off for this app in Settings.
    case offInSettings
    /// This iPhone cannot show them: before iOS 16.2, or iOS says so for this device.
    case unsupported
    /// iOS is showing too many Live Activities of other apps; asked again later.
    case busy
    /// iOS refused the start for another reason; asked again when the app is in front.
    case failed
}

/// One Live Activity of the app as `IslandStatus` drives it: ActivityKit's, or a stand-in for demo mode and the tests.
@MainActor
protocol IslandActivity: AnyObject {
    /// The phone its figures belong to.
    var phone: String { get }
    /// False once iOS ended it (after eight hours) or the owner removed it from the Lock Screen.
    var isActive: Bool { get }
    /// New figures, and from when iOS is to show them dimmed as out of date (`staleAt`).
    func update(_ status: PhoneStatus, staleAt: Date?) async
    func end() async
}

/// Where `IslandStatus` gets its activities.
@MainActor
protocol IslandActivityCenter: AnyObject {
    /// False while Live Activities are turned off for this app in Settings.
    var allowed: Bool { get }
    /// The app's activity that runs now, if any.
    var showing: (any IslandActivity)? { get }
    func start(phone: String, _ status: PhoneStatus, staleAt: Date?) async throws -> any IslandActivity
    /// What the Link tab says after iOS refused a start.
    func shown(after error: Error) -> IslandShowing
}

/// Keeps the Live Activity of the Android phone's status in step with the app: its figures, the date iOS shows them
/// dimmed from, a fresh one before iOS drops it after eight hours, and none when the switch is off or the pairing is
/// gone. The rules are `IslandPolicy`; this only talks to the centre.
@MainActor
final class IslandStatus {
    /// Link › Dynamic Island: whether the Live Activity is on (the default).
    static let enabledKey = "dynamicIsland"
    /// When the activity that runs began. Kept, so the eight hours still count after iOS relaunched the app.
    private static let startedKey = "islandStartedAt"

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Whether iOS may show the app's Live Activities at all (Settings › the app › Live Activities), for the problem report.
    static var systemAllowed: String {
        guard #available(iOS 16.2, *) else { return "needs iOS 16.2" }
        return ActivityAuthorizationInfo().areActivitiesEnabled ? "on" : "off"
    }

    private unowned let model: AppModel
    private let center: any IslandActivityCenter
    private let defaults: UserDefaults
    private let minUpdateGap: TimeInterval
    /// This iPhone shows Live Activities (iOS 16.2 or later).
    private let supported: Bool

    private var current: (any IslandActivity)?
    private var started: Date?
    /// What the app last gave the running activity (nil: unknown, after a relaunch).
    private var sent: PhoneStatus?
    private var sentAt: Date?
    /// Figures that wait for ActivityKit's update budget.
    private var pending: PhoneStatus?
    private var flush: Task<Void, Never>?
    /// A start iOS refused, and when.
    private var failed: (state: IslandShowing, at: Date)?
    /// When the app last saw the link up while running.
    private var fresh: Date?
    private var heartbeat: DispatchSourceTimer?

    /// - Parameters:
    ///   - center: nil makes ActivityKit's (or, before iOS 16.2, a stand-in that shows nothing).
    ///   - heartbeat: false in the tests, which call `sync` themselves.
    init(model: AppModel, center: (any IslandActivityCenter)? = nil, defaults: UserDefaults = .standard,
         minUpdateGap: TimeInterval = IslandPolicy.minUpdateGap, heartbeat: Bool = true) {
        self.model = model
        self.defaults = defaults
        self.minUpdateGap = minUpdateGap
        if let center {
            self.center = center
            supported = true
        } else if #available(iOS 16.2, *) {
            self.center = ActivityKitCenter()
            supported = true
        } else {
            self.center = PretendCenter()
            supported = false
        }
        if heartbeat { startHeartbeat() }
    }

    deinit { heartbeat?.cancel() }

    /// False where this instance would start a real Live Activity (demo mode and the unit tests only pretend).
    var isPretending: Bool { center is PretendCenter }

    /// Link › Dynamic Island: on (kept for the next start) or off; the activity follows at once.
    func setEnabled(_ on: Bool) {
        model.islandEnabled = on
        defaults.set(on, forKey: Self.enabledKey)
        sync(force: true)
    }

    /// Brings the island in line with the app's state: on every status and link change, when the app comes to the
    /// front, when the switch is turned, and from the heartbeat. `force`: ask for a start again even if iOS refused one
    /// shortly ago (the app came to the front, or it was woken up in the background).
    func sync(force: Bool = false, now: Date = Date()) {
        guard supported else { show(.unsupported); return }
        if model.linkState.isConnected { fresh = now }
        guard model.islandEnabled else { show(.off); endCurrent(); return }
        guard center.allowed else { show(.offInSettings); return }
        guard model.isPaired, let status = model.status else {
            show(model.isPaired ? .waiting : .off)
            endCurrent()
            return
        }
        // Gone meanwhile (eight hours over, removed from the Lock Screen): nothing runs.
        if let c = current, !c.isActive { current = nil; started = nil; sent = nil; sentAt = nil }
        if current == nil, let a = center.showing {
            // Found running after a relaunch: iOS started the app in the background for a Bluetooth event.
            current = a
            started = defaults.object(forKey: Self.startedKey) as? Date
        }
        let wanted = IslandPolicy.content(link: model.linkState, status: status, heard: model.lastStatusAt, confirmed: fresh)
        let running = current.map { IslandPolicy.Running(phone: $0.phone, started: started) }
        switch IslandPolicy.action(enabled: true, foreground: model.appActive, phone: model.peerName, wanted: wanted,
                                   running: running, sent: sent, now: now) {
        case .keep:
            show(current == nil ? (failed?.state ?? .waiting) : .showing)
        case .update(let status):
            show(.showing)
            send(status, now: now)
        case .start(let status):
            guard IslandPolicy.shouldRetry(failedAt: failed?.at, force: force, now: now) else {
                show(failed?.state ?? .failed)
                return
            }
            show(.showing)
            start(phone: model.peerName, status, replacing: nil, now: now)
        case .replace(let status):
            show(.showing)
            start(phone: model.peerName, status, replacing: current, now: now)
        case .end:
            break   // nothing to show: ended above, before the decision
        }
    }

    /// What the Link tab says; unchanged values are not written (a status can arrive every few seconds).
    private func show(_ state: IslandShowing) {
        if model.islandState != state { model.islandState = state }
    }

    private func start(phone: String, _ status: PhoneStatus, replacing old: (any IslandActivity)?, now: Date) {
        cancelPending()
        if let old, old === current { current = nil; started = nil }
        Task { @MainActor in
            let hold = Hold(take: !model.appActive)
            defer { hold.end() }
            if let old { await old.end() }
            do {
                let a = try await center.start(phone: phone, status, staleAt: now.addingTimeInterval(IslandPolicy.staleAfter))
                current = a
                started = now
                sent = status; sentAt = now
                failed = nil
                defaults.set(now, forKey: Self.startedKey)
                show(.showing)
                LinkJournal.shared.add(old == nil ? "Dynamic Island: showing the Android phone's status"
                                                  : "Dynamic Island: a new Live Activity (another phone, or the last one had nearly run out)")
            } catch {
                sent = nil; sentAt = nil
                defaults.removeObject(forKey: Self.startedKey)
                let state = center.shown(after: error)
                failed = (state, now)
                show(state)
                LinkJournal.shared.add("Dynamic Island: could not start (\(error))")
            }
        }
    }

    private func send(_ status: PhoneStatus, now: Date) {
        guard let a = current else { return }
        if let at = sentAt, now.timeIntervalSince(at) < minUpdateGap {
            // Within the update budget: the newest figures go out together a moment later.
            pending = status
            scheduleFlush(after: minUpdateGap - now.timeIntervalSince(at))
            return
        }
        sent = status; sentAt = now
        Task { @MainActor in
            let hold = Hold(take: !model.appActive)
            defer { hold.end() }
            await a.update(status, staleAt: now.addingTimeInterval(IslandPolicy.staleAfter))
        }
    }

    private func scheduleFlush(after gap: TimeInterval) {
        guard flush == nil else { return }
        flush = Task { @MainActor [weak self] in
            guard let self else { return }
            let hold = Hold(take: !self.model.appActive)
            try? await Task.sleep(for: .seconds(gap))
            // Cancelled meanwhile (ended, replaced): `cancelPending` already forgot this task; leave its successor alone.
            guard !Task.isCancelled else { hold.end(); return }
            self.flush = nil
            if let p = self.pending {
                self.pending = nil
                self.send(p, now: Date())
            }
            hold.end()
        }
    }

    private func cancelPending() {
        flush?.cancel(); flush = nil
        pending = nil
    }

    private func endCurrent() {
        cancelPending()
        guard let a = current else { return }
        current = nil; started = nil; sent = nil; sentAt = nil
        defaults.removeObject(forKey: Self.startedKey)
        Task { @MainActor in
            let hold = Hold(take: !model.appActive)
            defer { hold.end() }
            await a.end()
            LinkJournal.shared.add("Dynamic Island: Live Activity ended")
        }
    }

    /// While the app is in the background iOS suspends it, and with it this timer. Each wake-up (the Android phone's
    /// keep-alive, a call, a text) lets a missed tick run: it confirms the figures to the island, so they are not shown
    /// dimmed as out of date while the link is in fact up. In front, it does the same when the phone sends no status
    /// for a while.
    private func startHeartbeat() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + IslandPolicy.refreshInterval, repeating: IslandPolicy.refreshInterval, leeway: .seconds(60))
        t.setEventHandler { [weak self] in MainActor.assumeIsolatedCompat { self?.sync(force: true) } }
        t.resume()
        heartbeat = t
    }
}

/// Asks iOS for a moment more when the app was only woken up in the background (a Bluetooth event): the message to
/// ActivityKit is short, but it must go out before the app is suspended again.
@MainActor
private struct Hold {
    private let id: UIBackgroundTaskIdentifier
    init(take: Bool) {
        id = take ? UIApplication.shared.beginBackgroundTask(withName: "dynamic-island", expirationHandler: {}) : .invalid
    }
    func end() { if id != .invalid { UIApplication.shared.endBackgroundTask(id) } }
}

/// ActivityKit itself.
@available(iOS 16.2, *)
@MainActor
final class ActivityKitCenter: IslandActivityCenter {
    private let authorization = ActivityAuthorizationInfo()

    var allowed: Bool { authorization.areActivitiesEnabled }

    var showing: (any IslandActivity)? {
        Activity<PhoneStatusAttributes>.activities.first { $0.activityState == .active }.map(ActivityKitActivity.init)
    }

    func start(phone: String, _ status: PhoneStatus, staleAt: Date?) async throws -> any IslandActivity {
        // A card of an earlier activity (ended after eight hours, still on the Lock Screen) goes first: never two.
        for old in Activity<PhoneStatusAttributes>.activities where old.activityState != .active {
            await old.end(nil, dismissalPolicy: .immediate)
        }
        let content = ActivityContent(state: status, staleDate: staleAt)
        return ActivityKitActivity(try Activity.request(attributes: PhoneStatusAttributes(phone: phone), content: content))
    }

    func shown(after error: Error) -> IslandShowing {
        switch error as? ActivityAuthorizationError {
        case .denied: .offInSettings
        case .unsupported: .unsupported
        case .globalMaximumExceeded, .targetMaximumExceeded: .busy
        default: .failed   // anything else iOS may refuse: asked again when the app is in front
        }
    }
}

@available(iOS 16.2, *)
@MainActor
private final class ActivityKitActivity: IslandActivity {
    private let raw: Activity<PhoneStatusAttributes>
    init(_ raw: Activity<PhoneStatusAttributes>) { self.raw = raw }
    var phone: String { raw.attributes.phone }
    var isActive: Bool { raw.activityState == .active }
    func update(_ status: PhoneStatus, staleAt: Date?) async { await raw.update(ActivityContent(state: status, staleDate: staleAt)) }
    func end() async { await raw.end(nil, dismissalPolicy: .immediate) }
}

/// Never touches iOS: demo mode in the Simulator and the app model the unit tests share, so neither starts a real
/// Live Activity. It keeps what it was given, so a test can read it back.
@MainActor
class PretendCenter: IslandActivityCenter {
    private(set) var activity: PretendActivity?
    /// How many starts were asked for.
    private(set) var starts = 0
    /// Set to make the next start fail as iOS would.
    var refuseWith: Error?

    var allowed = true
    /// As ActivityKit's: only what runs; an ended one stays "on the Lock Screen" but is not returned.
    var showing: (any IslandActivity)? { activity.flatMap { $0.isActive ? $0 : nil } }
    func start(phone: String, _ status: PhoneStatus, staleAt: Date?) async throws -> any IslandActivity {
        starts += 1
        if let refuseWith { self.refuseWith = nil; throw refuseWith }
        let a = PretendActivity(phone: phone)
        await a.update(status, staleAt: staleAt)
        activity = a
        return a
    }
    func shown(after error: Error) -> IslandShowing { .busy }
}

@MainActor
final class PretendActivity: IslandActivity {
    let phone: String
    private(set) var updates: [(status: PhoneStatus, staleAt: Date?)] = []
    private(set) var ended = false
    init(phone: String) { self.phone = phone }
    var isActive: Bool { !ended }
    func update(_ status: PhoneStatus, staleAt: Date?) async { updates.append((status, staleAt)) }
    func end() async { ended = true }
}
