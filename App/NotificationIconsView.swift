// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PhotosUI

/// App icons shown on the band next to forwarded notifications.
struct NotificationIconsView: View {
    @ObservedObject private var icons = NotificationIconStore.shared
    @State private var newName = ""
    @State private var downloading = false
    @State private var downloadResult = ""

    var body: some View {
        List {
            Section {
                Toggle("傳送 App 圖示", isOn: $icons.enabled)
            } footer: {
                Text("手環收到通知時會顯示這裡的圖示。如果手環上的通知出了問題，可以先關掉這個開關試試。")
            }

            Section {
                Button {
                    Task { await downloadPresets() }
                } label: {
                    HStack {
                        Text("下載 LINE、Gmail、Messenger、Instagram 的圖示")
                        if downloading {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(downloading)
                if !downloadResult.isEmpty {
                    Text(downloadResult).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("常用 App")
            } footer: {
                Text("從 App Store 下載這幾個 App 的圖示，並加到下方的清單。捷徑裡的「App 名稱」要分別填 LINE、Gmail、Messenger、Instagram。")
            }

            Section {
                ForEach(icons.appNames, id: \.self) { name in
                    IconRow(identity: icons.identity(name: name))
                }
                .onDelete { offsets in
                    offsets.map { icons.appNames[$0] }.forEach(icons.forget)
                }
                HStack {
                    TextField("新增 App 名稱，例如 LINE", text: $newName)
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button("新增", action: add)
                        .disabled(NotificationIconStore.clean(newName) == nil)
                }
            } header: {
                Text("App")
            } footer: {
                Text("捷徑動作「傳送到 Galaxy Fit3」填了「App 名稱」，那個 App 就會出現在這裡。名稱要和捷徑裡填的一樣，大小寫不拘。")
            }

            Section("內建來源") {
                ForEach(ForwardedApp.allCases, id: \.self) { app in
                    IconRow(identity: icons.builtIn(app))
                }
            }

            Section("怎麼換成真正的 App 圖示") {
                Text("點那個 App 的「更換」›「從 App Store 下載」，搜尋並選擇那個 App。")
                Text("也可以選「從照片選擇」：在主畫面截圖，在「照片」裁成只剩圖示的正方形，再選那張圖。")
                Text("圖示會加上圓角，四周是黑色（手環的背景色）。圖片只存在這支 iPhone 上。")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("通知圖示")
    }

    @MainActor
    private func downloadPresets() async {
        downloading = true
        downloadResult = ""
        var failed: [String] = []
        for preset in AppStoreIcons.presets {
            do {
                let app = try await AppStoreIcons.app(for: preset)
                let image = try await AppStoreIcons.icon(for: app)
                icons.remember(preset.name)
                icons.setPicture(image, for: icons.identity(name: preset.name))
            } catch {
                failed.append(preset.name)
            }
        }
        downloading = false
        downloadResult = failed.isEmpty ? "已下載 \(AppStoreIcons.presets.count) 個圖示。"
            : "\(failed.joined(separator: "、")) 下載失敗，請確認網路後再試一次。"
    }

    private func add() {
        guard let name = NotificationIconStore.clean(newName) else { return }
        icons.remember(name)
        newName = ""
    }
}

private struct IconRow: View {
    let identity: NotificationIconStore.Identity
    @ObservedObject var icons = NotificationIconStore.shared
    @State var item: PhotosPickerItem?
    @State var failed = false
    @State var showPhotos = false
    @State var showSearch = false

    var body: some View {
        let _ = icons.revision
        HStack(spacing: 12) {
            Image(uiImage: icons.icon(for: identity, size: 112))
                .resizable()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            Text(identity.name)
            Spacer()
            Menu {
                Button("從 App Store 下載…") { showSearch = true }
                Button("從照片選擇…") { showPhotos = true }
                if icons.picture(for: identity) != nil {
                    Button("還原成預設圖示", role: .destructive) { icons.setPicture(nil, for: identity) }
                }
            } label: {
                Text("更換")
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $item, matching: .images)
        .sheet(isPresented: $showSearch) {
            AppStoreIconSearch(identity: identity)
        }
        .onChange(of: item) { _, newItem in
            guard let newItem else { return }
            Task { @MainActor in
                if let data = try? await newItem.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    icons.setPicture(image, for: identity)
                } else {
                    failed = true
                }
                item = nil
            }
        }
        .alert("無法讀取這張圖片", isPresented: $failed) {
            Button("好", role: .cancel) {}
        }
    }
}

/// Searches the App Store and uses the chosen app's icon for `identity`.
private struct AppStoreIconSearch: View {
    let identity: NotificationIconStore.Identity
    @Environment(\.dismiss) private var dismiss
    @State private var term = ""
    @State private var results: [AppStoreIcons.App] = []
    @State private var searching = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            List {
                if searching {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
                if !message.isEmpty {
                    Text(message).foregroundStyle(.secondary)
                }
                ForEach(results) { app in
                    Button {
                        Task { await choose(app) }
                    } label: {
                        HStack(spacing: 12) {
                            AsyncImage(url: app.artwork) { image in
                                image.resizable()
                            } placeholder: {
                                Color(uiColor: .tertiarySystemFill)
                            }
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).foregroundStyle(.primary).lineLimit(1)
                                Text(app.seller).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .disabled(searching)
                }
            }
            .navigationTitle("\(identity.name) 的圖示")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋 App Store")
            .onSubmit(of: .search) { Task { await search() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .task {
                term = identity.name
                await search()
            }
        }
    }

    @MainActor
    private func search() async {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searching = true
        message = ""
        do {
            results = try await AppStoreIcons.search(query)
            if results.isEmpty { message = "找不到符合的 App。" }
        } catch {
            results = []
            message = "無法連線到 App Store，請確認網路後再試一次。"
        }
        searching = false
    }

    @MainActor
    private func choose(_ app: AppStoreIcons.App) async {
        searching = true
        do {
            let image = try await AppStoreIcons.icon(for: app)
            NotificationIconStore.shared.setPicture(image, for: identity)
            dismiss()
        } catch {
            message = error.localizedDescription
        }
        searching = false
    }
}
