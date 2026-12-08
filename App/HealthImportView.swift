// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers
import Fit3Kit

/// Imports a Samsung Health personal data export (steps, heart rate, blood oxygen, sleep).
struct SamsungImportView: View {
    enum Phase: Equatable {
        case idle, working
        case done(String)
        case failed(String)
    }

    @EnvironmentObject var health: HealthStore
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var phase: Phase = .idle

    var body: some View {
        NavigationStack {
            Form {
                Section("步驟") {
                    step(1, "把 Samsung Health 匯出的 zip 用 AirDrop 傳到 iPhone，存到「檔案」App 的「我的 iPhone」。")
                    step(2, "在「檔案」App 點一下 zip，會解壓縮出 samsunghealth_ 開頭的資料夾。")
                    step(3, "回到這裡點「選擇資料夾」，選那個資料夾，再點「打開」。")
                }
                Section {
                    Button {
                        picking = true
                    } label: {
                        Label("選擇資料夾", systemImage: "folder")
                    }
                    .disabled(phase == .working)
                    switch phase {
                    case .idle:
                        EmptyView()
                    case .working:
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("匯入中，資料多時要等幾秒…")
                        }
                    case .done(let text):
                        Text(text)
                    case .failed(let text):
                        Text(text).foregroundStyle(.orange)
                    }
                } footer: {
                    Text("會匯入步數、心率、血氧和睡眠。已經有的資料不會重複，手環傳來的資料也不會被蓋掉，所以同一份可以再匯入一次。")
                }
            }
            .navigationTitle("匯入 Samsung Health")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(phase == .working)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    start(url)
                case .failure(let error):
                    phase = .failed("無法打開這個資料夾：\(error.localizedDescription)")
                }
            }
        }
        .interactiveDismissDisabled(phase == .working)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.subheadline.bold()).monospacedDigit().foregroundStyle(.secondary)
            Text(text).font(.subheadline)
        }
    }

    private func start(_ url: URL) {
        phase = .working
        let timeZone = TimeZone.current
        Task { @MainActor in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try SamsungHealthImport.read(folder: url, timeZone: timeZone)
                }.value
                guard !result.records.isEmpty else {
                    phase = .failed("這個資料夾裡沒有可以匯入的步數、心率、血氧或睡眠資料。")
                    return
                }
                let added = try health.importRecords(result.records)
                phase = .done(Self.describe(result.summary, added: added))
            } catch let error as SamsungHealthImport.ImportError {
                switch error {
                case .notAnExport:
                    phase = .failed("這不是 Samsung Health 的匯出資料夾。請選 samsunghealth_ 開頭的資料夾。")
                case .unreadable(let name):
                    phase = .failed("讀不到 \(name)。如果資料夾在 iCloud 雲碟，請先移到「我的 iPhone」再試一次。")
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    static func describe(_ s: SamsungHealthImport.Summary, added: Int) -> String {
        var lines = ["讀到：步數 \(s.stepDays.formatted()) 天、心率 \(s.heartRates.formatted()) 筆、血氧 \(s.spo2.formatted()) 筆、睡眠 \(s.sleeps.formatted()) 晚。"]
        if let first = s.first, let last = s.last {
            lines.append("期間：\(first.formatted(date: .numeric, time: .omitted)) 到 \(last.formatted(date: .numeric, time: .omitted))")
        }
        lines.append(added > 0 ? "新增了 \(added.formatted()) 筆資料。" : "沒有新資料，這些都已經在 App 裡了。")
        if s.missingFiles > 0 {
            lines.append("⚠️ 有 \(s.missingFiles) 個檔案讀不到，那些資料沒有匯入。如果資料夾在 iCloud 雲碟，請先移到「我的 iPhone」再匯入一次。")
        }
        return lines.joined(separator: "\n")
    }
}
