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
        let result = await BandManager.shared.deliver(
            OutgoingNotification(app: app.app,
                                 title: title.isEmpty ? (NotificationIconStore.clean(appName) ?? app.app.displayName) : title,
                                 body: body, appName: appName))
        return .result(value: result)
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
