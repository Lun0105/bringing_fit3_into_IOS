// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

@main
struct Fit3LinkApp: App {
    init() {
        // Create the Bluetooth manager right away so iOS state restoration works even when the
        // app is relaunched in the background.
        _ = BandManager.shared
        _ = HealthStore.shared
        CallMonitor.shared.start()
        KeepAlive.shared.startIfEnabled()
        Task { @MainActor in HealthKitExport.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(BandManager.shared)
                .environmentObject(HealthStore.shared)
                .environmentObject(Logbook.shared)
        }
    }
}
