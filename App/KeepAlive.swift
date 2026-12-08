// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import AVFoundation

/// Optional "keep running in the background" switch.
///
/// iOS suspends the app in the background; CallKit's CXCallObserver only reports calls while the
/// app is actually running, so without this the band would not ring for incoming calls.
/// Playing inaudible silence (mixed with other audio) keeps the app alive. It costs some battery,
/// so it is off by default. This technique is fine for a personal sideloaded app but would not
/// pass App Store review.
final class KeepAlive {
    static let shared = KeepAlive()

    private var player: AVAudioPlayer?
    private var observing = false
    private let key = "keepAlive.enabled"

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            newValue ? start() : stop()
        }
    }

    var isRunning: Bool { player?.isPlaying == true }

    func startIfEnabled() { if enabled { start() } }

    private func start() {
        observeInterruptions()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if player == nil {
                let p = try AVAudioPlayer(data: Self.silentWav())
                p.numberOfLoops = -1
                p.volume = 0
                player = p
            }
            player?.play()
            Logbook.shared.add("背景保持：已啟動")
        } catch {
            Logbook.shared.add("背景保持：啟動失敗 \(error.localizedDescription)")
        }
    }

    private func stop() {
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        Logbook.shared.add("背景保持：已停止")
    }

    private func observeInterruptions() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.enabled,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            // A phone call or another app interrupted our silent audio: resume afterwards.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.start() }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            self?.player = nil
            self?.startIfEnabled()
        }
    }

    /// One second of 8 kHz, 16-bit mono silence as a WAV file.
    private static func silentWav() -> Data {
        let sampleRate: UInt32 = 8000
        let dataSize = sampleRate * 2
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataSize)
        d.append(Data(count: Int(dataSize)))
        return d
    }
}
