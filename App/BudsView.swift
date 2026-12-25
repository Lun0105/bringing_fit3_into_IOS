// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Fit3Kit

/// Galaxy Buds (made for the Buds4 Pro): battery, volume and settings.
struct BudsView: View {
    @ObservedObject private var buds = BudsManager.shared
    @State private var ambientLevel = 2.0
    @State private var balance = 16.0
    @State private var volume = 0.0
    @State private var bands: [Double] = Array(repeating: 0, count: BudsCommand.bandCount)
    @State private var confirmFind = false

    private static let presetNames = ["一般", "低音增強", "柔和", "動態", "清晰", "高音增強", "自訂"]
    private static let bandNames = ["63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    private static let noiseNames: [BudsNoiseMode: String] = [
        .off: "關閉", .anc: "降噪", .ambient: "環境音", .adaptive: "自適應",
    ]

    var body: some View {
        List {
            statusSection
            if buds.isReady, buds.hasDataChannel == false {
                Section {
                    Text("這副耳機沒有開放 Samsung 的設定通道，只能顯示電量和音量。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            noiseSection
            soundSection
            moreSection
            findSection
            diagnosticsSection
        }
        .navigationTitle("耳機")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            buds.start()
            loadFromSettings()
        }
        .onDisappear { buds.pause() }
        .onChange(of: buds.volume) { _, value in if let value { volume = Double(value) } }
        .confirmationDialog("讓耳機發出聲音？", isPresented: $confirmFind, titleVisibility: .visible) {
            Button("開始") { buds.findEarbuds(true) }
        } message: {
            Text("聲音很大，請先把耳機從耳朵取下。")
        }
    }

    private func loadFromSettings() {
        let s = buds.settings
        ambientLevel = Double(s.ambientLevel)
        balance = Double(s.balance)
        bands = s.customBands.map(Double.init)
        if let v = buds.volume { volume = Double(v) }
    }

    // MARK: Sections

    private var statusSection: some View {
        Section {
            LabeledContent("狀態") {
                HStack(spacing: 6) {
                    Circle().fill(buds.isReady ? Color.green : Color.orange).frame(width: 8, height: 8)
                    Text(buds.phase.rawValue)
                }
            }
            if let name = buds.name { LabeledContent("名稱", value: name) }
            if let model = buds.modelNumber {
                LabeledContent("型號", value: model)
            } else if let model = buds.broadcastModel {
                LabeledContent("型號", value: model)
            }
            if let fw = buds.firmware { LabeledContent("韌體", value: fw) }
            HStack {
                batteryView("左耳", .left, "earbuds")
                batteryView("右耳", .right, "earbuds")
                batteryView("充電盒", .chargingCase, "earbuds.case")
            }
            if buds.volume != nil {
                HStack {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $volume, in: 0...255) { editing in
                        if !editing { buds.setVolume(Int(volume)) }
                    }
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("音量")
            }
            if [.notFound, .disconnected, .bluetoothOff, .broadcastOnly].contains(buds.phase) {
                Button("重新搜尋") { buds.retry() }
            }
        } header: {
            Text("Galaxy Buds")
        } footer: {
            if buds.phase == .broadcastOnly {
                Text("iPhone 只用傳統藍牙連著耳機（播放聲音用），沒有藍牙 LE 連線，所以 App 只能從耳機對外的廣播讀到電量，無法調整設定。電量在這一頁開著時會更新。左右耳的對應還沒在 Buds4 Pro 上確認。")
            } else if buds.phase == .notFound {
                Text("""
                找不到時可以依序試試：
                1. 打開充電盒蓋，或把耳機戴上，等幾秒。
                2. 到 iPhone「設定 › 藍牙」，確認耳機顯示「已連線」。
                3. 按「重新搜尋」。這一頁開著時，App 每 8 秒會再找一次。
                4. 還是不行，請到齒輪 ⚙︎ →「查看紀錄」，把「耳機」開頭的幾行分享出來。
                """)
            } else if !buds.isReady {
                Text("請先在 iPhone「設定 › 藍牙」連上耳機，並把耳機戴上或打開充電盒。")
            }
        }
    }

    private func batteryView(_ title: String, _ part: BudsGATT.Part, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(buds.battery[part].map { "\($0)%" } ?? "—").font(.headline).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var noiseSection: some View {
        Section {
            Picker("噪音控制", selection: Binding(get: { buds.settings.noiseMode }, set: { buds.setNoiseMode($0) })) {
                ForEach(BudsNoiseMode.allCases, id: \.self) { mode in
                    Text(Self.noiseNames[mode] ?? "").tag(mode)
                }
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading) {
                Text("環境音音量 \(Int(ambientLevel))")
                Slider(value: $ambientLevel, in: 0...Double(BudsCommand.ambientLevels - 1), step: 1) { editing in
                    if !editing { buds.setAmbientLevel(Int(ambientLevel)) }
                }
            }
            Toggle("語音偵測（說話時自動切到環境音）", isOn: toggle(\.voiceDetect))
        } header: {
            Text("噪音控制")
        } footer: {
            Text("畫面上是上次在本 App 送出的設定。耳機不會回報目前的狀態，在耳機或其他手機上改過的設定不會顯示在這裡。")
        }
        .disabled(!buds.canControl)
    }

    private var soundSection: some View {
        Section("音效") {
            Picker("等化器", selection: Binding(get: { buds.settings.equalizerPreset },
                                              set: { buds.setEqualizerPreset($0) })) {
                ForEach(0...BudsCommand.customPreset, id: \.self) { i in
                    Text(Self.presetNames[i]).tag(i)
                }
            }
            if buds.settings.equalizerPreset == BudsCommand.customPreset {
                ForEach(0..<BudsCommand.bandCount, id: \.self) { i in
                    HStack {
                        Text(Self.bandNames[i]).font(.caption).monospacedDigit().frame(width: 36, alignment: .leading)
                        Slider(value: $bands[i], in: -10...10, step: 1) { editing in
                            guard !editing else { return }
                            buds.settings.customBands = bands.map { Int($0) }
                            buds.applyCustomEqualizer()
                        }
                        Text("\(Int(bands[i]))").font(.caption).monospacedDigit().frame(width: 28, alignment: .trailing)
                    }
                    .accessibilityLabel("\(Self.bandNames[i]) 赫茲")
                }
            }
            VStack(alignment: .leading) {
                Text("左右平衡").font(.subheadline)
                HStack {
                    Text("左").font(.caption)
                    Slider(value: $balance, in: 0...32, step: 1) { editing in
                        if !editing { buds.setBalance(Int(balance)) }
                    }
                    Text("右").font(.caption)
                }
            }
        }
        .disabled(!buds.canControl)
    }

    private var moreSection: some View {
        Section("其他設定") {
            Toggle("通話時聽見自己的聲音", isOn: toggle(\.sidetone))
            Toggle("遊戲模式（降低延遲）", isOn: toggle(\.gameMode))
            Toggle("只戴一耳時也能降噪", isOn: toggle(\.noiseControlWithOneEarbud))
            Toggle("取下耳機時暫停播放", isOn: toggle(\.pauseWhenRemoved))
            Toggle("無縫切換裝置", isOn: toggle(\.seamlessSwitching))
            Button("重新送出所有設定") { buds.sendAllSettings() }
        }
        .disabled(!buds.canControl)
    }

    private var findSection: some View {
        Section {
            Button("讓耳機發出聲音") { confirmFind = true }
            Button("停止") { buds.findEarbuds(false) }
        } header: {
            Text("尋找耳機")
        }
        .disabled(!buds.canControl)
    }

    private var diagnosticsSection: some View {
        Section {
            if let result = buds.lastResult {
                Text(result).font(.footnote).foregroundStyle(.secondary)
            }
            LabeledContent("設定通道") {
                Text(buds.hasDataChannel.map { $0 ? "有" : "沒有" } ?? "未知")
            }
            if !buds.services.isEmpty {
                Text(buds.services.joined(separator: "\n")).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Button("忘記這副耳機", role: .destructive) { buds.forget() }
        } header: {
            Text("診斷")
        } footer: {
            Text("Galaxy Buds4 Pro 透過藍牙 LE 調整設定還沒有在 iPhone 上驗證過。切換噪音控制後聽得出差別，代表設定通道可用；把紀錄頁的「耳機」那幾行分享出來，可以幫忙確認。")
        }
    }

    private func toggle(_ keyPath: WritableKeyPath<BudsSettings, Bool>) -> Binding<Bool> {
        Binding(get: { buds.settings[keyPath: keyPath] }, set: { buds.setSwitch(keyPath, $0) })
    }
}
