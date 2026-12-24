import XCTest
import TetherCore
@testable import Tether

/// The Dynamic Island's Live Activity of the Android phone's status: what it shows (`IslandPolicy`) and when it
/// starts, is updated and ends (`IslandStatus`, with a stand-in for ActivityKit that never touches iOS).
@MainActor
final class IslandStatusTests: XCTestCase {
    var m: AppModel { AppModel.shared }
    private var center: PretendCenter!
    private var island: IslandStatus!
    private var defaults: UserDefaults!
    private var t0: Date!

    override func setUp() async throws {
        await MainActor.run {
            AppModel.shared.resetForTests()
            center = PretendCenter()
            defaults = UserDefaults(suiteName: "island-tests-\(UUID().uuidString)")
            island = IslandStatus(model: AppModel.shared, center: center, defaults: defaults, minUpdateGap: 0.5, heartbeat: false)
            // An hour ahead of the real clock the status arrives on, so "now" is always later than "heard".
            t0 = Date().addingTimeInterval(3600)
        }
    }

    override func tearDown() async throws {
        // The pairing these tests give the shared model must not leak into the other suites.
        await MainActor.run {
            m.identity.peerKey = nil
            m.identity.peerName = nil
            m.appActive = true
        }
    }

    /// Paired with "Test Phone", linked, and the phone's first status arrived.
    private func pairAndLink(battery: Int = 50) {
        m.identity.peerKey = Data(repeating: 1, count: 65)
        m.identity.peerName = "Test Phone"
        var s = status()
        s.battery = battery
        feed(m, wire(MsgType.status, s))
        linkUp(m)
    }

    /// Starts the Live Activity the way the app in front does.
    private func startInFront() async {
        pairAndLink()
        m.appActive = true
        island.sync(now: t0)
        await settle()
        XCTAssertNotNil(center.activity, "the app in front started no Live Activity")
    }

    /// Lets the Tasks `sync` started run.
    private func settle() async { for _ in 0..<10 { await Task.yield() } }

    /// Waits (at most 5 s) until the condition holds.
    private func until(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: what the island shows

    func testFiguresFromTheAndroidStatus() {
        feed(m, wire(MsgType.status, status(sims: [SimInfo(slot: 1, sub: 2, name: "Work", carrier: "B", signal: 9, net: "LTE", service: "in", roaming: true),
                                                   SimInfo(slot: 0, sub: 3, name: "", carrier: "A", signal: 4, net: "5G", service: "none")])))
        var low = m.status!
        low.battery = 130
        let c = IslandPolicy.content(link: .connected(transport: "l2cap"), status: low, heard: t0, confirmed: t0.addingTimeInterval(60))
        XCTAssertEqual(c.link, .connected)
        XCTAssertEqual(c.battery, 100, "0 to 100")
        XCTAssertEqual(c.sims.map(\.slot), [0, 1], "by slot")
        XCTAssertEqual(c.sims.map(\.signal), [0, 4], "0 to 4 bars, and 0 without service")
        XCTAssertEqual(c.sims.map(\.service), [false, true])
        XCTAssertEqual(c.sims[1].net, "LTE")
        XCTAssertEqual(c.sims[1].roaming, true)
        XCTAssertEqual(c.updated, t0.addingTimeInterval(60), "a link that is up confirms the figures")
    }

    /// Out of reach the figures are only as new as the last status, whatever the app saw of the link since.
    func testFiguresOutOfReachAreOnlyAsNewAsTheLastStatus() {
        feed(m, wire(MsgType.status, status()))
        let c = IslandPolicy.content(link: .searching, status: m.status!, heard: t0, confirmed: t0.addingTimeInterval(600))
        XCTAssertEqual(c.link, .searching)
        XCTAssertEqual(c.updated, t0)
        XCTAssertNil(IslandPolicy.content(link: .searching, status: m.status!, heard: nil, confirmed: t0).updated,
                     "a status read from disk: no time known")
    }

    func testLinkStatesOfTheIsland() {
        XCTAssertEqual(IslandPolicy.islandLink(.connected(transport: "gatt")), .connected)
        XCTAssertEqual(IslandPolicy.islandLink(.searching), .searching)
        XCTAssertEqual(IslandPolicy.islandLink(.connecting), .connecting)
        XCTAssertEqual(IslandPolicy.islandLink(.handshaking), .connecting)
        XCTAssertEqual(IslandPolicy.islandLink(.poweredOff), .bluetoothOff)
        XCTAssertEqual(IslandPolicy.islandLink(.unauthorized), .unauthorized)
    }

    /// The status goes to the widget as JSON: the widget's Swift reads it back, old files without `updated` too.
    func testStatusTravelsAsTheWidgetReadsIt() throws {
        pairAndLink()
        let s = IslandPolicy.content(link: .connected(transport: "l2cap"), status: m.status!, heard: t0, confirmed: t0)
        let data = try JSONEncoder().encode(s)
        XCTAssertLessThan(data.count, 4096, "ActivityKit's limit for a Live Activity's content")
        XCTAssertEqual(try JSONDecoder().decode(PhoneStatus.self, from: data), s)
        let old = Data(#"{"link":1,"battery":82,"charging":false,"sims":[{"slot":0,"name":"","signal":0,"service":false}]}"#.utf8)
        let decoded = try JSONDecoder().decode(PhoneStatus.self, from: old)
        XCTAssertEqual(decoded.battery, 82)
        XCTAssertNil(decoded.updated)
    }

    func testBatterySymbols() {
        XCTAssertEqual([0, 12, 13, 37, 38, 62, 63, 87, 88, 100].map(PhoneStatus.batterySymbol),
                       ["battery.0", "battery.0", "battery.25", "battery.25", "battery.50", "battery.50",
                        "battery.75", "battery.75", "battery.100", "battery.100"])
    }

    /// iPads and iPhones without a Dynamic Island show the Live Activity on the Lock Screen only.
    func testSwitchTitles() {
        XCTAssertEqual(IslandPolicy.switchTitle(isPad: true), String(localized: "Show on the Lock Screen"))
        XCTAssertEqual(IslandPolicy.switchTitle(isPad: false), String(localized: "Show in the Dynamic Island"))
    }

    // MARK: the rules (IslandPolicy)

    func testDecisions() {
        let s = PhoneStatus()
        let running = IslandPolicy.Running(phone: "P", started: t0)
        let unknownStart = IslandPolicy.Running(phone: "P", started: nil)
        func decide(enabled: Bool = true, foreground: Bool = true, phone: String = "P", wanted: PhoneStatus? = s,
                    running: IslandPolicy.Running? = running, sent: PhoneStatus? = s, now: Date? = nil) -> IslandPolicy.Action {
            IslandPolicy.action(enabled: enabled, foreground: foreground, phone: phone, wanted: wanted, running: running,
                                sent: sent, now: now ?? t0)
        }
        XCTAssertEqual(decide(enabled: false), .end, "the switch is off")
        XCTAssertEqual(decide(enabled: false, wanted: nil, running: nil), .keep)
        XCTAssertEqual(decide(wanted: nil), .end, "unpaired, or no status any more")
        XCTAssertEqual(decide(running: nil, sent: nil), .start(s), "the app is in front")
        XCTAssertEqual(decide(foreground: false, running: nil, sent: nil), .keep, "no app starts a Live Activity from the background")
        XCTAssertEqual(decide(phone: "", running: nil, sent: nil), .keep, "no phone name yet")
        XCTAssertEqual(decide(running: .init(phone: "Other", started: t0)), .replace(s), "another phone")
        XCTAssertEqual(decide(running: unknownStart), .replace(s), "found running, when it began unknown: a fresh one in front")
        XCTAssertEqual(decide(foreground: false, running: unknownStart), .keep)
        XCTAssertEqual(decide(), .keep, "unchanged")
        XCTAssertEqual(decide(sent: nil), .update(s), "what the activity shows is not known (after a relaunch)")
        var low = s
        low.battery = 10
        XCTAssertEqual(decide(wanted: low), .update(low))
        let late = t0.addingTimeInterval(IslandPolicy.islandLifetime - IslandPolicy.renewMargin)
        XCTAssertEqual(decide(now: late), .replace(s), "nearly out of its eight hours")
        XCTAssertEqual(decide(foreground: false, now: late), .keep, "in the background it only runs out")
        XCTAssertEqual(decide(enabled: false, foreground: false, now: late), .end, "off in the background: ended all the same")
    }

    /// Figures the app confirmed again go out once more after the refresh interval, not before.
    func testConfirmedAgain() {
        var s = PhoneStatus()
        s.updated = t0
        XCTAssertFalse(IslandPolicy.changed(s, s))
        var later = s
        later.updated = t0.addingTimeInterval(IslandPolicy.refreshInterval - 1)
        XCTAssertFalse(IslandPolicy.changed(later, s))
        later.updated = t0.addingTimeInterval(IslandPolicy.refreshInterval)
        XCTAssertTrue(IslandPolicy.changed(later, s))
        var moved = s
        moved.link = .bluetoothOff
        XCTAssertTrue(IslandPolicy.changed(moved, s), "a figure differs")
    }

    func testRetryAfterARefusedStart() {
        XCTAssertTrue(IslandPolicy.shouldRetry(failedAt: nil, force: false, now: t0))
        let failed = t0.addingTimeInterval(-10)
        XCTAssertFalse(IslandPolicy.shouldRetry(failedAt: failed, force: false, now: t0))
        XCTAssertTrue(IslandPolicy.shouldRetry(failedAt: failed, force: true, now: t0), "the app came to the front")
        XCTAssertTrue(IslandPolicy.shouldRetry(failedAt: t0.addingTimeInterval(-IslandPolicy.retryAfter), force: false, now: t0))
    }

    // MARK: carrying the rules out (IslandStatus)

    /// Nothing to show without a pairing, and nothing until the Android phone sent a status.
    func testNothingToShowYet() {
        island.sync(now: t0)
        XCTAssertNil(center.activity)
        XCTAssertEqual(m.islandState, .off)
        m.identity.peerKey = Data(repeating: 1, count: 65)
        m.appActive = true
        island.sync(now: t0)
        XCTAssertNil(center.activity)
        XCTAssertEqual(m.islandState, .waiting)
    }

    /// iOS lets no app start a Live Activity from the background: the app in front starts it, with the figures and
    /// the date iOS shows them dimmed from.
    func testStartsOnlyWhileTheAppIsInFront() async {
        pairAndLink()
        m.appActive = false
        island.sync(now: t0)
        await settle()
        XCTAssertNil(center.activity)
        XCTAssertEqual(m.islandState, .waiting)
        m.appActive = true
        island.sync(now: t0)
        await settle()
        let a = center.activity
        XCTAssertEqual(a?.phone, "Test Phone")
        XCTAssertEqual(a?.updates.map(\.status.battery), [50])
        XCTAssertEqual(a?.updates.first?.staleAt, t0.addingTimeInterval(IslandPolicy.staleAfter))
        XCTAssertEqual(m.islandState, .showing)
        XCTAssertEqual(defaults.object(forKey: "islandStartedAt") as? Date, t0, "the eight hours count from here")
    }

    func testNewFiguresUpdateTheRunningActivity() async {
        await startInFront()
        let a = center.activity!
        var s = status()
        s.battery = 10
        s.charging = true
        feed(m, wire(MsgType.status, s))
        island.sync(now: t0.addingTimeInterval(5))
        await settle()
        XCTAssertEqual(a.updates.map(\.status.battery), [50, 10])
        XCTAssertEqual(a.updates.last?.status.charging, true)
        XCTAssertFalse(a.ended)
    }

    /// A status with the same figures (after every sync the phone sends one) changes nothing; figures the app
    /// confirmed again ten minutes later go out once, which moves the date iOS dims them from.
    func testTheSameFiguresAreSentAgainOnlyOnceAWhile() async {
        await startInFront()
        let a = center.activity!
        feed(m, wire(MsgType.status, status()))
        island.sync(now: t0.addingTimeInterval(IslandPolicy.refreshInterval - 1))
        await settle()
        XCTAssertEqual(a.updates.count, 1, "unchanged figures, confirmed again shortly after: nothing goes out")
        island.sync(force: true, now: t0.addingTimeInterval(IslandPolicy.refreshInterval))
        await settle()
        XCTAssertEqual(a.updates.count, 2, "a wake-up ten minutes later")
        XCTAssertEqual(a.updates.last?.staleAt, t0.addingTimeInterval(IslandPolicy.refreshInterval + IslandPolicy.staleAfter))
    }

    /// ActivityKit's budget: updates that come close together go out as one, with the newest figures.
    func testUpdatesWithinTheBudgetGoOutTogether() async {
        island = IslandStatus(model: m, center: center, defaults: defaults, minUpdateGap: 0.5, heartbeat: false)
        pairAndLink()
        m.appActive = true
        island.sync()
        await settle()
        let a = center.activity!
        for battery in [44, 43, 42] {
            var s = status()
            s.battery = battery
            feed(m, wire(MsgType.status, s))
            island.sync()   // the real clock, as the wait for the budget uses it too
        }
        await settle()
        XCTAssertEqual(a.updates.map(\.status.battery), [50], "none of the three went out at once")
        await until { a.updates.count == 2 }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(a.updates.map(\.status.battery), [50, 42], "then one, with the newest figures")
    }

    /// A link that drops between two figures: the island says so at once, with the last figures dimmed.
    func testLinkDownChangesTheFiguresAtOnce() async {
        await startInFront()
        let a = center.activity!
        m.linkChanged(.searching)
        island.sync(now: t0.addingTimeInterval(1))
        await settle()
        XCTAssertEqual(a.updates.count, 2)
        XCTAssertEqual(a.updates.last?.status.link, .searching)
        XCTAssertEqual(a.updates.last?.status.battery, 50, "the last figures stay")
    }

    func testSwitchingOffEndsItAndOnStartsItAgain() async {
        await startInFront()
        let a = center.activity!
        island.setEnabled(false)
        await settle()
        XCTAssertTrue(a.ended)
        XCTAssertFalse(m.islandEnabled)
        XCTAssertEqual(defaults.bool(forKey: IslandStatus.enabledKey), false)
        XCTAssertEqual(m.islandState, .off)
        XCTAssertNil(defaults.object(forKey: "islandStartedAt"))
        island.setEnabled(true)
        await settle()
        XCTAssertFalse(center.activity === a, "a new one")
        XCTAssertTrue(m.islandEnabled)
        XCTAssertEqual(m.islandState, .showing)
    }

    /// Unpairing: nothing to show any more.
    func testUnpairingEndsIt() async {
        await startInFront()
        let a = center.activity!
        m.unpair()
        await until { !m.isPaired }
        island.sync(now: t0.addingTimeInterval(5))
        await settle()
        XCTAssertTrue(a.ended)
        XCTAssertEqual(m.islandState, .off)
    }

    /// iOS drops a Live Activity from the island after eight hours. Just before, the app in front replaces it; in the
    /// background it can only keep the figures current.
    func testAFreshOneBeforeTheEightHoursAreOver() async {
        await startInFront()
        let first = center.activity!
        let edge = t0.addingTimeInterval(IslandPolicy.islandLifetime - IslandPolicy.renewMargin)
        island.sync(now: edge.addingTimeInterval(-60))
        await settle()
        XCTAssertFalse(first.ended, "still well inside")
        m.appActive = false
        island.sync(now: edge.addingTimeInterval(60))
        await settle()
        XCTAssertFalse(first.ended, "no app starts a Live Activity from the background")
        XCTAssertEqual(first.updates.count, 2, "in the background nothing is replaced")
        m.appActive = true
        let later = edge.addingTimeInterval(61)
        island.sync(now: later)
        await settle()
        XCTAssertTrue(first.ended)
        XCTAssertFalse(center.activity === first, "a new one with the same figures")
        XCTAssertEqual(center.activity?.updates.map(\.status.battery), [50])
        XCTAssertEqual(defaults.object(forKey: "islandStartedAt") as? Date, later, "the next eight hours count from here")
    }

    /// After iOS relaunched the app for a Bluetooth event, it finds the activity that runs and keeps it; its start
    /// time was kept, so the eight hours still count.
    func testAFreshAppFindsTheActivityThatRuns() async {
        await startInFront()
        let a = center.activity!
        let again = IslandStatus(model: m, center: center, defaults: defaults, minUpdateGap: 0.5, heartbeat: false)
        m.appActive = false
        again.sync(now: t0.addingTimeInterval(60))
        await settle()
        XCTAssertTrue(center.activity === a, "no second activity")
        XCTAssertEqual(a.updates.count, 2, "the figures go out once more: what the activity showed was not known")
        let edge = t0.addingTimeInterval(IslandPolicy.islandLifetime - IslandPolicy.renewMargin + 1)
        m.appActive = true
        again.sync(now: edge)
        await settle()
        XCTAssertTrue(a.ended, "nearly out of its eight hours, counted from before the relaunch")
        XCTAssertEqual(center.starts, 2)
    }

    /// Removed from the Lock Screen or dropped after eight hours: nothing runs, and the app in front starts one.
    func testOneThatEndedIsNotUpdated() async {
        await startInFront()
        let a = center.activity!
        await a.end()
        m.appActive = false
        island.sync(now: t0.addingTimeInterval(5))
        await settle()
        XCTAssertEqual(a.updates.count, 1, "nothing goes to an activity that ended")
        XCTAssertEqual(m.islandState, .waiting)
        m.appActive = true
        island.sync(now: t0.addingTimeInterval(6))
        await settle()
        XCTAssertFalse(center.activity === a)
        XCTAssertEqual(m.islandState, .showing)
    }

    func testLiveActivitiesOffInSettings() async {
        pairAndLink()
        m.appActive = true
        center.allowed = false
        island.sync(now: t0)
        await settle()
        XCTAssertNil(center.activity)
        XCTAssertEqual(m.islandState, .offInSettings)
        XCTAssertEqual(center.starts, 0)
    }

    /// iOS refuses a start when too many Live Activities run: said in the Link tab, and not asked for again at once.
    func testARefusedStartIsAskedForAgainLater() async {
        pairAndLink()
        m.appActive = true
        struct TooMany: Error {}
        center.refuseWith = TooMany()
        island.sync(now: t0)
        await settle()
        XCTAssertNil(center.activity)
        XCTAssertEqual(m.islandState, .busy)
        island.sync(now: t0.addingTimeInterval(10))
        await settle()
        XCTAssertEqual(center.starts, 1, "not again within the minute")
        XCTAssertEqual(m.islandState, .busy)
        island.sync(now: t0.addingTimeInterval(IslandPolicy.retryAfter + 1))
        await settle()
        XCTAssertEqual(center.starts, 2)
        XCTAssertNotNil(center.activity)
        XCTAssertEqual(m.islandState, .showing)
    }

    /// The app model itself never starts a real Live Activity in the unit tests or demo mode.
    func testTheAppsOwnCentreOnlyPretends() {
        XCTAssertTrue(m.island.isPretending)
    }
}
