// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import AppIntents

enum ForwardedAppEntity: String, AppEnum {
    case messages, mail, other

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "來源 App"
    static var caseDisplayRepresentations: [ForwardedAppEntity: DisplayRepresentation] = [
        .messages: "訊息",
        .mail: "郵件",
        .other: "其他",
    ]

    var app: ForwardedApp {
        switch self {
        case .messages: return .messages
        case .mail: return .mail
        case .other: return .other
        }
    }
}

/// Shortcuts action "傳送到 Galaxy Fit3". Used from a personal automation, e.g.
/// "When I get a notification from LINE" -> Send to Galaxy Fit3 (title = notification title,
/// text = notification body, app name = LINE).
struct SendToBandIntent: AppIntent {
    static var title: LocalizedStringResource = "傳送到 Galaxy Fit3"
    static var description = IntentDescription("在 Galaxy Fit3 手環上顯示一則通知。")
    static var openAppWhenRun = false

    @Parameter(title: "標題")
    var title: String

    @Parameter(title: "內容", default: "")
    var body: String

    @Parameter(title: "來源 App", default: .messages)
    var app: ForwardedAppEntity

    @Parameter(title: "App 名稱",
               description: "例如 LINE。手環會把每個 App 的通知分開，並顯示這個 App 的圖示。留空就用「來源 App」。")
    var appName: String?

    static var parameterSummary: some ParameterSummary {
        Summary("把 \(\.$title)：\(\.$body) 以 \(\.$appName) 傳送到手環") {
            \.$app
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let band = BandManager.shared
        let sender = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let appTitle = NotificationIconStore.clean(appName) ?? app.app.displayName
        // The band shows every notification of one app under the first one's title. So the title
        // is the app's name, which is right for the whole group, and the text says who sent it.
        let text = band.prefixSender && !sender.isEmpty && !body.hasPrefix(sender) ? "\(sender)：\(body)" : body
        let result = await band.deliver(
            OutgoingNotification(app: app.app,
                                 title: band.prefixSender || sender.isEmpty ? appTitle : title,
                                 body: text, appName: appName))
        return .result(value: result)
    }
}

/// Shortcuts action "讓手環響鈴": rings the band like an incoming call, e.g. from a
/// "When my alarm goes off" automation.
struct RingBandIntent: AppIntent {
    static var title: LocalizedStringResource = "讓手環響鈴"
    static var description = IntentDescription("讓 Galaxy Fit3 像來電一樣持續震動，直到在手環上按掉、執行「停止手環響鈴」或時間到。可以搭配「鬧鐘響起時」自動化。")
    static var openAppWhenRun = false

    @Parameter(title: "顯示文字", default: "鬧鐘")
    var label: String

    @Parameter(title: "最長秒數", description: "5 到 600 秒。", default: 60)
    var seconds: Int

    static var parameterSummary: some ParameterSummary {
        Summary("讓手環顯示 \(\.$label) 並響鈴，最多 \(\.$seconds) 秒")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = await BandManager.shared.ringAlarm(label: text.isEmpty ? "鬧鐘" : text,
                                                        seconds: min(600, max(5, seconds)))
        return .result(value: result)
    }
}

/// Shortcuts action "停止手環響鈴", e.g. from a "When my alarm is stopped" automation.
struct StopBandRingingIntent: AppIntent {
    static var title: LocalizedStringResource = "停止手環響鈴"
    static var description = IntentDescription("停止「讓手環響鈴」開始的震動。")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: BandManager.shared.stopAlarm())
    }
}

struct Fit3LinkShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SendToBandIntent(),
                    phrases: ["用 \(.applicationName) 傳送到手環"],
                    shortTitle: "傳送到手環",
                    systemImageName: "applewatch.radiowaves.left.and.right")
    }
}
