import SwiftUI

@main
struct WinPadApp: App {
    @StateObject private var jitManager = WinPadJITManager()
    @StateObject private var store = WinPadStore()
    @StateObject private var osDownloader = WinPadOSDownloader()

    init() {
        _ = winpad_try_increase_memlimit()
    }

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environmentObject(jitManager)
                .environmentObject(store)
                .environmentObject(osDownloader)
                .preferredColorScheme(.dark)
        }
    }
}
