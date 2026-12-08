// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import PhotosUI

/// App icons shown on the band next to forwarded notifications.
struct NotificationIconsView: View {
    @ObservedObject private var icons = NotificationIconStore.shared
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                Toggle("傳送 App 圖示", isOn: $icons.enabled)
            } footer: {
                Text("手環收到通知時會顯示這裡的圖示。如果手環上的通知出了問題，可以先關掉這個開關試試。")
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
                Text("1. 在 iPhone 主畫面截圖。")
                Text("2. 在「照片」編輯截圖，裁切成只剩那個 App 圖示的正方形。")
                Text("3. 回到這裡點那個 App 的「選擇圖片」，選剛剛裁好的圖。")
                Text("iOS 不讓 App 讀取其他 App 的圖示，所以要自己選圖片。圖片只存在這支 iPhone 上。")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("通知圖示")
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

    var body: some View {
        let _ = icons.revision
        HStack(spacing: 12) {
            Image(uiImage: icons.icon(for: identity, size: 112))
                .resizable()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            Text(identity.name)
            Spacer()
            if icons.picture(for: identity) != nil {
                Button("還原") { icons.setPicture(nil, for: identity) }
                    .buttonStyle(.borderless)
            }
            PhotosPicker(selection: $item, matching: .images) {
                Text("選擇圖片")
            }
            .buttonStyle(.borderless)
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
