import ActivityKit
import SwiftUI
import WidgetKit

/// The Android phone's signal and battery as a Live Activity. In the Dynamic Island: compact, an antenna per SIM on
/// the left and the battery percentage on the right; touch and hold shows each SIM's bars, name and network; a dot
/// with a battery ring when another app's activity takes the island. On the Lock Screen the same as a card. A tap
/// opens the app's Link tab.
struct PhoneStatusLiveActivity: Widget {
    /// `tether://link`: the app's Link tab, nothing else (ios/Tether/App/TetherApp.swift, Router.open).
    private static let link = URL(string: "tether://link")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PhoneStatusAttributes.self) { context in
            StatusCard(status: context.state, phone: context.attributes.phone, stale: context.isStale)
                .widgetURL(Self.link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Antennas(sims: context.state.sims, link: context.state.link, size: .expanded)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Battery(status: context.state, size: .expanded)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: context.attributes.phone).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        StatusText.link(context.state, stale: context.isStale)
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 5) {
                        ForEach(context.state.sims) { sim in SimRow(sim: sim) }
                    }
                }
            } compactLeading: {
                islandWidth(Antennas(sims: context.state.sims, link: context.state.link, size: .compact))
            } compactTrailing: {
                islandWidth(Battery(status: context.state, size: .compact))
            } minimal: {
                BatteryRing(status: context.state)
            }
            .widgetURL(Self.link)
            .keylineTint(StatusStyle.accent)
        }
    }
}

/// iOS 27 tells an activity that the Dynamic Island is narrow for it (landscape, two activities at once); earlier
/// systems never do. The environment value that says so exists only there, so a reader hands it on through one every
/// system has.
private struct IslandNarrowKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var islandNarrow: Bool {
        get { self[IslandNarrowKey.self] }
        set { self[IslandNarrowKey.self] = newValue }
    }
}

@available(iOS 27, *)
private struct IslandWidth<Content: View>: View {
    @Environment(\.isDynamicIslandLimitedInWidth) private var narrow
    let content: Content
    var body: some View { content.environment(\.islandNarrow, narrow) }
}

@ViewBuilder
private func islandWidth(_ content: some View) -> some View {
    if #available(iOS 27, *) { IslandWidth(content: content) } else { content }
}

/// Where a figure shows; the sizes are the island's (compact regions are about 36 by 28 points).
enum StatusSize {
    case compact, expanded, row, card

    var fontSize: CGFloat {
        switch self {
        case .compact, .row: 12
        case .expanded: 17
        case .card: 20
        }
    }
}

/// The link state; once dimmed as out of date, when the figures were last confirmed instead.
enum StatusText {
    static func link(_ status: PhoneStatus, stale: Bool) -> Text {
        if stale, let updated = status.updated { return Text("Updated \(updated, style: .time)") }
        return Text(name(status.link))
    }

    private static func name(_ link: PhoneStatus.Link) -> LocalizedStringKey {
        switch link {
        case .connected: "Connected"
        case .searching: "Searching…"
        case .connecting: "Connecting…"
        case .bluetoothOff: "Bluetooth is off"
        case .unauthorized: "Bluetooth not allowed"
        }
    }
}

/// The app's look (CONTRIBUTING.md, "Design rules"): the one teal accent, status colours from the palette only.
enum StatusStyle {
    /// The palette of ios/Tether/Resources/Assets.xcassets, copied for this extension.
    static let accent = Color("AccentColor")

    /// Green while charging, red when nearly empty, white otherwise.
    static func battery(_ s: PhoneStatus) -> Color {
        if s.charging { return .green }
        return s.battery <= 15 ? .red : .white
    }

    /// A SIM's antenna by its signal: the accent from three bars, orange (weak) from one, grey without.
    static func signal(_ sim: PhoneStatus.Sim) -> Color {
        guard sim.service else { return .gray }
        return sim.signal >= 3 ? accent : sim.signal >= 1 ? .orange : .gray
    }
}

/// One antenna per SIM (the Link tab's symbol), coloured by its signal. Dimmed while the link is down, as the figures
/// are then only the last ones. Where there is no room, the first SIMs stand for all.
struct Antennas: View {
    let sims: [PhoneStatus.Sim]
    let link: PhoneStatus.Link
    let size: StatusSize
    @Environment(\.islandNarrow) private var limited

    var body: some View {
        Group {
            if size == .expanded, shown.count > 1 {
                VStack(spacing: 2) { ForEach(shown) { antenna($0) } }
            } else {
                HStack(spacing: size == .compact ? 1 : 3) { ForEach(shown) { antenna($0) } }
            }
        }
        .opacity(link == .connected || link == .connecting ? 1 : 0.55)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Signal \(shown.first?.signal ?? 0) of 4"))
    }

    private var shown: [PhoneStatus.Sim] {
        if sims.isEmpty {
            // A status without SIMs: one antenna, with service only while linked.
            return [PhoneStatus.Sim(slot: 0, name: "", signal: 0, service: link == .connected, net: nil, roaming: nil)]
        }
        switch size {
        case .compact: return Array(sims.prefix(limited ? 1 : 2))
        case .expanded: return Array(sims.prefix(2))
        case .card: return Array(sims.prefix(1))
        case .row: return sims
        }
    }

    private func antenna(_ sim: PhoneStatus.Sim) -> some View {
        let on = sim.service && link != .bluetoothOff && link != .unauthorized
        return Image(systemName: on ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
            .font(.system(size: size.fontSize, weight: .semibold))
            .foregroundStyle(StatusStyle.signal(sim))
    }
}

/// The battery symbol and its percentage; only the number where the island is narrow.
struct Battery: View {
    let status: PhoneStatus
    let size: StatusSize
    @Environment(\.islandNarrow) private var limited

    var body: some View {
        HStack(spacing: 2) {
            if !(size == .compact && limited) {
                Image(systemName: status.charging ? "battery.100.bolt" : PhoneStatus.batterySymbol(status.battery)).imageScale(.small)
            }
            Text(verbatim: "\(status.battery)%").monospacedDigit()
        }
        .font(.system(size: size == .expanded ? 14 : size.fontSize, weight: .semibold))
        .foregroundStyle(StatusStyle.battery(status))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(status.charging ? "Battery \(status.battery) percent, charging" : "Battery \(status.battery) percent"))
    }
}

/// The battery as a ring when the island has room for no more than a dot.
struct BatteryRing: View {
    let status: PhoneStatus

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.25), lineWidth: 3)
            Circle().trim(from: 0, to: Double(min(100, max(0, status.battery))) / 100)
                .stroke(StatusStyle.battery(status), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 18, height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Battery \(status.battery) percent"))
    }
}

/// Four bars, as the app's status strip draws them.
struct SignalBars: View {
    let level: Int
    let lit: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < level && lit ? StatusStyle.accent : Color.white.opacity(0.25))
                    .frame(width: 3, height: CGFloat(4 + i * 2))
            }
        }
        .accessibilityHidden(true)
    }
}

/// One SIM in the expanded island and on the Lock Screen card: antenna, bars, name, network, roaming.
struct SimRow: View {
    let sim: PhoneStatus.Sim

    var body: some View {
        HStack(spacing: 6) {
            Antennas(sims: [sim], link: .connected, size: .row)
            SignalBars(level: sim.signal, lit: sim.service)
            if sim.name.isEmpty { Text("SIM \(sim.slot + 1)") } else { Text(verbatim: sim.name) }
            Spacer(minLength: 8)
            if sim.service {
                if let net = sim.net, !net.isEmpty { Text(verbatim: net).fontWeight(.semibold) }
                if sim.roaming == true { Text(verbatim: "R").fontWeight(.bold).foregroundStyle(.orange) }
            } else {
                Text("No service").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Signal \(sim.signal) of 4"))
    }
}

/// The Lock Screen card, and the banner on devices without a Dynamic Island.
struct StatusCard: View {
    let status: PhoneStatus
    let phone: String
    let stale: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Antennas(sims: status.sims, link: status.link, size: .card)
                .frame(width: 38, height: 38)
                .background(StatusStyle.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: phone).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Battery(status: status, size: .card)
                }
                StatusText.link(status, stale: stale)
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                if !status.sims.isEmpty {
                    VStack(spacing: 3) { ForEach(status.sims) { SimRow(sim: $0) } }
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
        .activitySystemActionForegroundColor(.white)
        .opacity(stale ? 0.6 : 1)
    }
}
