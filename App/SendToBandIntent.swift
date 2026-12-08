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
/// "When I get a message" -> Send to Galaxy Fit3 (title = sender, text = message).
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

    static var parameterSummary: some ParameterSummary {
        Summary("把 \(\.$title)：\(\.$body) 以 \(\.$app) 傳送到手環")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = await BandManager.shared.deliver(
            OutgoingNotification(app: app.app, title: title.isEmpty ? app.app.displayName : title, body: body))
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
