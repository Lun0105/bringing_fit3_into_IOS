// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CallKit

/// Watches the iPhone's calls and makes the band ring.
///
/// iOS does not give third-party apps the caller's name or number, so the band shows a fixed
/// label. Events only arrive while the app is running (see KeepAlive).
final class CallMonitor: NSObject, CXCallObserverDelegate {
    static let shared = CallMonitor()

    static let callerLabel = "iPhone 來電"

    private let observer = CXCallObserver()
    private var ringingCall: UUID?

    func start() {
        observer.setDelegate(self, queue: .main)
    }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let band = BandManager.shared
        let incomingRinging = !call.isOutgoing && !call.hasConnected && !call.hasEnded
        if incomingRinging {
            guard ringingCall == nil else { return }
            ringingCall = call.uuid
            Logbook.shared.add("來電中 → 手環響鈴")
            band.startRinging(name: Self.callerLabel, number: "")
            return
        }
        guard call.uuid == ringingCall, call.hasConnected || call.hasEnded else { return }
        ringingCall = nil
        let answered = call.hasConnected
        Logbook.shared.add(answered ? "來電已接聽" : "來電未接")
        band.endCall(answered: answered)
    }
}
