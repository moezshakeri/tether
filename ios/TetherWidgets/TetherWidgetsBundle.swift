import SwiftUI
import WidgetKit

/// The widget extension holds one thing: the Live Activity of the Android phone's status (the Dynamic Island and the
/// Lock Screen card). The app starts and updates it (`ios/Tether/App/IslandStatus.swift`).
@main
struct TetherWidgetsBundle: WidgetBundle {
    var body: some Widget {
        PhoneStatusLiveActivity()
    }
}
