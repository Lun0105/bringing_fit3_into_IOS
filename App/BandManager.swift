// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Owns the CoreBluetooth connection and speaks Samsung's SAP protocol to the Galaxy Fit3.
// Connection/setup flow follows GokulArumugam/Fit3Bridge (verified on iPhone 17 / iOS 27),
// the Health exchange follows yuriyurin/Fit3-App (verified on Android). Everything runs on main.
import Foundation
import CoreBluetooth
import Combine
import UIKit
import Fit3Kit

enum BandUUID {
    static let service = CBUUID(string: "00001A1A-0000-1000-8000-00805F9B34FB")
    static let notify = CBUUID(string: "797AE4E9-2E58-4FE8-B48D-B5C79599FB9B")
    static let write = CBUUID(string: "63E30BAD-4206-4596-839F-E47CBF7A4B5D")
}

struct DiscoveredBand: Identifiable {
    let id: UUID
    let name: String
    var rssi: Int
    let peripheral: CBPeripheral
}

/// Source app of a forwarded notification (chosen in the Shortcuts action).
enum ForwardedApp: String, CaseIterable {
    case messages, mail, other, test

    var displayName: String {
        switch self {
        case .messages: return "訊息"
        case .mail: return "郵件"
        case .other: return "通知"
        case .test: return "Fit3 Link"
        }
    }
    /// The band shows notifications grouped by this id (any stable number >= 20 works).
    var appId: Int {
        switch self {
        case .messages: return 20
        case .mail: return 21
        case .other: return 22
        case .test: return 23
        }
    }
    var packageName: String {
        switch self {
        case .messages: return "com.apple.MobileSMS"
        case .mail: return "com.apple.mobilemail"
        case .other: return "com.fit3link.other"
        case .test: return "com.fit3link.test"
        }
    }
    var category: String? {
        switch self {
        case .messages: return "msg"
        case .mail: return "email"
        case .other, .test: return nil
        }
    }
}

struct OutgoingNotification {
    var app: ForwardedApp
    var title: String
    var body: String
    /// App name from the Shortcuts action (e.g. "LINE"); nil uses the source app's name.
    var appName: String? = nil
    var created = Date()
}

final class BandManager: NSObject, ObservableObject {
    static let shared = BandManager()

    enum Phase: String {
        case bluetoothOff = "藍牙未開啟"
        case unauthorized = "沒有藍牙權限"
        case noBand = "尚未選擇手環"
        case scanning = "搜尋中…"
        case connecting = "等待手環（請放在手機旁）…"
        case discovering = "開啟手環服務…"
        case handshake = "與手環交握中…"
        case settingUp = "設定手環中…"
        case ready = "已連線"
    }

    // MARK: Published UI state
    @Published private(set) var phase: Phase = .noBand
    @Published private(set) var discovered: [DiscoveredBand] = []
    @Published private(set) var bandName: String?
    @Published private(set) var softwareVersion: String?
    @Published private(set) var battery: BatteryCodec.Reading?
    @Published private(set) var lastResult = ""
    @Published private(set) var healthStatus = ""
    @Published private(set) var faces: [WatchFaceCodec.Face] = []
    @Published private(set) var facesLoading = false
    @Published private(set) var facePending: WatchFaceCodec.Face?
    @Published private(set) var faceStatus = ""

    var isReady: Bool { phase == .ready && notificationsReady }
    var hasSavedBand: Bool { savedPeripheralId != nil }

    // MARK: Bluetooth
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var generation = 0
    private var subscribeAttempts = 0

    // MARK: SAP session
    private let reassembler = SapReassembler()
    private var transportMtu = 0
    private var sapReady = false
    private var gotSapReply = false
    private var notificationsReady = false
    private var assumedSession = false

    private enum SetupStage { case idle, waitInfo, waitDevice, waitSettings, waitAgreement, complete }
    private var setupStage: SetupStage = .idle

    // MARK: Write queue
    private var writeQueue: [[UInt8]] = []
    private var writeBusy = false
    private var writeToken = 0

    // MARK: Notifications
    private var outbox: [(OutgoingNotification, (String) -> Void)] = []
    private enum AckResult { case accepted, rejected, connectionLost }
    private var ackHandlers: [Int32: (AckResult) -> Void] = [:]

    // MARK: Notification icons
    private let icons = NotificationIconStore.shared
    /// The band's icon format from its capability answer (0 = none known).
    private var iconFormat = 0
    /// Icons announced as new in this connection.
    private var syncedIcons = Set<String>()
    private let iconSender = NotificationIconSender()

    // MARK: Calls
    private(set) var callRinging = false
    private var lastCaller = (name: "", number: "")

    // MARK: Health
    private let largeData = HealthLargeDataReceiver()
    private var healthCapabilityReady = false
    private var faceRequestToken = 0
    private var healthProbePending = false
    private var pendingHealthRequestAt: Date?
    private var healthTimer: Timer?

    private let log = Logbook.shared
    private let defaults = UserDefaults.standard

    private var savedPeripheralId: UUID? {
        get { defaults.string(forKey: "band.peripheralId").flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: "band.peripheralId") }
    }

    private var storedTransportMtu: Int {
        get { defaults.integer(forKey: "band.transportMtu") }
        set { defaults.set(newValue, forKey: "band.transportMtu") }
    }

    private func nextNotificationSequence() -> Int32 {
        var value = Int32(truncatingIfNeeded: defaults.integer(forKey: "band.notificationSequence"))
        value = value <= 0 || value >= Int32.max - 1 ? 1 : value + 1
        defaults.set(Int(value), forKey: "band.notificationSequence")
        return value
    }

    private func nextHealthSequence() -> Int {
        var value = defaults.integer(forKey: "band.healthSequence")
        value = (value < 10_000 || value >= 0xffff) ? 10_001 : value + 1
        defaults.set(value, forKey: "band.healthSequence")
        return value
    }

    // MARK: Lifecycle

    override init() {
        super.init()
        icons.iconDidChange = { [weak self] url in self?.syncedIcons.remove(url) }
        bandName = defaults.string(forKey: "band.name")
        softwareVersion = defaults.string(forKey: "band.softwareVersion")
        central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "Fit3LinkCentral",
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.syncTime()
        }
        center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.syncTime()
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.requestBattery()
            self?.requestHealthSync()
        }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.requestHealthSync()
        }
    }

    // MARK: Public API

    func startScan() {
        guard central.state == .poweredOn else { log.add("藍牙未開啟，無法搜尋"); return }
        discovered = []
        // A band already connected to iOS may not be advertising.
        for p in central.retrieveConnectedPeripherals(withServices: [BandUUID.service]) {
            discovered.append(DiscoveredBand(id: p.identifier, name: p.name ?? "Galaxy Fit3", rssi: 0, peripheral: p))
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        if peripheral == nil { phase = .scanning }
        log.add("開始搜尋手環…")
    }

    func stopScan() {
        if central.isScanning { central.stopScan() }
        if phase == .scanning { phase = hasSavedBand ? .connecting : .noBand }
    }

    func choose(_ band: DiscoveredBand) {
        stopScan()
        disconnect(forget: true)
        savedPeripheralId = band.id
        bandName = band.name
        defaults.set(band.name, forKey: "band.name")
        storedTransportMtu = 0
        log.add("選擇 \(band.name)（\(band.id)）")
        connect(band.peripheral)
    }

    func forgetBand() {
        disconnect(forget: true)
        savedPeripheralId = nil
        bandName = nil
        softwareVersion = nil
        battery = nil
        storedTransportMtu = 0
        defaults.removeObject(forKey: "band.name")
        defaults.removeObject(forKey: "band.softwareVersion")
        phase = .noBand
        log.add("已忘記手環")
    }

    func reconnect() {
        guard let p = peripheral ?? savedPeripheral() else { return }
        log.add("手動重新連線")
        disconnect(forget: false)
        connect(p)
    }

    func syncTime() {
        guard sapReady else { return }
        send(service: SapService.oobe, OobeCodec.initSettingsRequest(
            date: Date(), timeZone: .current, localeId: currentLocaleId(), hour24: uses24HourClock()))
        lastResult = "已同步時間"
    }

    func requestBattery() {
        guard sapReady else { return }
        send(service: SapService.settings, BatteryCodec.request)
    }

    func sendTestNotification() {
        enqueue(OutgoingNotification(app: .test, title: "來自 iPhone 的測試",
                                     body: "看到這則訊息，代表 Fit3 Link 運作正常 🎉")) { [weak self] result in
            self?.lastResult = result
        }
    }

    // MARK: Removing notifications from the band

    /// Notifications on the band: (sequence, app name in lower case), oldest first. Kept across
    /// launches so that a notification sent before a restart can still be removed.
    private var sentNotifications: [(sequence: Int32, app: String)] {
        get {
            (defaults.array(forKey: "notify.sent") as? [[String: Any]] ?? []).compactMap { item in
                guard let s = item["s"] as? Int, let a = item["a"] as? String else { return nil }
                return (Int32(truncatingIfNeeded: s), a)
            }
        }
        set {
            defaults.set(newValue.suffix(200).map { ["s": Int($0.sequence), "a": $0.app] as [String: Any] }, forKey: "notify.sent")
        }
    }

    /// Removes this app's notifications from the band (all notifications when `appName` is nil).
    /// The band is not waited for: old notifications are not worth queueing.
    @discardableResult
    func clearNotifications(appName: String?) -> String {
        let result = removeNotifications(appName: appName)
        lastResult = result
        return result
    }

    private func removeNotifications(appName: String?) -> String {
        guard isReady else { return "手環未連線，沒有清除" }
        guard let name = NotificationIconStore.clean(appName) else {
            // The single "clear all" message alone did nothing on a Fit3 (2026-12-12), so every
            // recent sequence is deleted one by one, including notifications sent before the
            // sequences were remembered (they are numbered one after another).
            let current = Int32(truncatingIfNeeded: defaults.integer(forKey: "band.notificationSequence"))
            let sequences: [Int32] = current > 0 ? Array((max(1, current - 99)...current).reversed()) : []
            let gen = generation
            for (batch, start) in stride(from: 0, to: sequences.count, by: 10).enumerated() {
                let chunk = Array(sequences[start..<min(start + 10, sequences.count)])
                after(0.1 * Double(batch), gen) { me in
                    for s in chunk {
                        // Only the first one is written to the log, with its bytes.
                        me.send(service: SapService.notifications, NotificationCodec.deleteFromMobile(sequence: s),
                                logged: s == sequences.first)
                    }
                }
            }
            after(0.1 * Double((sequences.count + 9) / 10), gen) { me in
                me.send(service: SapService.notifications, NotificationCodec.clearAllFromMobile)
            }
            sentNotifications = []
            let result = sequences.isEmpty ? "還沒有送過通知到手環"
                : "已送出刪除最近 \(sequences.count) 則通知（#\(sequences.last ?? 0)–#\(current)）的指令"
            log.add(result)
            return result
        }
        let key = name.lowercased()
        let matching = sentNotifications.filter { $0.app == key }
        for item in matching {
            send(service: SapService.notifications, NotificationCodec.deleteFromMobile(sequence: item.sequence))
        }
        sentNotifications.removeAll { $0.app == key }
        let result = matching.isEmpty ? "手環上沒有 \(name) 的通知" : "已清除手環上 \(name) 的 \(matching.count) 則通知"
        log.add(result)
        return result
    }

    private func handleBandNotificationCommand(_ command: NotificationCodec.BandCommand) {
        switch command {
        case .deleted(let sequence):
            sentNotifications.removeAll { $0.sequence == sequence }
            log.add("手環上刪除了一則通知（#\(sequence)）")
        case .clearedAll:
            sentNotifications = []
            log.add("手環上清除了所有通知")
        }
    }

    /// Rings the band for 10 seconds, then turns it into a missed call.
    func sendTestCall() {
        guard sapReady else { lastResult = "手環尚未連線"; return }
        startRinging(name: "測試來電", number: "")
        lastResult = "手環響鈴 10 秒…"
        after(10, generation) { me in
            guard me.callRinging else { return }
            me.endCall(answered: false)
            me.lastResult = "測試來電結束（未接）"
        }
    }

    /// Queues a notification; delivery waits up to 2 minutes for the band to be ready.
    func enqueue(_ notification: OutgoingNotification, completion: @escaping (String) -> Void = { _ in }) {
        outbox.removeAll { item in
            let expired = Date().timeIntervalSince(item.0.created) > 120
            if expired { item.1("逾時：手環 2 分鐘內都沒連上") }
            return expired
        }
        if outbox.count >= 20 { outbox.removeFirst().1("已丟棄：排隊的通知太多") }
        outbox.append((notification, completion))
        if isReady { flushOutbox() } else {
            log.add("通知排隊中，等待手環連線")
            ensureConnecting()
        }
    }

    /// For the Shortcuts action: waits for delivery (or the timeout) and returns a readable result.
    @MainActor
    func deliver(_ notification: OutgoingNotification, timeout: TimeInterval = 25) async -> String {
        await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            var finished = false
            func finish(_ result: String) {
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }
            enqueue(notification) { finish($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                finish("手環暫時連不上，會在 2 分鐘內持續重試")
            }
        }
    }

    // MARK: Calls (service 3)

    /// Puts the sender (the notification title) in front of the text and uses the app's name as
    /// the title, because the band groups notifications by app and shows the first one's title for
    /// the whole group. On by default.
    var prefixSender: Bool {
        get { defaults.object(forKey: "notify.prefixSender") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "notify.prefixSender") }
    }

    /// Asks the band to ring even while its Do Not Disturb is on (contact packet parameter 9).
    /// What the band does with it is not verified yet.
    var ringDuringDoNotDisturb: Bool {
        get { defaults.bool(forKey: "call.dndException") }
        set { defaults.set(newValue, forKey: "call.dndException") }
    }

    /// Makes the band ring continuously until `endCall`.
    func startRinging(name: String, number: String, dndException: Bool? = nil) {
        guard sapReady else {
            log.add("來電時手環未連線，略過")
            return
        }
        lastCaller = (name, number)
        callRinging = true
        send(service: SapService.call, CallCodec.enableNotification(true))
        let exception = dndException ?? ringDuringDoNotDisturb
        send(service: SapService.call, CallCodec.contactPacket(name: name, number: number,
                                                               dndException: exception))
        send(service: SapService.call, CallCodec.state(.ringing))
    }

    /// Stops ringing. An unanswered call also leaves a missed-call entry on the band.
    func endCall(answered: Bool) {
        guard callRinging else { return }
        callRinging = false
        guard sapReady else { return }
        let gen = generation
        if answered {
            send(service: SapService.call, CallCodec.state(.offhook))
            after(2, gen) { $0.send(service: SapService.call, CallCodec.state(.idle)) }
        } else {
            send(service: SapService.call, CallCodec.state(.idle))
            let caller = lastCaller
            after(2, gen) { $0.send(service: SapService.call, CallCodec.missedCallPacket(name: caller.name, number: caller.number)) }
        }
    }

    // MARK: Alarm (rings like a call)

    private var alarmToken = 0
    private var alarmRinging = false

    /// For the Shortcuts action: rings the band like an incoming call labelled `label`, until
    /// `stopAlarm`, a press on the band, or `seconds`. No missed call is left. Waits up to
    /// 20 seconds for the band to connect.
    @MainActor
    func ringAlarm(label: String, seconds: Int) async -> String {
        if phase != .ready || !sapReady {
            ensureConnecting()
            var waited = 0
            while (phase != .ready || !sapReady) && waited < 40 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                waited += 1
            }
            guard phase == .ready, sapReady else { return "手環沒有連線，無法響鈴" }
        }
        alarmToken += 1
        let token = alarmToken
        alarmRinging = true
        // An alarm should wake you, so it always asks to ring through Do Not Disturb.
        startRinging(name: label, number: "", dndException: true)
        log.add("鬧鐘響鈴：\(label)（最多 \(seconds) 秒）")
        after(TimeInterval(seconds), generation) { me in
            guard me.alarmToken == token else { return }
            me.stopAlarm()
        }
        return "手環開始響鈴（最多 \(seconds) 秒）"
    }

    /// Stops the alarm ringing, without a missed-call entry.
    @discardableResult
    func stopAlarm() -> String {
        alarmToken += 1
        guard alarmRinging else { return "手環沒有在響鈴" }
        alarmRinging = false
        if callRinging {
            callRinging = false
            if sapReady { send(service: SapService.call, CallCodec.state(.idle)) }
        }
        log.add("鬧鐘停止響鈴")
        return "手環已停止響鈴"
    }

    private func handleCallAction(_ action: CallCodec.BandAction) {
        log.add("手環來電按鈕：\(action)")
        switch action {
        case .reject, .rejectWithMessage:
            // iOS does not let apps decline calls; at least stop the band ringing.
            if callRinging {
                callRinging = false
                send(service: SapService.call, CallCodec.state(.idle))
            }
            if alarmRinging {
                alarmRinging = false
                alarmToken += 1
                lastResult = "已在手環上停止鬧鐘"
                return
            }
            lastResult = "iPhone 不允許從手環拒接，已讓手環停止響鈴"
        case .silence:
            lastResult = "已在手環上靜音"
        default:
            break
        }
    }

    // MARK: Watch faces (service 6)

    /// Asks the band for its installed faces. Only installed faces can be selected over BLE.
    func loadWatchFaces() {
        guard sapReady, setupStage == .complete else {
            faceStatus = "請先連線手環"
            return
        }
        faceRequestToken += 1
        let token = faceRequestToken
        facesLoading = true
        faceStatus = ""
        send(service: SapService.watchface, WatchFaceCodec.allFacesInfoRequest)
        let gen = generation
        after(3, gen) { me in
            // Some firmware may only answer the plain list request.
            guard me.facesLoading, me.faceRequestToken == token else { return }
            me.send(service: SapService.watchface, WatchFaceCodec.installedFacesRequest)
        }
        after(8, gen) { me in
            guard me.facesLoading, me.faceRequestToken == token else { return }
            me.facesLoading = false
            me.faceStatus = "手環沒有回傳錶面清單"
        }
    }

    func selectWatchFace(_ face: WatchFaceCodec.Face) {
        guard sapReady, setupStage == .complete else {
            faceStatus = "請先連線手環"
            return
        }
        guard facePending == nil, faces.contains(face) else { return }
        guard let packet = WatchFaceCodec.setCurrentFaceRequest(face) else {
            faceStatus = "這個錶面無法從 App 切換，請在手環上長按錶面來切換"
            return
        }
        facePending = face
        faceStatus = "正在切換錶面…"
        send(service: SapService.watchface, packet)
        let gen = generation
        after(8, gen) { me in
            guard me.facePending == face else { return }
            me.facePending = nil
            me.faceStatus = "手環沒有確認切換"
        }
    }

    private func handleWatchFace(_ message: [UInt8]) {
        if let info = WatchFaceCodec.parseAllFacesInfo(message) {
            faces = info.faces
            facesLoading = false
            faceRequestToken += 1
        } else if let list = WatchFaceCodec.parseInstalledFaces(message) {
            faces = list
            facesLoading = false
            faceRequestToken += 1
        } else if let selected = WatchFaceCodec.parseSetCurrentFaceResponse(message) {
            guard let pending = facePending,
                  pending.wireId == selected.wireId, pending.sampler == selected.sampler else { return }
            facePending = nil
            faceStatus = "已切換錶面"
            log.add("已切換錶面：\(pending.faceId)")
            let gen = generation
            after(0.35, gen) { $0.loadWatchFaces() }   // confirm with a fresh list
        } else if let header = SAHeader(message), header.type == SAHeader.response, facesLoading {
            if header.id == 0 {
                // Full info not understood: try the plain list instead.
                send(service: SapService.watchface, WatchFaceCodec.installedFacesRequest)
            } else if header.id == 1 {
                facesLoading = false
                faceRequestToken += 1
                faceStatus = "手環回傳的錶面清單格式無法辨識（請分享紀錄）"
            }
        }
    }

    // MARK: Health (service 10)

    /// Starts (or continues) a health data exchange.
    func requestHealthSync() {
        guard sapReady, setupStage == .complete else { return }
        if healthCapabilityReady {
            beginHealthDataRequest()
        } else if !healthProbePending {
            healthProbePending = true
            healthStatus = "正在與手環建立健康資料通道…"
            send(service: SapService.health, HealthCodec.hostCapabilityProbe)
            let gen = generation
            after(45, gen) { me in
                guard !me.healthCapabilityReady, me.healthProbePending else { return }
                me.healthProbePending = false
                me.healthStatus = "手環沒有回應健康資料請求，稍後會再試"
            }
        }
    }

    private func beginHealthDataRequest() {
        guard sapReady, healthCapabilityReady else { return }
        // Do not restart an exchange that is still running.
        if let at = pendingHealthRequestAt, Date().timeIntervalSince(at) < 45 { return }
        pendingHealthRequestAt = Date()
        healthStatus = "正在向手環要求健康資料…"
        send(service: SapService.health, HealthCodec.requestData(sequence: nextHealthSequence(), now: Date()))
    }

    private func handleHealth(_ message: [UInt8]) {
        var payload = message
        var transportAck: [UInt8]?
        if let chunk = largeData.accept(message) {
            guard let complete = chunk.payload else {
                if let reply = chunk.reply { send(service: SapService.health, reply) }   // NACK
                return
            }
            payload = complete
            transportAck = chunk.reply
        }

        let incoming = HealthCodec.handle(payload)
        if incoming.event == .syncData {
            // Sleep arrives only once, so it is kept as received before anything else can fail.
            SleepArchive.shared.add(payload)
            let type = HealthCodec.dataType(payload)
            log.add("健康資料（\(HealthCodec.dataTypeName(type))）：解析出 \(incoming.records.count) 筆")
            if incoming.records.isEmpty, let type, HealthCodec.decodedDataTypes.contains(type) {
                // Kept whole so that a layout the parser does not know can be studied later.
                log.add("⚠️ 這筆\(HealthCodec.dataTypeName(type))資料無法解析，完整內容：\(payload.hex)")
                HealthCapture.shared.add("SYNC_DATA type=\(type) undecoded", payload)
            } else if let type, !HealthCodec.decodedDataTypes.contains(type) {
                HealthCapture.shared.add("SYNC_DATA type=\(type)", payload)
                log.add("已保存未解析的健康資料（\(HealthCodec.dataTypeName(type))，\(payload.count) bytes）")
            }
            do {
                try HealthStore.shared.persist(incoming.records)
            } catch {
                // Not acknowledged: the band keeps the data and sends it again later.
                log.add("⚠️ 健康資料無法儲存：\(error.localizedDescription)")
                healthStatus = "健康資料無法儲存，稍後會重試"
                return
            }
            pendingHealthRequestAt = nil
            healthStatus = "已同步健康資料（\(Self.timeFormatter.string(from: Date()))）"
        } else if incoming.event == .wearableMessage || incoming.event == .other {
            HealthCapture.shared.add(incoming.event == .wearableMessage ? "WEARABLE_MESSAGE" : "OTHER", payload)
            log.add("已保存未解析的健康訊息（\(payload.count) bytes）")
        }
        if let ack = transportAck { send(service: SapService.health, ack) }
        if let reply = incoming.reply { send(service: SapService.health, reply) }

        switch incoming.event {
        case .gmCapabilityRequest:
            let gen = generation
            after(0.65, gen) { $0.requestHealthSync() }
        case .wearableCapabilityRequest where incoming.reply != nil:
            healthCapabilityReady = true
            healthProbePending = false
            let gen = generation
            after(0.25, gen) { $0.beginHealthDataRequest() }
        default:
            break
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    // MARK: Notifications (service 7)

    private func show(_ n: OutgoingNotification, completion: ((String) -> Void)? = nil) {
        guard isReady else {
            enqueue(n) { completion?($0) }
            return
        }
        let sequence = nextNotificationSequence()
        let identity = icons.identity(for: n)
        var iconURL: String?
        var inlineIcon: [UInt8]?
        var iconIsNew = false
        if icons.enabled {
            if [2, 3, 5].contains(iconFormat) {
                // The band asks for the picture itself (message 3) when it needs it.
                iconURL = identity.iconURL
                iconIsNew = syncedIcons.insert(identity.iconURL).inserted
            } else if iconFormat == 1 {
                inlineIcon = NotificationIconCodec.encode(rgba: icons.rgba(for: identity, size: 35), size: 35, format: 1)
            }
        }
        let packet = NotificationCodec.newNotification(
            sequence: sequence, title: n.title, text: n.body, appName: identity.name,
            packageName: identity.packageName, when: n.created, appId: identity.appId, category: n.app.category,
            iconUrl: iconURL, iconBinary: inlineIcon, iconNewlyAdded: iconIsNew)
        send(service: SapService.notifications, packet)
        sentNotifications.append((sequence, identity.name.lowercased()))
        let label = "\(identity.name)：\(n.title == identity.name ? n.body : n.title)"
        var done = false
        ackHandlers[sequence] = { [weak self] ack in
            done = true
            let result: String
            switch ack {
            case .accepted: result = "已顯示在手環上 – \(label)"
            case .rejected: result = "手環拒絕了通知 – \(label)"
            case .connectionLost: result = "傳送中斷線 – \(label)"
            }
            self?.log.add(result)
            completion?(result)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard !done, self?.ackHandlers.removeValue(forKey: sequence) != nil else { return }
            let result = "已送出（手環未回覆確認）– \(label)"
            self?.log.add(result)
            completion?(result)
        }
    }

    // MARK: Notification icons

    /// The band asks for an app icon it was told about in a notification.
    private func answerIconRequest(url: String, size: Int) {
        var image: [UInt8] = []
        if let identity = icons.identity(forURL: url) {
            image = NotificationIconCodec.encode(rgba: icons.rgba(for: identity, size: size), size: size,
                                                 format: iconFormat) ?? []
            log.add("手環要求 \(identity.name) 的圖示（\(size)px）")
        } else {
            log.add("手環要求未知的圖示 \(url)")
        }
        let response = NotificationIconCodec.response(url: url, image: image, size: size)
        if !image.isEmpty && response.count > NotificationIconCodec.directLimit {
            handleIconUpdate(iconSender.enqueue(key: url, payload: response))
        } else {
            send(service: SapService.notifications, response)
        }
    }

    private func handleIconUpdate(_ update: NotificationIconSender.Update) {
        if update.acceptedKey != nil { log.add("手環已收到圖示") }
        if let key = update.failedKey {
            log.add("⚠️ 圖示傳送失敗")
            syncedIcons.remove(key)
        }
        guard let batch = update.batch else { return }
        for packet in batch.packets { send(service: SapService.notifications, packet, logged: false) }
        log.add("TX 通知 圖示 \(batch.packets.count) 段")
        let gen = generation
        after(45, gen) { me in
            guard me.iconSender.isCurrent(batch.version) else { return }
            me.handleIconUpdate(me.iconSender.timeout(batch.version))
        }
    }

    private func flushOutbox() {
        guard isReady, !outbox.isEmpty else { return }
        let pending = outbox
        outbox.removeAll()
        for (n, completion) in pending { show(n, completion: completion) }
    }

    // MARK: Connection management

    private func savedPeripheral() -> CBPeripheral? {
        guard let id = savedPeripheralId else { return nil }
        return central.retrievePeripherals(withIdentifiers: [id]).first
    }

    private func ensureConnecting() {
        guard central.state == .poweredOn else { return }
        if let p = peripheral {
            if p.state == .disconnected { connect(p) }
        } else if let p = savedPeripheral() {
            connect(p)
        }
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        phase = .connecting
        // A pending connect never times out on iOS (also in the background): it completes
        // whenever the band comes back in range.
        central.connect(p, options: nil)
        log.add("連線到 \(p.name ?? p.identifier.uuidString)…")
    }

    private func resetSession() {
        generation += 1
        reassembler.reset()
        largeData.reset()
        transportMtu = 0
        sapReady = false
        gotSapReply = false
        notificationsReady = false
        assumedSession = false
        setupStage = .idle
        writeQueue.removeAll()
        writeBusy = false
        writeToken += 1
        subscribeAttempts = 0
        healthCapabilityReady = false
        faceRequestToken += 1
        facesLoading = false
        facePending = nil
        faces = []
        healthProbePending = false
        pendingHealthRequestAt = nil
        callRinging = false
        alarmRinging = false
        syncedIcons.removeAll()
        iconSender.reset()
        for handler in ackHandlers.values { handler(.connectionLost) }
        ackHandlers.removeAll()
    }

    private func disconnect(forget: Bool) {
        resetSession()
        if let p = peripheral, p.state != .disconnected { central.cancelPeripheralConnection(p) }
        writeChar = nil
        notifyChar = nil
        if forget { peripheral = nil }
    }

    /// Something went wrong mid-session: drop the link; didDisconnect reconnects.
    private func fail(_ reason: String) {
        log.add("⚠️ \(reason) – 重新連線")
        guard let p = peripheral else { return }
        resetSession()
        central.cancelPeripheralConnection(p)
    }

    // MARK: SAP transport

    /// Largest frame per write. Prefer frames that fit one ATT packet (as the Android app does with
    /// its 517-byte MTU); only on a very small MTU fall back to iOS long writes.
    private func maxFrameLength(_ p: CBPeripheral) -> Int {
        let single = p.maximumWriteValueLength(for: .withoutResponse)
        return single >= 100 ? single : p.maximumWriteValueLength(for: writeType)
    }

    private func send(service: Int, _ message: [UInt8], logged: Bool = true) {
        guard sapReady, let p = peripheral else { return }
        do {
            let frames = try SapCodec.encodeMessage(service: service, message: message,
                                                    transportMtu: transportMtu, maxFrame: maxFrameLength(p))
            if logged { log.add("TX \(SapService.name(service)) \(preview(message))") }
            writeQueue.append(contentsOf: frames)
            pump()
        } catch {
            log.add("編碼失敗：\(error)")
        }
    }

    private func writeRaw(_ bytes: [UInt8]) {
        writeQueue.append(bytes)
        pump()
    }

    private func pump() {
        guard !writeBusy, !writeQueue.isEmpty, let p = peripheral, let c = writeChar, p.state == .connected else { return }
        if writeType == .withoutResponse && !p.canSendWriteWithoutResponse { return }  // peripheralIsReady resumes
        let bytes = writeQueue.removeFirst()
        writeBusy = true
        writeToken += 1
        let token = writeToken
        p.writeValue(Data(bytes), for: c, type: writeType)
        let delay: TimeInterval = writeType == .withResponse ? 8 : 0.08
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.writeBusy, self.writeToken == token else { return }
            if self.writeType == .withResponse {
                self.fail("手環沒有確認寫入")
            } else {
                self.writeBusy = false
                self.pump()
            }
        }
    }

    private func handleIncoming(_ data: [UInt8]) {
        if SapCodec.isCapabilityRequest(data) {
            handleCapability(data)
            return
        }
        guard let fragment = try? SapCodec.decodeFrame(data) else {
            log.add("RX（無法解析）\(preview(data))")
            return
        }
        guard let (service, message) = reassembler.push(fragment) else { return }
        gotSapReply = true
        log.add("RX \(SapService.name(service)) \(preview(message))")

        switch service {
        case SapService.oobe:
            if handleSetupReply(message) { return }
            if message.first == 0x41, let v = SapCodec.findSoftwareVersion(message) { setSoftwareVersion(v) }
        case SapService.settings:
            if let reading = BatteryCodec.parse(message) {
                battery = reading
                log.add("電量 \(reading.percent)%\(reading.charging ? "（充電中）" : "")")
            }
        case SapService.notifications:
            if message.first == 62 {
                handleIconUpdate(iconSender.acknowledge(message))
            } else if let capability = NotificationIconCodec.parseCapability(message) {
                iconFormat = capability.format
                log.add("手環圖示格式 \(capability.format)，尺寸 \(capability.sizes.map(String.init).joined(separator: "/"))")
                markNotificationsReady("手環回覆通知能力")
            } else if let ack = NotificationCodec.parseAck(message) {
                ackHandlers.removeValue(forKey: ack.sequence)?(ack.accepted ? .accepted : .rejected)
            } else if let command = NotificationCodec.parseBandCommand(message) {
                handleBandNotificationCommand(command)
            } else if let request = NotificationIconCodec.parseRequest(message) {
                answerIconRequest(url: request.url, size: request.size)
            }
        case SapService.call:
            if let action = CallCodec.parseBandAction(message) { handleCallAction(action) }
        case SapService.health:
            handleHealth(message)
        case SapService.watchface:
            handleWatchFace(message)
        default:
            break
        }
    }

    private func handleCapability(_ data: [UInt8]) {
        guard let mtu = try? SapCodec.negotiatedTransportMtu(data), (15...500).contains(mtu),
              let response = try? SapCodec.capabilityResponse(data) else {
            fail("手環交握封包無效")
            return
        }
        let maxSingle = peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 0
        let maxWrite = peripheral?.maximumWriteValueLength(for: writeType) ?? 0
        log.add("手環交握：傳輸 MTU \(mtu)，iOS 單封包上限 \(maxSingle)，寫入上限 \(maxWrite)")
        guard maxWrite >= response.count else {
            fail("BLE MTU 太小（\(maxWrite) < \(response.count)）")
            return
        }
        transportMtu = mtu
        storedTransportMtu = mtu
        sapReady = true
        assumedSession = false
        writeRaw(response)
        phase = .settingUp
        let gen = generation
        after(0.22, gen) { $0.startSetup() }
        after(0.65, gen) { $0.requestNotificationCapability(attempt: 0) }
    }

    // MARK: OOBE setup (every connect): WatchInfo -> DeviceStatus -> InitSettings -> Agreement

    private func startSetup() {
        guard sapReady, setupStage == .idle || setupStage == .complete else { return }
        advance(.waitInfo)
        send(service: SapService.oobe, SapCodec.watchInfoRequest)
    }

    private func advance(_ stage: SetupStage) {
        setupStage = stage
        guard stage != .complete && stage != .idle else { return }
        let gen = generation
        after(15, gen) { me in
            guard me.setupStage == stage else { return }
            me.log.add("設定步驟逾時：\(stage)")
            me.setupStage = .idle
            if me.assumedSession && !me.gotSapReply {
                me.fail("恢復的連線沒有回應")
            } else {
                me.setupFinished()
            }
        }
    }

    private func handleSetupReply(_ message: [UInt8]) -> Bool {
        guard let id = OobeCodec.responseId(message) else { return false }
        switch (setupStage, id) {
        case (.waitInfo, 1):
            if let v = SapCodec.findSoftwareVersion(message) { setSoftwareVersion(v) }
            advance(.waitDevice)
            send(service: SapService.oobe, OobeCodec.deviceStatusRequest)
        case (.waitDevice, 2):
            advance(.waitSettings)
            send(service: SapService.oobe, OobeCodec.initSettingsRequest(
                date: Date(), timeZone: .current, localeId: currentLocaleId(), hour24: uses24HourClock()))
        case (.waitSettings, 3):
            advance(.waitAgreement)
            send(service: SapService.oobe, OobeCodec.userAgreementRequest)
        case (.waitAgreement, 4):
            advance(.complete)
            setupFinished()
        default:
            return false
        }
        return true
    }

    private func setupFinished() {
        log.add("手環設定完成")
        setupStage = .complete
        phase = .ready
        send(service: SapService.settings, SettingsCodec.languagePacket(localeId: currentLocaleId()))
        send(service: SapService.call, CallCodec.enableNotification(true))  // as the official plugin does
        let gen = generation
        after(0.3, gen) { $0.requestBattery() }
        after(0.9, gen) { $0.requestHealthSync() }
        flushOutbox()
    }

    private func requestNotificationCapability(attempt: Int) {
        guard sapReady, !notificationsReady else { return }
        if attempt >= 3 {
            markNotificationsReady("手環沒回覆能力查詢，直接嘗試")
            return
        }
        send(service: SapService.notifications, NotificationCodec.iconCapabilityRequest)
        let gen = generation
        after(3, gen) { $0.requestNotificationCapability(attempt: attempt + 1) }
    }

    private func markNotificationsReady(_ why: String) {
        guard !notificationsReady else { return }
        notificationsReady = true
        log.add("通知通道就緒（\(why)）")
        objectWillChange.send()
        flushOutbox()
    }

    private func setSoftwareVersion(_ v: String) {
        softwareVersion = v
        defaults.set(v, forKey: "band.softwareVersion")
    }

    // MARK: Helpers

    private func after(_ seconds: TimeInterval, _ gen: Int, _ work: @escaping (BandManager) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.generation == gen else { return }
            work(self)
        }
    }

    private func preview(_ bytes: [UInt8]) -> String {
        bytes.count > 48 ? Array(bytes.prefix(48)).hex + "…（\(bytes.count) bytes）" : bytes.hex
    }

    private func currentLocaleId() -> Int {
        BandLanguages.localeId(forLanguageTag: Locale.preferredLanguages.first ?? "en")
    }

    private func uses24HourClock() -> Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
        return !format.contains("a")
    }
}

// MARK: - CBCentralManagerDelegate

extension BandManager: CBCentralManagerDelegate {
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        log.add("iOS 在背景喚醒 App（\(restored.count) 個裝置）")
        if let p = restored.first(where: { $0.identifier == savedPeripheralId }) ?? restored.first {
            peripheral = p
            p.delegate = self
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log.add("藍牙已開啟")
            if let p = peripheral {
                if p.state == .connected {
                    // Restored while connected: re-open services; the SAP session may still be alive.
                    phase = .discovering
                    p.discoverServices([BandUUID.service])
                } else {
                    connect(p)
                }
            } else if let p = savedPeripheral() {
                connect(p)
            } else {
                phase = .noBand
            }
        case .unauthorized:
            phase = .unauthorized
        default:
            resetSession()
            phase = .bluetoothOff
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = p.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let looksLikeBand = name.localizedCaseInsensitiveContains("fit3") ||
            name.localizedCaseInsensitiveContains("galaxy fit") ||
            name.localizedCaseInsensitiveContains("R390")
        guard looksLikeBand else { return }
        if let i = discovered.firstIndex(where: { $0.id == p.identifier }) {
            discovered[i].rssi = RSSI.intValue
        } else {
            discovered.append(DiscoveredBand(id: p.identifier, name: name, rssi: RSSI.intValue, peripheral: p))
            log.add("找到 \(name)，訊號 \(RSSI)")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        log.add("BLE 已連線")
        resetSession()
        phase = .discovering
        p.discoverServices([BandUUID.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log.add("連線失敗：\(error?.localizedDescription ?? "未知原因")")
        resetSession()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.peripheral === p else { return }
            self.connect(p)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        log.add("BLE 已斷線\(error.map { "：\($0.localizedDescription)" } ?? "")")
        resetSession()
        writeChar = nil
        notifyChar = nil
        guard peripheral === p else { return }
        connect(p)
    }
}

// MARK: - CBPeripheralDelegate

extension BandManager: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { fail("找服務失敗：\(error.localizedDescription)"); return }
        guard let sap = p.services?.first(where: { $0.uuid == BandUUID.service }) else {
            log.add("⚠️ 找不到 SAP 服務 1A1A，這是 Galaxy Fit3 嗎？")
            return
        }
        p.discoverCharacteristics([BandUUID.notify, BandUUID.write], for: sap)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { fail("找特徵值失敗：\(error.localizedDescription)"); return }
        let chars = service.characteristics ?? []
        guard let notify = chars.first(where: { $0.uuid == BandUUID.notify }),
              let write = chars.first(where: { $0.uuid == BandUUID.write }) else {
            log.add("⚠️ 缺少 SAP 特徵值")
            return
        }
        notifyChar = notify
        writeChar = write
        writeType = write.properties.contains(.write) ? .withResponse : .withoutResponse
        log.add("寫入模式：\(writeType == .withResponse ? "需確認" : "免確認")")
        if notify.isNotifying && storedTransportMtu > 0 {
            // iOS restored an already-subscribed link; the band will not resend its handshake.
            assumeExistingSession()
        } else {
            p.setNotifyValue(true, for: notify)
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if let error {
            // "Insufficient authentication/encryption" usually means iOS is pairing: retry shortly.
            log.add("訂閱失敗：\(error.localizedDescription)")
            subscribeAttempts += 1
            if subscribeAttempts <= 3 {
                let gen = generation
                after(3, gen) { me in
                    guard let c = me.notifyChar, p.state == .connected, !c.isNotifying else { return }
                    p.setNotifyValue(true, for: c)
                }
            }
            return
        }
        guard c.uuid == BandUUID.notify, c.isNotifying else { return }
        phase = .handshake
        log.add("已訂閱，等待手環交握…")
        let gen = generation
        after(6, gen) { me in
            guard !me.sapReady else { return }
            if me.storedTransportMtu > 0 {
                me.assumeExistingSession()
            } else {
                me.after(9, gen) { me in
                    if !me.sapReady { me.fail("手環沒有送出交握封包") }
                }
            }
        }
    }

    /// Re-uses the previous SAP session after iOS restored the app. If the band does not answer
    /// the setup requests, the setup timeout drops the link so a fresh handshake happens.
    private func assumeExistingSession() {
        guard !sapReady else { return }
        transportMtu = storedTransportMtu
        sapReady = true
        assumedSession = true
        phase = .settingUp
        log.add("沿用先前的連線（傳輸 MTU \(transportMtu)）")
        startSetup()
        requestNotificationCapability(attempt: 0)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard error == nil, c.uuid == BandUUID.notify, let value = c.value else { return }
        handleIncoming([UInt8](value))
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if let error { fail("寫入失敗：\(error.localizedDescription)"); return }
        writeBusy = false
        pump()
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        if !writeBusy { pump() }
    }
}
