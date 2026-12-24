import ActivityKit
import Foundation

/// The Android phone's figures as the Dynamic Island and the Lock Screen show them: a Live Activity. The app decides
/// what to show and starts, updates and ends the activity (`App/IslandStatus.swift`); the widget extension
/// (`ios/TetherWidgets`) draws it. This file belongs to both targets, so it imports nothing else.
struct PhoneStatus: Codable, Hashable {
    enum Link: Int, Codable, Hashable {
        case connected, searching, connecting, bluetoothOff, unauthorized
    }

    struct Sim: Codable, Hashable, Identifiable {
        var slot: Int
        /// The SIM's own name ("Personal"); empty when it has none.
        var name: String
        /// 0 to 4 bars; 0 without service.
        var signal: Int
        var service: Bool
        /// The network as the phone names it ("5G", "LTE+", "H+").
        var net: String?
        var roaming: Bool?

        var id: Int { slot }
    }

    var link: Link = .searching
    var battery: Int = 0
    var charging = false
    var sims: [Sim] = []
    /// When the app last confirmed these figures (nil: a status read from disk after a relaunch).
    var updated: Date? = nil

    /// The battery symbol that goes with a percentage, as the app's status strip and the Lock Screen card show it.
    static func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: "battery.0"
        case ..<38: "battery.25"
        case ..<63: "battery.50"
        case ..<88: "battery.75"
        default: "battery.100"
        }
    }
}

/// `PhoneStatus` as a Live Activity. The phone the figures belong to is fixed while one runs: another phone gets
/// another activity.
@available(iOS 16.2, *)
struct PhoneStatusAttributes: ActivityAttributes {
    typealias ContentState = PhoneStatus
    /// The Android phone's name.
    var phone: String
}
