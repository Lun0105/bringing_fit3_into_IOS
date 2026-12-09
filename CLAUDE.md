# 給協助開發的 Claude

- 回覆一律使用繁體中文。
- 這個 repo 是公開的：不要提交任何健康資料、Samsung Health 匯出檔或個人資訊。
- 每次推送新功能後，回覆裡都要提醒：
  1. iPhone 目前裝的是哪個版本、最新版本是哪個（看 `TESTING.md`），以及更新步驟（`git pull`、`xcodegen`、Xcode ⌘R）。
  2. 哪些功能已推送但還沒安裝、哪些已安裝但還沒實測。
- 收到「已更新到某版本」或實測結果時，更新 `TESTING.md`。
- 協定核心在 `Fit3Kit/`（可在 Linux 用 `swift test` 測試）；`App/` 的 SwiftUI、HealthKit、CoreBluetooth 程式碼無法在雲端完整編譯，要請使用者在 Xcode 建置後回報錯誤。
