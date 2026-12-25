// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CoreBluetooth
import Combine
import Fit3Kit

/// Settings last sent from this app. The earbuds never report their state over Bluetooth LE, so
/// these are what the screen shows; the first time they are the usual factory settings.
struct BudsSettings: Codable, Equatable {
    var noiseMode: BudsNoiseMode = .anc
    var ambientLevel = 2
    var voiceDetect = false
    var equalizerPreset = 0
    var customBands = [Int](repeating: 0, count: BudsCommand.bandCount)
    var balance = 16
    var sidetone = false
    var gameMode = false
    var noiseControlWithOneEarbud = false
    var pauseWhenRemoved = true
    var seamlessSwitching = true
}

/// Galaxy Buds (made for the Buds4 Pro) over Bluetooth LE: battery, volume, model and settings.
/// Uses its own Bluetooth central, apart from the band's, and only while the earbuds page is used.
/// The earbuds must already be paired and connected in iOS Settings › Bluetooth.
final class BudsManager: NSObject, ObservableObject {
    static let shared = BudsManager()

    enum Phase: String {
        case idle = "未開始"
        case bluetoothOff = "藍牙未開啟"
        case searching = "搜尋中"
        case notFound = "找不到耳機"
        /// No Bluetooth LE link, but the earbuds' broadcast gives the battery.
        case broadcastOnly = "只收到廣播"
        case connecting = "連線中"
        case ready = "已連線"
        case disconnected = "已中斷"
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var name: String?
    @Published private(set) var modelNumber: String?
    @Published private(set) var firmware: String?
    @Published private(set) var battery: [BudsGATT.Part: Int] = [:]
    /// The battery comes from the earbuds' broadcast, not from a Bluetooth LE link.
    @Published private(set) var batteryFromBroadcast = false
    @Published private(set) var broadcastModel: String?
    /// When the battery last changed hands (broadcast or Battery Service); kept across launches.
    @Published private(set) var batteryUpdated: Date?
    @Published private(set) var volume: Int?
    /// nil until the services are known; false means only battery and volume work.
    @Published private(set) var hasDataChannel: Bool?
    @Published private(set) var services: [String] = []
    @Published private(set) var lastResult: String?
    @Published var settings: BudsSettings {
        didSet { saveSettings() }
    }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var dataChannel: CBCharacteristic?
    private var volumeControl: CBCharacteristic?
    private var volumeCounter: UInt8 = 0
    private var batteryParts: [ObjectIdentifier: BudsGATT.Part] = [:]
    private var retryTimer: Timer?
    private var searchStarted = Date.distantPast
    /// Devices already written to the log while searching, so each shows up once.
    private var loggedDevices: Set<UUID> = []
    /// Last advertisement written to the log per device; a device is logged again when it changes.
    private var loggedAdverts: [UUID: String] = [:]
    private var advertLogLines = 0
    private let log = Logbook.shared
    private let defaults = UserDefaults.standard

    private static let dataChannelService = CBUUID(string: BudsGATT.dataChannelService)
    private static let dataChannelWrite = CBUUID(string: BudsGATT.dataChannelWrite)
    private static let batteryService = CBUUID(string: BudsGATT.batteryService)
    private static let batteryLevel = CBUUID(string: BudsGATT.batteryLevel)
    private static let presentationFormat = CBUUID(string: BudsGATT.presentationFormat)
    private static let deviceInformation = CBUUID(string: BudsGATT.deviceInformation)
    private static let modelNumberChar = CBUUID(string: BudsGATT.modelNumber)
    private static let firmwareChar = CBUUID(string: BudsGATT.firmwareRevision)
    private static let volumeService = CBUUID(string: BudsGATT.volumeControlService)
    private static let volumeStateChar = CBUUID(string: BudsGATT.volumeState)
    private static let volumeControlChar = CBUUID(string: BudsGATT.volumeControlPoint)

    /// The pair's identity in its broadcast, so other people's earbuds nearby are ignored.
    private var broadcastIdentity: [UInt8]? {
        get { (defaults.array(forKey: "buds.broadcastIdentity") as? [Int])?.map { UInt8($0) } }
        set { defaults.set(newValue?.map { Int($0) }, forKey: "buds.broadcastIdentity") }
    }

    private var savedIdentifier: UUID? {
        get { defaults.string(forKey: "buds.identifier").flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: "buds.identifier") }
    }

    override private init() {
        settings = UserDefaults.standard.data(forKey: "buds.settings")
            .flatMap { try? JSONDecoder().decode(BudsSettings.self, from: $0) } ?? BudsSettings()
        super.init()
        modelNumber = defaults.string(forKey: "buds.model")
        name = defaults.string(forKey: "buds.name")
        broadcastModel = defaults.string(forKey: "buds.broadcastModel")
        if let saved = defaults.dictionary(forKey: "buds.lastBattery") as? [String: Int] {
            battery = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in
                BudsGATT.Part(rawValue: key).map { ($0, value) }
            })
            batteryUpdated = defaults.object(forKey: "buds.lastBatteryDate") as? Date
        }
    }

    /// Earbuds were found before, so the home screen may look for their battery.
    var hasKnownEarbuds: Bool { broadcastIdentity != nil || savedIdentifier != nil }

    private func setBattery(_ part: BudsGATT.Part, _ percent: Int?) {
        var levels = battery
        levels[part] = percent
        storeBattery(levels)
    }

    private func storeBattery(_ levels: [BudsGATT.Part: Int]) {
        battery = levels
        batteryUpdated = Date()
        defaults.set(Dictionary(uniqueKeysWithValues: levels.map { ($0.key.rawValue, $0.value) }), forKey: "buds.lastBattery")
        defaults.set(batteryUpdated, forKey: "buds.lastBatteryDate")
    }

    var isReady: Bool { phase == .ready }
    var canControl: Bool { phase == .ready && dataChannel != nil }

    // MARK: Connecting

    /// Screens that want the earbuds now ("page" for the earbuds page, "home" for the home screen).
    private var watchers: Set<String> = []
    private var logSearch: Bool { watchers.contains("page") }

    /// Starts Bluetooth on first use, then looks for the earbuds while `who` is on screen.
    func start(_ who: String = "page") {
        watchers.insert(who)
        if let central {
            if central.state == .poweredOn, phase != .ready, phase != .connecting { findEarbuds() }
        } else {
            central = CBCentralManager(delegate: self, queue: nil)
        }
    }

    /// `who` left the screen: once nobody watches, stop scanning and keep the link if there is one.
    func pause(_ who: String = "page") {
        watchers.remove(who)
        guard watchers.isEmpty else { return }
        stopLooking()
    }

    private func stopLooking() {
        retryTimer?.invalidate()
        retryTimer = nil
        central?.stopScan()
    }

    func retry() {
        if let p = peripheral, phase != .ready { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        phase = .idle
        loggedDevices = []
        loggedAdverts = [:]
        advertLogLines = 0
        start()
    }

    /// Forgets these earbuds; the next search takes any Galaxy Buds that is connected.
    func forget() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        savedIdentifier = nil
        broadcastIdentity = nil
        broadcastModel = nil
        defaults.removeObject(forKey: "buds.broadcastModel")
        defaults.removeObject(forKey: "buds.lastBattery")
        defaults.removeObject(forKey: "buds.lastBatteryDate")
        batteryUpdated = nil
        resetLink()
        phase = .idle
        log.add("耳機：已忘記這副耳機")
    }

    /// Looks for the earbuds every few seconds while the page is open, the way Pinna does:
    /// LE Audio earbuds are separate Bluetooth LE devices and one of them may only show up now and then.
    private func findEarbuds() {
        guard let central, central.state == .poweredOn else { return }
        phase = .searching
        searchStarted = Date()
        if logSearch { log.add("耳機：開始搜尋") }
        central.scanForPeripherals(withServices: nil, options: nil)
        lookUpConnected()
        if phase == .searching, logSearch {
            log.add("耳機：iOS 目前沒有用藍牙 LE 連著有設定通道或電池服務的裝置，改看附近廣播")
        }
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.isLooking else {
                if self.phase == .ready { self.stopLooking() }
                return
            }
            self.lookUpConnected()
            if self.phase == .searching, Date().timeIntervalSince(self.searchStarted) > 20 {
                self.phase = .notFound
                if self.logSearch { self.log.add("耳機：20 秒內找不到 Galaxy Buds，繼續在背景搜尋") }
            }
        }
    }

    /// Earbuds iOS already has a Bluetooth LE link with. Any device with the Samsung data
    /// channel counts, whatever its name; battery-only devices must look like earbuds.
    private func lookUpConnected() {
        guard let central, central.state == .poweredOn, isLooking else { return }
        let withDataChannel = central.retrieveConnectedPeripherals(withServices: [Self.dataChannelService])
        let withBattery = central.retrieveConnectedPeripherals(withServices: [Self.batteryService])
        for p in withDataChannel { note(p, "iOS 已連線，有 Samsung 設定通道") }
        for p in withBattery where !withDataChannel.contains(p) { note(p, "iOS 已連線，有電池服務") }
        let candidates = withDataChannel
            + withBattery.filter { $0.identifier == savedIdentifier || Self.looksLikeBuds($0.name) }
        if let p = candidates.first(where: { $0.identifier == savedIdentifier }) ?? candidates.first {
            connect(p)
        }
    }

    private var isLooking: Bool { phase == .searching || phase == .notFound || phase == .broadcastOnly }

    /// Battery from the earbuds' broadcast while there is no Bluetooth LE link. The first pair
    /// heard close by (stronger than −75 dBm) is remembered; "忘記這副耳機" clears it.
    private func takeBroadcast(_ data: Data?, rssi: Int) {
        guard let data, isLooking, let b = BudsBroadcast.decode([UInt8](data)), b.hasBattery,
              let identity = b.identity else { return }
        if broadcastIdentity == nil {
            guard rssi > -75 else { return }
            broadcastIdentity = identity
            log.add("耳機：記住這副耳機的廣播（型號代碼 \(b.modelColorID)）")
        }
        guard identity == broadcastIdentity else { return }
        var levels: [BudsGATT.Part: Int] = [:]
        levels[.left] = b.left
        levels[.right] = b.right
        levels[.chargingCase] = b.chargingCase
        if levels != battery || batteryUpdated.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            storeBattery(levels)
        }
        batteryFromBroadcast = true
        if broadcastModel != b.modelName {
            broadcastModel = b.modelName
            defaults.set(b.modelName, forKey: "buds.broadcastModel")
        }
        if phase != .broadcastOnly {
            phase = .broadcastOnly
            if logSearch { log.add("耳機：沒有藍牙 LE 連線，從廣播讀電量：左 \(b.left.map(String.init) ?? "—")、"
                    + "右 \(b.right.map(String.init) ?? "—")、充電盒 \(b.chargingCase.map(String.init) ?? "—")") }
        }
    }

    /// Writes a device to the log once per search, so a shared log shows why earbuds were missed.
    private func note(_ p: CBPeripheral, _ text: String) {
        guard logSearch, loggedDevices.count < 40, loggedDevices.insert(p.identifier).inserted else { return }
        log.add("耳機搜尋：\(p.name ?? "（沒有名稱）") \(p.identifier.uuidString.prefix(8)) \(text)")
    }

    private static func looksLikeBuds(_ name: String?) -> Bool {
        name?.localizedCaseInsensitiveContains("buds") == true
    }

    private func connect(_ p: CBPeripheral) {
        retryTimer?.invalidate()
        central?.stopScan()
        resetLink()
        peripheral = p
        p.delegate = self
        phase = .connecting
        if let n = p.name { name = n; defaults.set(n, forKey: "buds.name") }
        log.add("耳機：連線 \(p.name ?? p.identifier.uuidString)")
        central?.connect(p, options: nil)
    }

    private func resetLink() {
        dataChannel = nil
        volumeControl = nil
        batteryParts = [:]
        battery = [:]
        batteryFromBroadcast = false
        volume = nil
        hasDataChannel = nil
        services = []
    }

    // MARK: Settings

    /// Writes one settings message. Returns false when the earbuds cannot take it.
    @discardableResult
    func send(_ command: BudsCommand, _ label: String) -> Bool {
        guard let p = peripheral, let c = dataChannel, phase == .ready else {
            lastResult = hasDataChannel == false ? "這副耳機沒有開放設定通道，只能顯示電量。" : "耳機未連線"
            return false
        }
        let type: CBCharacteristicWriteType = c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let frame = command.frame
        p.writeValue(Data(frame), for: c, type: type)
        lastResult = "已送出：\(label)"
        log.add("耳機 TX \(label) " + frame.map { String(format: "%02x", $0) }.joined())
        return true
    }

    func setNoiseMode(_ mode: BudsNoiseMode) {
        settings.noiseMode = mode
        send(.noiseMode(mode), "噪音控制 \(mode.rawValue)")
    }

    func setAmbientLevel(_ level: Int) {
        settings.ambientLevel = level
        send(.ambientLevel(level), "環境音音量 \(level)")
    }

    func setEqualizerPreset(_ preset: Int) {
        settings.equalizerPreset = preset
        if preset == BudsCommand.customPreset {
            applyCustomEqualizer()
        } else {
            send(.equalizer(preset: preset), "等化器 \(preset)")
        }
    }

    func applyCustomEqualizer() {
        settings.equalizerPreset = BudsCommand.customPreset
        guard send(.customEqualizer(settings.customBands), "自訂等化器") else { return }
        send(.equalizer(preset: BudsCommand.customPreset), "等化器 自訂")
    }

    func setBalance(_ value: Int) {
        settings.balance = value
        send(.balance(value), "左右平衡 \(value)")
    }

    func setSwitch(_ keyPath: WritableKeyPath<BudsSettings, Bool>, _ on: Bool) {
        settings[keyPath: keyPath] = on
        switch keyPath {
        case \.voiceDetect: send(.voiceDetect(on), "語音偵測 \(on)")
        case \.sidetone: send(.sidetone(on), "通話時聽見自己的聲音 \(on)")
        case \.gameMode: send(.gameMode(on), "遊戲模式 \(on)")
        case \.noiseControlWithOneEarbud: send(.noiseControlWithOneEarbud(on), "單耳降噪 \(on)")
        case \.pauseWhenRemoved: send(.pauseWhenRemoved(on), "取下時暫停 \(on)")
        case \.seamlessSwitching: send(.seamlessSwitching(on), "無縫切換 \(on)")
        default: break
        }
    }

    func findEarbuds(_ start: Bool) {
        send(.findEarbuds(start), start ? "尋找耳機：開始" : "尋找耳機：停止")
    }

    /// Sends every setting shown on screen again, e.g. after the earbuds were reset.
    func sendAllSettings() {
        let s = settings
        guard send(.noiseMode(s.noiseMode), "噪音控制 \(s.noiseMode.rawValue)") else { return }
        send(.ambientLevel(s.ambientLevel), "環境音音量 \(s.ambientLevel)")
        send(.voiceDetect(s.voiceDetect), "語音偵測 \(s.voiceDetect)")
        if s.equalizerPreset == BudsCommand.customPreset {
            send(.customEqualizer(s.customBands), "自訂等化器")
        }
        send(.equalizer(preset: s.equalizerPreset), "等化器 \(s.equalizerPreset)")
        send(.balance(s.balance), "左右平衡 \(s.balance)")
        send(.sidetone(s.sidetone), "通話時聽見自己的聲音 \(s.sidetone)")
        send(.gameMode(s.gameMode), "遊戲模式 \(s.gameMode)")
        send(.noiseControlWithOneEarbud(s.noiseControlWithOneEarbud), "單耳降噪 \(s.noiseControlWithOneEarbud)")
        send(.pauseWhenRemoved(s.pauseWhenRemoved), "取下時暫停 \(s.pauseWhenRemoved)")
        send(.seamlessSwitching(s.seamlessSwitching), "無縫切換 \(s.seamlessSwitching)")
        lastResult = "已重新送出所有設定"
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: "buds.settings") }
    }

    // MARK: Volume

    /// 0…255, as the Volume Control Service counts.
    func setVolume(_ value: Int) {
        guard let p = peripheral, let c = volumeControl, phase == .ready else { return }
        p.writeValue(Data(BudsGATT.setVolume(value, counter: volumeCounter)), for: c, type: .withResponse)
        volume = value
    }
}

// MARK: - CBCentralManagerDelegate

extension BudsManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            findEarbuds()
        } else {
            phase = .bluetoothOff
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        takeBroadcast(advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, rssi: RSSI.intValue)
        guard isLooking else { return }
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]
        // The second earbud of an LE Audio pair puts the data channel in its service data.
        let hasDataChannel = serviceData[Self.dataChannelService] != nil
        let named = Self.looksLikeBuds(p.name) || Self.looksLikeBuds(advertised)
        let samsung = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)
            .map { $0.starts(with: [0x75, 0x00]) } ?? false
        if named || hasDataChannel || samsung {
            let manufacturer = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data) ?? Data()
            let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
            let signature = "\(connectable) \(manufacturer.count) \(uuids) \(serviceData.keys.map(\.uuidString).sorted())"
            if logSearch, loggedAdverts[p.identifier] != signature, advertLogLines < 60 {
                loggedAdverts[p.identifier] = signature
                advertLogLines += 1
                let hex = manufacturer.prefix(48).map { String(format: "%02x", $0) }.joined()
                log.add("耳機搜尋：\(p.name ?? advertised ?? "（沒有名稱）") \(p.identifier.uuidString.prefix(8)) "
                        + "附近廣播 RSSI \(RSSI)、可連線 \(connectable)、設定通道 \(hasDataChannel)、"
                        + "服務 \(uuids.joined(separator: ","))、廠商資料 \(hex)")
            }
        }
        guard connectable, p.identifier == savedIdentifier || named || hasDataChannel else { return }
        connect(p)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard p == peripheral else { return }
        log.add("耳機：已連上，尋找服務")
        p.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p == peripheral else { return }
        phase = .disconnected
        log.add("耳機：連線失敗 \(error?.localizedDescription ?? "")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p == peripheral else { return }
        phase = .disconnected
        dataChannel = nil
        volumeControl = nil
        log.add("耳機：已中斷 \(error?.localizedDescription ?? "")")
        // Connect again when the earbuds come back (a pending connect does not time out).
        central.connect(p, options: nil)
    }
}

// MARK: - CBPeripheralDelegate

extension BudsManager: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p == peripheral else { return }
        let found = p.services ?? []
        services = found.map(\.uuid.uuidString)
        hasDataChannel = found.contains { $0.uuid == Self.dataChannelService }
        log.add("耳機：服務 " + services.joined(separator: ", "))
        if hasDataChannel == false { log.add("耳機：沒有 Samsung 設定通道，只能顯示電量") }
        for s in found { p.discoverCharacteristics(nil, for: s) }
        phase = .ready
        savedIdentifier = p.identifier
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p == peripheral else { return }
        for c in s.characteristics ?? [] {
            switch (s.uuid, c.uuid) {
            case (Self.dataChannelService, Self.dataChannelWrite):
                dataChannel = c
                log.add("耳機：設定通道就緒")
            case (Self.batteryService, Self.batteryLevel):
                p.discoverDescriptors(for: c)
                p.readValue(for: c)
                p.setNotifyValue(true, for: c)
            case (Self.deviceInformation, Self.modelNumberChar), (Self.deviceInformation, Self.firmwareChar):
                p.readValue(for: c)
            case (Self.volumeService, Self.volumeStateChar):
                p.readValue(for: c)
                p.setNotifyValue(true, for: c)
            case (Self.volumeService, Self.volumeControlChar):
                volumeControl = c
            default:
                break
            }
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverDescriptorsFor c: CBCharacteristic, error: Error?) {
        guard p == peripheral else { return }
        for d in c.descriptors ?? [] where d.uuid == Self.presentationFormat { p.readValue(for: d) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor d: CBDescriptor, error: Error?) {
        guard p == peripheral, d.uuid == Self.presentationFormat, let c = d.characteristic,
              let data = d.value as? Data, let part = BudsGATT.batteryPart(presentationFormat: [UInt8](data)) else { return }
        batteryParts[ObjectIdentifier(c)] = part
        if let value = c.value, let percent = BudsGATT.batteryPercent([UInt8](value)) { setBattery(part, percent) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p == peripheral, error == nil, let data = c.value else { return }
        let bytes = [UInt8](data)
        switch c.uuid {
        case Self.batteryLevel:
            guard let part = batteryParts[ObjectIdentifier(c)] else { return }   // labelled once its 2904 is read
            setBattery(part, BudsGATT.batteryPercent(bytes))
        case Self.modelNumberChar:
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .controlCharacters.union(.whitespaces))
            modelNumber = text
            defaults.set(text, forKey: "buds.model")
            log.add("耳機：型號 \(text)")
        case Self.firmwareChar:
            firmware = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .controlCharacters.union(.whitespaces))
        case Self.volumeStateChar:
            if let state = BudsGATT.volumeState(bytes) {
                volume = state.volume
                volumeCounter = state.counter
            }
        default:
            break
        }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p == peripheral, let error else { return }
        if c.uuid == Self.volumeControlChar {
            // Usually an outdated change counter: read the state again.
            if let state = c.service?.characteristics?.first(where: { $0.uuid == Self.volumeStateChar }) {
                p.readValue(for: state)
            }
        }
        lastResult = "寫入失敗：\(error.localizedDescription)"
        log.add("耳機：寫入失敗 \(error.localizedDescription)")
    }
}
