import SwiftUI

@main
struct WinPadApp: App {
    @StateObject private var jitManager = WinPadJITManager()
    @StateObject private var store = WinPadStore()

    init() {
        _ = winpad_try_increase_memlimit()
    }

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environmentObject(jitManager)
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
