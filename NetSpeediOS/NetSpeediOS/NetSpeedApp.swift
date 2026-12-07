import SwiftUI

@main
struct NetSpeedApp: App {
    @StateObject private var monitor = NetworkMonitor.shared
    @StateObject private var liveManager = LiveActivityManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    startServices()
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        // 回前台时补一次：保活若掉了就重起，灵动岛若没了就重开
                        startServices()
                    }
                }
        }
    }

    private func startServices() {
        NetworkMonitor.shared.start()
        DeviceInfo.shared.start()
        if KeepAliveManager.shared.isEnabled {
            KeepAliveManager.shared.start()
        }
        if LiveActivityManager.shared.isEnabled {
            LiveActivityManager.shared.startIfNeeded()
        }
    }
}
