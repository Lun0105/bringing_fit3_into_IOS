// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Fit3Kit

/// Lists the faces installed on the band and switches between them.
struct WatchFaceView: View {
    @EnvironmentObject var band: BandManager

    var body: some View {
        List {
            Section {
                if band.faces.isEmpty {
                    if band.facesLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在讀取手環上的錶面…").foregroundStyle(.secondary)
                        }
                    } else {
                        Text(band.phase == .ready ? "還沒有讀到錶面清單，按右上角重新整理。" : "請先連線手環。")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(band.faces) { face in
                    Button {
                        if !face.current { band.selectWatchFace(face) }
                    } label: {
                        row(face)
                    }
                    .disabled(!face.selectable || band.facePending != nil || band.phase != .ready)
                }
            } header: {
                Text("手環上的錶面")
            } footer: {
                Text("只能切換手環上已經安裝的錶面。iPhone 無法安裝新錶面（需要傳統藍牙，iOS 不開放）。標示「請在手環上切換」的錶面，請在手環上長按錶面來切換。")
            }

            if !band.faceStatus.isEmpty {
                Section {
                    Text(band.faceStatus).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("錶面")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    band.loadWatchFaces()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(band.phase != .ready || band.facesLoading)
                .accessibilityLabel("重新整理")
            }
        }
        .onAppear {
            if band.faces.isEmpty && band.phase == .ready { band.loadWatchFaces() }
        }
    }

    private func row(_ face: WatchFaceCodec.Face) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(face.displayName).foregroundStyle(.primary)
                Text(face.selectable ? "樣式代號 \(face.sampler)" : "請在手環上切換")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if band.facePending == face {
                ProgressView()
            } else if face.current {
                Image(systemName: "checkmark").foregroundStyle(.tint)
                    .accessibilityLabel("目前使用中")
            }
        }
        .contentShape(Rectangle())
    }
}
