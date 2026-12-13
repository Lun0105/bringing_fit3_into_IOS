// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import Fit3Kit

// MARK: - Colors

/// Validated categorical steps for the light and dark surfaces (sleep stages: worst adjacent CVD
/// ΔE 22.2 light, 15.1 dark). The light orange and aqua are below 3:1 on white, so every stage is
/// also named in text (axis labels, legends and minute lists).
enum Palette {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
    }
    static let steps = dynamic(0x257de0, 0x338ced)
    static let heart = dynamic(0xec4647, 0xeb6263)
    static let awake = dynamic(0xf47230, 0xe76624)
    static let rem = dynamic(0x6a4ce2, 0x9887ef)
    static let light = dynamic(0x00b894, 0x00a888)
    static let deep = dynamic(0x257de0, 0x338ced)
    static let spo2 = dynamic(0x00b894, 0x00a888)
    static let stress = dynamic(0xf47230, 0xe76624)

    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let page = Color(uiColor: .systemGroupedBackground)
    static let grid = Color.secondary.opacity(0.2)
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

// MARK: - Formatting

enum Fmt {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hant_TW")
        f.dateFormat = format
        return f
    }
    private static let timeFormatter = formatter("HH:mm")
    private static let dayFormatter = formatter("M月d日 EEEE")
    private static let shortDayFormatter = formatter("M月d日")
    private static let monthFormatter = formatter("y年M月")

    static func time(_ date: Date) -> String { timeFormatter.string(from: date) }

    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "今天" }
        if calendar.isDateInYesterday(day) { return "昨天" }
        return dayFormatter.string(from: day)
    }

    static func shortDay(_ day: Date) -> String { shortDayFormatter.string(from: day) }
    static func month(_ day: Date) -> String { monthFormatter.string(from: day) }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) 小時 \(minutes % 60) 分" : "\(minutes) 分"
    }

    /// Minutes from midnight (may be negative for the evening before) as "HH:mm".
    static func clock(_ minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    static func km(_ meters: Double) -> String { String(format: "%.2f", meters / 1000) }

    /// Pace from a speed in m/s, as minutes'seconds" per kilometre.
    static func pace(_ metersPerSecond: Double) -> String? {
        guard metersPerSecond > 0.2 else { return nil }
        let seconds = Int((1000 / metersPerSecond).rounded())
        return String(format: "%d'%02d\"", seconds / 60, seconds % 60)
    }
}

// MARK: - Exercises

extension Sport {
    var name: String {
        switch self {
        case .other: return "其他運動"
        case .walking: return "走路"
        case .running: return "跑步"
        case .tennis: return "網球"
        case .badminton: return "羽球"
        case .tableTennis: return "桌球"
        case .basketball: return "籃球"
        case .soccer: return "足球"
        case .volleyball: return "排球"
        case .cycling: return "騎自行車"
        case .hiking: return "登山"
        case .strength: return "重量訓練"
        }
    }

    var icon: String {
        switch self {
        case .other: return "figure.mixed.cardio"
        case .walking: return "figure.walk"
        case .running: return "figure.run"
        case .tennis: return "figure.tennis"
        case .badminton: return "figure.badminton"
        case .tableTennis: return "figure.table.tennis"
        case .basketball: return "figure.basketball"
        case .soccer: return "figure.soccer"
        case .volleyball: return "figure.volleyball"
        case .cycling: return "figure.outdoor.cycle"
        case .hiking: return "figure.hiking"
        case .strength: return "figure.strengthtraining.traditional"
        }
    }
}

extension Exercise {
    /// What the user chose, else the band's type. Only the codes Samsung documents for the band
    /// (0, 1001, 1002) are named.
    var name: String {
        if let sport { return sport.name }
        switch type {
        case Exercise.walking: return "走路"
        case Exercise.running: return "跑步"
        case 0: return "其他運動"
        default: return "運動（類型 \(type)）"
        }
    }

    var icon: String {
        if let sport { return sport.icon }
        switch type {
        case Exercise.walking: return "figure.walk"
        case Exercise.running: return "figure.run"
        default: return "figure.mixed.cardio"
        }
    }

    /// The sport shown in the type menu.
    var currentSport: Sport {
        if let sport { return sport }
        switch type {
        case Exercise.walking: return .walking
        case Exercise.running: return .running
        default: return .other
        }
    }

    /// Found by the app from heart rate, not recorded by the band.
    var isDetected: Bool { ExerciseDetection.isDetected(self) }

    var minutes: Int { max(1, Int((Double(activeSeconds) / 60).rounded())) }
}

// MARK: - Shared pieces

struct Card<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title).font(.headline)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct StatView: View {
    let title: String
    let value: String
    var unit: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title3.weight(.semibold)).monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ChartCallout: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(Color(uiColor: .secondaryLabel))
            Text(value).font(.caption.weight(.semibold)).foregroundStyle(Color(uiColor: .label))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        // A solid colour: a material behind a chart annotation can render as a black box.
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

/// A small coloured square next to a text label (identity is never colour alone).
struct LegendSwatch: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(label)
        }
    }
}

// MARK: - Model helpers

extension SleepStage.Kind {
    /// Top to bottom in stage charts.
    static let displayOrder: [SleepStage.Kind] = [.awake, .rem, .light, .deep]

    var label: String {
        switch self {
        case .awake: return "清醒"
        case .rem: return "快速動眼"
        case .light: return "淺眠"
        case .deep: return "深眠"
        }
    }

    var color: Color {
        switch self {
        case .awake: return Palette.awake
        case .rem: return Palette.rem
        case .light: return Palette.light
        case .deep: return Palette.deep
        }
    }
}

extension SleepSummary {
    func minutes(_ kind: SleepStage.Kind) -> Int {
        switch kind {
        case .awake: return awakeMinutes
        case .rem: return remMinutes
        case .light: return lightMinutes
        case .deep: return deepMinutes
        }
    }
}

extension StageMinutes {
    func minutes(_ kind: SleepStage.Kind) -> Int {
        switch kind {
        case .awake: return awake
        case .rem: return rem
        case .light: return light
        case .deep: return deep
        }
    }
}

extension HeartRateZone {
    var label: String {
        switch self {
        case .rest: return "休息"
        case .warmUp: return "暖身"
        case .fatBurn: return "燃脂"
        case .cardio: return "有氧"
        case .hard: return "高強度"
        case .peak: return "極限"
        }
    }
}

extension WatchFaceCodec.Face {
    var displayName: String {
        if let name, WatchFaceCodec.namedId(name) == nil { return name }
        return "錶面 \(faceId)"
    }
}

extension HealthStore {
    /// The oldest day the app lets you look at.
    var earliestAllowedDay: Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return min(earliestDay ?? today, today)
    }
}
