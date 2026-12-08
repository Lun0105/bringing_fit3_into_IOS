// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Charts
import UIKit
import Fit3Kit

/// The band's health data for one day: activity, heart rate, SpO2, stress and sleep.
struct HealthView: View {
    @EnvironmentObject var health: HealthStore
    @EnvironmentObject var band: BandManager
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var selectedHour: Date?
    @State private var selectedHeartRate: Date?

    private var calendar: Calendar { .current }

    var body: some View {
        let summary = health.summary(for: day)
        List {
            dayPicker
            if !summary.hasAnyData {
                Section {
                    Text("這一天沒有手環資料。").foregroundStyle(.secondary)
                }
            }
            activitySection(summary)
            if !summary.heartRates.isEmpty { heartRateSection(summary.heartRates) }
            if !summary.spo2.isEmpty { spo2Section(summary.spo2) }
            if !summary.stress.isEmpty { stressSection(summary.stress) }
            sleepSection(summary)
            syncSection
        }
        .navigationTitle("健康資料")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: day) { _, _ in
            selectedHour = nil
            selectedHeartRate = nil
        }
    }

    // MARK: Day

    private var today: Date { calendar.startOfDay(for: Date()) }
    private var earliest: Date {
        let limit = calendar.date(byAdding: .day, value: -HealthStore.retentionDays, to: today)!
        return max(limit, min(health.earliestDay ?? today, today))
    }

    private var dayPicker: some View {
        Section {
            HStack {
                Button { move(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(day <= earliest)
                    .accessibilityLabel("前一天")
                Spacer()
                Text(Self.dayTitle(day, calendar: calendar)).font(.headline)
                Spacer()
                Button { move(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(day >= today)
                    .accessibilityLabel("後一天")
            }
            .buttonStyle(.borderless)
        }
    }

    private func move(_ days: Int) {
        if let next = calendar.date(byAdding: .day, value: days, to: day) {
            day = min(max(calendar.startOfDay(for: next), earliest), today)
        }
    }

    private var dayEnd: Date { calendar.date(byAdding: .day, value: 1, to: day)! }

    // MARK: Activity

    private func activitySection(_ s: DaySummary) -> some View {
        Section("活動") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    stat("步數", s.steps.formatted(), "")
                    stat("距離", String(format: "%.2f", s.distanceMeters / 1000), "公里")
                }
                GridRow {
                    stat("活動熱量", String(format: "%.0f", s.kilocalories), "大卡")
                    stat("活動時間", "\(s.activeMinutes)", "分鐘")
                }
            }
            .padding(.vertical, 4)

            if s.steps > 0 {
                let hours = (0..<24).map { HourSteps(hour: calendar.date(byAdding: .hour, value: $0, to: day)!,
                                                     steps: s.hourlySteps[$0]) }
                Chart {
                    ForEach(hours) { item in
                        BarMark(x: .value("時間", item.hour, unit: .hour), y: .value("步數", item.steps))
                            .foregroundStyle(Palette.steps)
                            .cornerRadius(2)
                    }
                    if let selectedHour,
                       let hit = hours.first(where: { calendar.isDate($0.hour, equalTo: selectedHour, toGranularity: .hour) }) {
                        RuleMark(x: .value("時間", hit.hour, unit: .hour))
                            .foregroundStyle(Color.secondary.opacity(0.4))
                            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                                callout(Self.hourRange(hit.hour, calendar: calendar), "\(hit.steps) 步")
                            }
                    }
                }
                .chartXScale(domain: day...dayEnd)
                .chartXAxis { hourAxis }
                .chartYAxis { leadingAxis }
                .chartXSelection(value: $selectedHour)
                .frame(height: 170)
                .accessibilityLabel("每小時步數")
            }
        }
    }

    // MARK: Vitals

    private func heartRateSection(_ samples: [VitalSample]) -> some View {
        let values = samples.map(\.value)
        return Section("心率") {
            HStack {
                stat("最低", "\(values.min()!)", "bpm")
                stat("平均", "\(values.reduce(0, +) / values.count)", "bpm")
                stat("最高", "\(values.max()!)", "bpm")
            }
            Chart {
                ForEach(samples, id: \.date) { s in
                    LineMark(x: .value("時間", s.date), y: .value("心率", s.value))
                        .foregroundStyle(Palette.heart)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.monotone)
                }
                if samples.count == 1, let only = samples.first {
                    PointMark(x: .value("時間", only.date), y: .value("心率", only.value)).foregroundStyle(Palette.heart)
                }
                if let selectedHeartRate, let hit = nearest(samples, to: selectedHeartRate) {
                    RuleMark(x: .value("時間", hit.date)).foregroundStyle(Color.secondary.opacity(0.4))
                    PointMark(x: .value("時間", hit.date), y: .value("心率", hit.value))
                        .foregroundStyle(Palette.heart).symbolSize(70)
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            callout(Self.time(hit.date), "\(hit.value) bpm")
                        }
                }
            }
            .chartXScale(domain: day...dayEnd)
            .chartXAxis { hourAxis }
            .chartYScale(domain: max(0, values.min()! - 10)...(values.max()! + 10))
            .chartYAxis { leadingAxis }
            .chartXSelection(value: $selectedHeartRate)
            .frame(height: 170)
            .accessibilityLabel("心率變化")
        }
    }

    private func spo2Section(_ samples: [VitalSample]) -> some View {
        let values = samples.map(\.value)
        return Section("血氧") {
            HStack {
                stat("最低", "\(values.min()!)", "%")
                stat("平均", "\(values.reduce(0, +) / values.count)", "%")
                stat("最高", "\(values.max()!)", "%")
            }
            ForEach(samples.reversed(), id: \.date) { s in
                LabeledContent(Self.time(s.date), value: "\(s.value)%")
            }
        }
    }

    private func stressSection(_ samples: [VitalSample]) -> some View {
        let values = samples.map(\.value)
        return Section {
            HStack {
                stat("最低", "\(values.min()!)", "")
                stat("平均", "\(values.reduce(0, +) / values.count)", "")
                stat("最高", "\(values.max()!)", "")
            }
            ForEach(samples.reversed(), id: \.date) { s in
                LabeledContent(Self.time(s.date), value: "\(s.value)")
            }
        } header: {
            Text("壓力")
        } footer: {
            Text("手環的壓力指數，0–100，越高代表壓力越大。")
        }
    }

    // MARK: Sleep

    @ViewBuilder
    private func sleepSection(_ s: DaySummary) -> some View {
        if s.sleeps.isEmpty {
            Section("睡眠") {
                Text("這一天沒有睡眠紀錄（睡眠算在醒來的那一天）。").foregroundStyle(.secondary)
            }
        } else {
            Section {
                LabeledContent("總睡眠", value: Self.duration(s.totalSleepMinutes))
            } header: {
                Text("睡眠")
            } footer: {
                Text("睡眠算在醒來的那一天。")
            }
            ForEach(s.sleeps, id: \.episode.id) { sleep in
                sleepEpisode(sleep)
            }
        }
    }

    private func sleepEpisode(_ sleep: SleepSummary) -> some View {
        Section {
            LabeledContent(sleep.isNight ? "夜間睡眠" : "小睡",
                           value: "\(Self.time(sleep.episode.start)) – \(Self.time(sleep.episode.end))")
            LabeledContent("睡著", value: Self.duration(sleep.asleepMinutes))
            if let score = sleep.episode.score { LabeledContent("睡眠分數", value: "\(score)") }
            if !sleep.stages.isEmpty {
                Chart(Array(sleep.stages.enumerated()), id: \.offset) { _, stage in
                    RectangleMark(xStart: .value("開始", stage.start), xEnd: .value("結束", stage.end),
                                  y: .value("階段", stage.kind.label))
                        .foregroundStyle(by: .value("階段", stage.kind.label))
                }
                .chartForegroundStyleScale(domain: SleepStage.Kind.displayOrder.map(\.label),
                                           range: SleepStage.Kind.displayOrder.map(\.color))
                .chartYScale(domain: SleepStage.Kind.displayOrder.map(\.label))
                .chartXScale(domain: sleep.episode.start...sleep.episode.end)
                .chartLegend(.hidden)   // the y axis already names every row
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
                        AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
                    }
                }
                .frame(height: 150)
                .accessibilityLabel("睡眠階段")

                ForEach(SleepStage.Kind.displayOrder, id: \.self) { kind in
                    LabeledContent {
                        Text(Self.duration(sleep.minutes(kind)))
                    } label: {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 2).fill(kind.color).frame(width: 10, height: 10)
                            Text(kind.label)
                        }
                    }
                }
                LabeledContent("醒來次數", value: "\(sleep.awakenings)")
                if !sleep.stagesComplete {
                    Text("睡眠階段資料不完整，「睡著」以整段睡眠時間計算。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Sync

    private var syncSection: some View {
        Section {
            if let at = health.lastRecordsAt {
                LabeledContent("上次收到資料", value: ContentView.short(at))
            }
            if !band.healthStatus.isEmpty {
                Text(band.healthStatus).font(.footnote).foregroundStyle(.secondary)
            }
            if let error = health.loadError {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
            Button("立即同步健康資料") { band.requestHealthSync() }
                .disabled(band.phase != .ready)
        } footer: {
            Text("資料只存在這支 iPhone 的 App 裡，保留 \(HealthStore.retentionDays) 天。手環上已有的舊資料，會在第一次同步時一併傳來。")
        }
    }

    // MARK: Pieces

    private func stat(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title3.weight(.semibold)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func callout(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    }

    private var leadingAxis: some AxisContent {
        AxisMarks(position: .leading) { _ in
            AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
            AxisValueLabel()
        }
    }

    private var hourAxis: some AxisContent {
        AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
            AxisGridLine().foregroundStyle(Color.secondary.opacity(0.2))
            AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)))
        }
    }

    private func nearest(_ samples: [VitalSample], to date: Date) -> VitalSample? {
        samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    // MARK: Formatting

    static func dayTitle(_ day: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(day) { return "今天" }
        if calendar.isDateInYesterday(day) { return "昨天" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hant_TW")
        f.dateFormat = "M月d日 EEEE"
        return f.string(from: day)
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hant_TW")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    static func hourRange(_ hour: Date, calendar: Calendar) -> String {
        let h = calendar.component(.hour, from: hour)
        return String(format: "%02d:00–%02d:00", h, (h + 1) % 24)
    }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) 小時 \(minutes % 60) 分" : "\(minutes) 分"
    }
}

private struct HourSteps: Identifiable {
    let hour: Date
    let steps: Int
    var id: Date { hour }
}

// MARK: - Colors

/// Validated categorical steps for the light and dark surfaces (worst adjacent CVD ΔE 22.2 light,
/// 15.1 dark). The light orange and aqua are below 3:1 on white, so every sleep row is also named
/// on the axis and listed with its minutes.
enum Palette {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    static let steps = dynamic(0x257de0, 0x338ced)
    static let heart = dynamic(0xec4647, 0xeb6263)
    static let awake = dynamic(0xf47230, 0xe76624)
    static let rem = dynamic(0x6a4ce2, 0x9887ef)
    static let light = dynamic(0x00b894, 0x00a888)
    static let deep = dynamic(0x257de0, 0x338ced)
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

extension SleepStage.Kind {
    /// Top to bottom in the stage chart.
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
