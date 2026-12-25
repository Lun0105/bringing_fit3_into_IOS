// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Opens on the health data. Top right: Galaxy Buds, the band (status, tests, watch faces) and settings.
struct ContentView: View {
    @EnvironmentObject var band: BandManager

    var body: some View {
        NavigationStack {
            HealthView()
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        NavigationLink {
                            BudsView()
                        } label: {
                            Image(systemName: "earbuds")
                        }
                        .accessibilityLabel("耳機")
                        NavigationLink {
                            BandView()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: band.phase == .ready ? "applewatch" : "applewatch.slash")
                                if let battery = band.battery, band.phase == .ready {
                                    Text("\(battery.percent)%").font(.subheadline).monospacedDigit()
                                    if battery.charging {
                                        Image(systemName: "bolt.fill").font(.caption2)
                                    }
                                }
                            }
                        }
                        .accessibilityLabel(band.battery.map { "手環，電量 \($0.percent)%" } ?? "手環")
                        NavigationLink {
                            SettingsView()
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("設定")
                    }
                }
        }
    }

    static func short(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hant_TW")
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: date)
    }
}

// MARK: - Band

/// The band: connection status, battery, tests and watch faces.
struct BandView: View {
    @EnvironmentObject var band: BandManager
    @State private var showScanner = false

    var body: some View {
        List {
            Section("手環") {
                LabeledContent("狀態") {
                    HStack(spacing: 6) {
                        Circle().fill(band.phase == .ready ? Color.green : Color.orange).frame(width: 8, height: 8)
                        Text(band.phase.rawValue)
                    }
                }
                if let name = band.bandName { LabeledContent("名稱", value: name) }
                if let battery = band.battery {
                    LabeledContent("電量", value: "\(battery.percent)%\(battery.charging ? "（充電中）" : "")")
                }
                if let version = band.softwareVersion { LabeledContent("韌體", value: version) }
                if !band.lastResult.isEmpty {
                    Text(band.lastResult).font(.footnote).foregroundStyle(.secondary)
                }
                Button(band.hasSavedBand ? "更換手環" : "搜尋 Galaxy Fit3") { showScanner = true }
            }
            if band.hasSavedBand {
                Section {
                    Button("傳送測試通知") { band.sendTestNotification() }
                        .disabled(band.phase != .ready)
                    Button("清除手環上的所有通知") { band.clearNotifications(appName: nil) }
                        .disabled(band.phase != .ready)
                    Button("測試來電（響 10 秒）") { band.sendTestCall() }
                        .disabled(band.phase != .ready)
                    Button("同步時間與電量") {
                        band.syncTime()
                        band.requestBattery()
                    }
                    .disabled(band.phase != .ready)
                } header: {
                    Text("測試")
                } footer: {
                    Text("測試中：「清除手環上的所有通知」會逐則刪除最近 100 則通知。")
                }
                Section {
                    NavigationLink("切換錶面") { WatchFaceView() }
                } header: {
                    Text("錶面")
                } footer: {
                    Text("可以切換手環上已經安裝的錶面。iPhone 無法安裝新錶面。")
                }
            }
        }
        .navigationTitle("手環")
        .sheet(isPresented: $showScanner) { ScannerView() }
    }
}

// MARK: - Settings

/// App settings: calls, notification forwarding, icons and maintenance.
struct SettingsView: View {
    @EnvironmentObject var band: BandManager
    @State private var showLog = false
    @State private var confirmForget = false
    @State private var keepAlive = KeepAlive.shared.enabled
    @State private var ringDuringDND = BandManager.shared.ringDuringDoNotDisturb
    @State private var prefixSender = BandManager.shared.prefixSender
    @ObservedObject private var healthKit = HealthKitExport.shared

    var body: some View {
        List {
            Section {
                Toggle("寫入 Apple「健康」", isOn: Binding(
                    get: { healthKit.enabled },
                    set: { on in Task { await healthKit.setEnabled(on) } }))
                if healthKit.running {
                    HStack(spacing: 10) {
                        ProgressView(value: healthKit.progress ?? 0)
                        Text("寫入中").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !healthKit.status.isEmpty {
                    Text(healthKit.status).font(.footnote).foregroundStyle(.secondary)
                }
                if healthKit.enabled {
                    Button("全部重新寫入") { healthKit.rewriteAll() }
                        .disabled(healthKit.running)
                }
            } header: {
                Text("Apple 健康")
            } footer: {
                Text("寫入步數、步行＋跑步距離、活動能量、心率、血氧和睡眠，包含匯入的 Samsung Health 資料，之後收到新資料會自動寫入。壓力、睡眠分數和 App 估計的靜息心率在「健康」裡沒有對應項目，不會寫入。第一次資料較多，要幾分鐘，請讓 App 留在前景。")
            }
            Section {
                Toggle("在背景保持執行（來電提醒需要）", isOn: $keepAlive)
                    .onChange(of: keepAlive) { _, newValue in KeepAlive.shared.enabled = newValue }
                Toggle("手環勿擾時也響鈴（測試中）", isOn: $ringDuringDND)
                    .onChange(of: ringDuringDND) { _, newValue in BandManager.shared.ringDuringDoNotDisturb = newValue }
            } header: {
                Text("來電提醒")
            } footer: {
                Text("iOS 只在 App 執行中才通知來電，所以要開啟這個開關，手環才會在來電時響鈴。代價是比較耗電。iOS 不提供來電者姓名與號碼，手環只會顯示「\(CallMonitor.callerLabel)」，也無法從手環拒接。從多工畫面把 App 滑掉會停止所有功能。「勿擾時也響鈴」會要求手環在勿擾模式下照樣響鈴，手環是否照做還沒有驗證；「讓手環響鈴」（鬧鐘）一律會這樣要求。")
            }
            Section {
                NavigationLink("設定通知轉送") { ShortcutsHelpView() }
                NavigationLink("通知圖示") { NotificationIconsView() }
                Toggle("標題用 App 名稱，內容前加寄件人", isOn: $prefixSender)
                    .onChange(of: prefixSender) { _, newValue in BandManager.shared.prefixSender = newValue }
            } header: {
                Text("通知轉送")
            } footer: {
                Text("通知透過「捷徑」自動化轉送。iOS 27 的捷徑可以在收到指定 App（例如 LINE）的通知時執行；較舊的 iOS 只能轉送簡訊和郵件。手環會把同一個 App 的通知放在一起，整組只顯示第一則的標題，所以預設標題用 App 名稱（例如「LINE」），內容前加上寄件人（例如「小明：晚上見」）。")
            }
            Section("維護") {
                Button("重新連線") { band.reconnect() }.disabled(!band.hasSavedBand)
                Button("查看紀錄") { showLog = true }
                if band.hasSavedBand {
                    Button("忘記手環", role: .destructive) { confirmForget = true }
                }
            }
        }
        .navigationTitle("設定")
        .sheet(isPresented: $showLog) { LogView() }
        .confirmationDialog("要忘記這支手環嗎？", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("忘記手環", role: .destructive) { band.forgetBand() }
        } message: {
            Text("之後要重新搜尋配對。若也要解除 iPhone 的藍牙配對，請到「設定 › 藍牙」把手環「忘記此裝置」。")
        }
    }
}

// MARK: - Scanner

struct ScannerView: View {
    @EnvironmentObject var band: BandManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if band.discovered.isEmpty {
                        HStack {
                            ProgressView()
                            Text("搜尋中…請讓手環停在配對畫面並靠近手機").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(band.discovered) { item in
                        Button {
                            band.choose(item)
                            dismiss()
                        } label: {
                            HStack {
                                Text(item.name)
                                Spacer()
                                if item.rssi != 0 { Text("\(item.rssi) dBm").foregroundStyle(.secondary) }
                            }
                        }
                    }
                } footer: {
                    Text("第一次使用：先到「設定 › 藍牙」忘記舊的手環配對，再把手環重置（手環上：設定 › 一般 › 重置），讓它顯示配對畫面。點選手環後若跳出藍牙配對要求，請按「配對」。")
                }
            }
            .navigationTitle("選擇手環")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear { band.startScan() }
            .onDisappear { band.stopScan() }
        }
    }
}

// MARK: - Shortcuts help

struct ShortcutsHelpView: View {
    var body: some View {
        List {
            Section {
                Text("1. 打開「捷徑」App › 「自動化」› 右上角「＋」，會打開一個新捷徑。")
                Text("2. 在下方搜尋動作，從「自動化」類別加入「當我收到來自…的通知時」，選擇 App（例如 LINE）。「自動化操作」保持開啟，「通知」關閉。")
                Text("3. 加入動作「傳送到 Galaxy Fit3」。")
                Text("4. 點「標題」，選觸發條件的「通知」變數，再點一下它，屬性改成「標題」。「內容」一樣選「通知」，屬性改成「內容」。")
                Text("5. 「App 名稱」填 LINE。手環會把 LINE 的通知分開，並顯示 LINE 的圖示（在「通知圖示」設定）。")
                Text("不要選「捷徑輸入」：那會多出一個「從無位置接收」區塊，標題和內容會是空的。")
                    .foregroundStyle(.secondary)
            } header: {
                Text("iOS 27：任何 App 的通知")
            } footer: {
                Text("簡訊和郵件也可以這樣做：觸發條件的 App 選「訊息」或「郵件」，「來源 App」選對應的項目。")
            }
            Section("iOS 26 以前：簡訊／iMessage") {
                Text("1. 「捷徑」App › 「自動化」› 新增自動化，觸發條件選「訊息」，選「立即執行」。")
                Text("2. 加入動作「傳送到 Galaxy Fit3」。「標題」從「捷徑輸入」選寄件人，「內容」選訊息內容，「來源 App」選「訊息」。")
                Text("郵件同樣步驟，觸發條件選「郵件」，「來源 App」選「郵件」。")
            }
            Section {
                Text("1. 「捷徑」App › 「自動化」› 「＋」，觸發條件選「App」，App 選 LINE，勾「已打開」，選「立即執行」。")
                Text("2. 加入動作「清除手環上的通知」，「App 名稱」填 LINE（和轉送時用的名稱相同）。")
                Text("打開 LINE 時，手環上 LINE 的通知就會刪掉；其他 App 的通知不受影響。App 名稱留空會清除手環上的所有通知。")
                    .foregroundStyle(.secondary)
            } header: {
                Text("在手機讀過後，清除手環上的通知")
            } footer: {
                Text("iOS 不會告訴其他 App 通知何時被讀取，所以用「打開 App」當作讀過。只在通知中心滑掉、沒有打開 App 時不會清除；在手環上刪除也不會影響 iPhone 的通知。")
            }
            Section("鬧鐘：讓手環震動") {
                Text("1. 「捷徑」App › 「自動化」› 「＋」，觸發條件選「鬧鐘」›「響起時」（可以選任何鬧鐘或指定一個），選「立即執行」。")
                Text("2. 加入動作「讓手環響鈴」。「顯示文字」是手環上顯示的字，「最長秒數」到了會自動停止（預設 60 秒）。")
                Text("3. 再新增一個自動化：「鬧鐘」›「被停止時」，加入動作「停止手環響鈴」。想要延後時也停止，就再加一個「被延後時」。")
                Text("在手環上按掉來電畫面也會停止。手環上不會留下未接來電。")
            }
            Section("注意") {
                Text("手環需要在連線狀態。若暫時斷線，App 會排隊並在 2 分鐘內持續重試。")
                Text("通知裡的照片和貼圖無法顯示，手環只顯示文字。")
                Text("iOS 各版本的「捷徑」選項名稱可能略有不同，以畫面為準。")
            }
        }
        .navigationTitle("通知轉送設定")
    }
}

// MARK: - Log

struct LogView: View {
    @EnvironmentObject var log: Logbook
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(log.lines.enumerated()), id: \.offset) { index, line in
                            Text(line).font(.system(.caption2, design: .monospaced)).id(index)
                        }
                    }
                    .padding(.horizontal)
                }
                .onAppear { proxy.scrollTo(log.lines.count - 1, anchor: .bottom) }
            }
            .navigationTitle("紀錄")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ShareLink("分享紀錄", item: log.text)
                        if HealthCapture.shared.hasData {
                            ShareLink("分享未解析的健康資料", item: HealthCapture.fileURL)
                        }
                        if SleepArchive.shared.hasData {
                            ShareLink("分享睡眠與血氧原始資料", item: SleepArchive.fileURL)
                            Button("從備份重新匯入睡眠與血氧") { SleepArchive.shared.reimport() }
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .destructiveAction) { Button("清除") { log.clear() } }
            }
        }
    }
}
