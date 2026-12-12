// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Charts
import Fit3Kit

/// Week or month trends: steps, intensity minutes, sleep duration, timing and regularity, sleep
/// stages, heart rate and night heart rate.
struct TrendView: View {
    @EnvironmentObject var health: HealthStore
    let period: Calendar.Component   // .weekOfYear or .month
    @Binding var anchor: Date

    private struct SleepBar: Identifiable {
        let day: Date
        let top: Int      // minus bedtime minutes, so earlier times are higher
        let bottom: Int   // minus wake minutes
        var id: Date { day }
    }

    private struct StageBar: Identifiable {
        let day: Date
        let kind: SleepStage.Kind
        let minutes: Int
        var id: String { "\(day.timeIntervalSince1970)-\(kind.rawValue)" }
    }

    private struct IntensityBar: Identifiable {
        let day: Date
        let level: String
        let minutes: Int
        var id: String { "\(day.timeIntervalSince1970)-\(level)" }
    }

    private struct HeartBar: Identifiable {
        let day: Date
        let low: Int
        let high: Int
        let resting: Int?
        var id: Date { day }
    }

    private var isWeek: Bool { period == .weekOfYear }

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let interval = calendar.dateInterval(of: period, for: anchor)
            ?? DateInterval(start: today, duration: 7 * 86_400)
        let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
        let days = interval.start <= today ? health.trends(from: interval.start, to: min(lastDay, today)) : []
        let stats = PeriodStats(days)
        let ticks = tickDates(interval)
        VStack(spacing: 16) {
            navigator(interval, today: today)
            stepsCard(days, stats: stats, interval: interval, ticks: ticks)
            intensityCard(days, stats: stats, interval: interval, ticks: ticks)
            exerciseCard(days, stats: stats, interval: interval, ticks: ticks)
            sleepCard(days, stats: stats, interval: interval, ticks: ticks)
            stagesCard(days, interval: interval, ticks: ticks)
            heartCard(days, stats: stats, interval: interval, ticks: ticks,
                      nightBaseline: health.nightHeartRateBaseline(before: interval.start))
        }
    }

    // MARK: Navigation

    private func navigator(_ interval: DateInterval, today: Date) -> some View {
        let calendar = Calendar.current
        let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
        let title = isWeek ? "\(Fmt.shortDay(interval.start)) – \(Fmt.shortDay(lastDay))" : Fmt.month(interval.start)
        return HStack {
            Button {
                anchor = calendar.date(byAdding: period, value: -1, to: anchor) ?? anchor
            } label: {
                Image(systemName: "chevron.left").padding(8)
            }
            .disabled(interval.start <= health.earliestAllowedDay)
            .accessibilityLabel(isWeek ? "上一週" : "上個月")

            Spacer()
            Text(title).font(.headline)
            Spacer()

            Button {
                anchor = calendar.date(byAdding: period, value: 1, to: anchor) ?? anchor
            } label: {
                Image(systemName: "chevron.right").padding(8)
            }
            .disabled(interval.end > today)
            .accessibilityLabel(isWeek ? "下一週" : "下個月")
        }
        .buttonStyle(.borderless)
    }

    /// Every day for a week, every seventh day for a month.
    private func tickDates(_ interval: DateInterval) -> [Date] {
        let calendar = Calendar.current
        var out: [Date] = []
        var day = interval.start
        while day < interval.end {
            out.append(day)
            guard let next = calendar.date(byAdding: .day, value: isWeek ? 1 : 7, to: day) else { break }
            day = next
        }
        return out
    }

    private var tickFormat: Date.FormatStyle {
        isWeek ? Date.FormatStyle.dateTime.weekday(.narrow) : Date.FormatStyle.dateTime.day()
    }

    // MARK: Steps

    private func stepsCard(_ days: [DayTrend], stats: PeriodStats, interval: DateInterval, ticks: [Date]) -> some View {
        let goal = health.stepGoal
        let reached = days.filter { $0.steps >= goal }.count
        return Card(title: "步數") {
            HStack {
                StatView(title: "每天平均", value: stats.averageSteps.map { $0.formatted() } ?? "—", unit: "步")
                StatView(title: "總步數", value: stats.totalSteps.formatted(), unit: "步")
                StatView(title: "達成目標", value: "\(reached)", unit: "天")
            }
            Chart {
                ForEach(days, id: \.day) { d in
                    BarMark(x: .value("日期", d.day, unit: .day), y: .value("步數", d.steps))
                        .foregroundStyle(Palette.steps)
                        .cornerRadius(3)
                }
                RuleMark(y: .value("目標", goal))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            .chartXScale(domain: interval.start...interval.end)
            .chartXAxis {
                AxisMarks(values: ticks) { _ in
                    AxisGridLine().foregroundStyle(Palette.grid)
                    AxisValueLabel(format: tickFormat)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine().foregroundStyle(Palette.grid)
                    AxisValueLabel()
                }
            }
            .frame(height: 180)
            .accessibilityLabel("每天步數")
            Text("虛線是每日目標 \(goal.formatted()) 步。").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Intensity

    private static let moderateLabel = "中等強度"
    private static let vigorousLabel = "高強度"

    private func intensityCard(_ days: [DayTrend], stats: PeriodStats, interval: DateInterval, ticks: [Date]) -> some View {
        let bars: [IntensityBar] = days.flatMap { d -> [IntensityBar] in
            [IntensityBar(day: d.day, level: Self.moderateLabel, minutes: d.intensity.moderate),
             IntensityBar(day: d.day, level: Self.vigorousLabel, minutes: d.intensity.vigorous)]
        }
        let total = stats.intensity.weighted
        // A week shows its total; a month shows the average per 7 days of the days so far.
        let weekly = isWeek ? total : (days.isEmpty ? 0 : Int((Double(total) * 7 / Double(days.count)).rounded()))
        let target = IntensityAnalysis.weeklyTarget
        return Card(title: "活動強度") {
            HStack {
                StatView(title: isWeek ? "本週合計" : "平均每週", value: "\(weekly)", unit: "分鐘")
                StatView(title: "建議", value: "\(target)", unit: "分鐘")
                StatView(title: "達成", value: "\(Int((Double(weekly) * 100 / Double(target)).rounded()))", unit: "%")
            }
            if total == 0 {
                Text("這段期間沒有中等以上強度的活動。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Chart(bars) { b in
                    BarMark(x: .value("日期", b.day, unit: .day), y: .value("分鐘", b.minutes))
                        .foregroundStyle(by: .value("強度", b.level))
                }
                .chartForegroundStyleScale(domain: [Self.moderateLabel, Self.vigorousLabel],
                                           range: [Palette.steps, Palette.heart])
                .chartLegend(position: .bottom, alignment: .leading)
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis {
                    AxisMarks(values: ticks) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel(format: tickFormat)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel()
                    }
                }
                .frame(height: 160)
                .accessibilityLabel("每天中等與高強度活動分鐘數")
            }
            Text("每分鐘 \(IntensityAnalysis.moderateCadence) 步以上算中等強度、\(IntensityAnalysis.vigorousCadence) 步以上算高強度；"
                 + "手環記錄的運動，平均心率達最大心率 64% 以上算中等、77% 以上算高強度（需要設定年齡）。"
                 + "同一分鐘只算一次。合計時高強度 1 分鐘算 2 分鐘，對照世界衛生組織每週 \(target) 分鐘的建議。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Exercise

    private func exerciseCard(_ days: [DayTrend], stats: PeriodStats, interval: DateInterval, ticks: [Date]) -> some View {
        Card(title: "運動") {
            HStack {
                StatView(title: "次數", value: "\(stats.exerciseCount)", unit: "次")
                StatView(title: "總時間", value: stats.exerciseCount == 0 ? "—" : Fmt.duration(stats.exerciseMinutes))
                StatView(title: "總距離", value: stats.exerciseDistanceMeters > 0 ? Fmt.km(stats.exerciseDistanceMeters) : "—",
                         unit: stats.exerciseDistanceMeters > 0 ? "公里" : "")
            }
            if stats.exerciseCount == 0 {
                Text("這段期間沒有手環記錄的運動。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Chart(days.filter { $0.exerciseMinutes > 0 }, id: \.day) { d in
                    BarMark(x: .value("日期", d.day, unit: .day), y: .value("分鐘", d.exerciseMinutes))
                        .foregroundStyle(Palette.heart)
                        .cornerRadius(3)
                }
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis {
                    AxisMarks(values: ticks) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel(format: tickFormat)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel()
                    }
                }
                .frame(height: 160)
                .accessibilityLabel("每天運動分鐘數")
                Text("手環記錄的運動（自動偵測或在手環上開始），每天的運動分鐘數。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Sleep

    private func sleepCard(_ days: [DayTrend], stats: PeriodStats, interval: DateInterval, ticks: [Date]) -> some View {
        let bars: [SleepBar] = days.compactMap { d in
            d.mainSleep.map { SleepBar(day: d.day, top: -$0.bedtimeMinutes, bottom: -$0.wakeMinutes) }
        }
        return Card(title: "睡眠") {
            HStack {
                StatView(title: "平均睡眠", value: stats.averageSleepMinutes.map { Fmt.duration($0) } ?? "—")
                StatView(title: "平均入睡", value: stats.averageBedtimeMinutes.map { Fmt.clock($0) } ?? "—")
                StatView(title: "平均起床", value: stats.averageWakeMinutes.map { Fmt.clock($0) } ?? "—")
            }
            if bars.isEmpty {
                Text("這段期間沒有睡眠紀錄。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Chart(bars) { b in
                    BarMark(x: .value("日期", b.day, unit: .day),
                            yStart: .value("入睡", b.top),
                            yEnd: .value("起床", b.bottom))
                        .foregroundStyle(Palette.rem)
                        .cornerRadius(3)
                }
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis {
                    AxisMarks(values: ticks) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel(format: tickFormat)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .stride(by: 120)) { value in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel {
                            Text(Fmt.clock(-Int((value.as(Double.self) ?? 0).rounded())))
                        }
                    }
                }
                .frame(height: 200)
                .accessibilityLabel("每晚入睡到起床的時間")
                Text("每根長條是當天主要睡眠，從入睡（上）到起床（下）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let r = stats.regularity {
                Divider()
                Text("作息規律").font(.subheadline.weight(.semibold))
                HStack {
                    StatView(title: "入睡時間變動", value: "±\(r.bedtimeSpread)", unit: "分")
                    StatView(title: "起床時間變動", value: "±\(r.wakeSpread)", unit: "分")
                    StatView(title: "社會時差", value: r.socialJetlagMinutes.map { Fmt.duration($0) } ?? "—")
                }
                Text("變動是每晚入睡、起床時間的標準差，越小越規律。社會時差是週末（週六、週日醒來）與平日睡眠中點的差，兩邊都要有 2 晚以上才計算。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !bars.isEmpty {
                Text("有 \(SleepRegularity.minimumNights) 晚以上的睡眠紀錄後，會顯示作息規律。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func stagesCard(_ days: [DayTrend], interval: DateInterval, ticks: [Date]) -> some View {
        let bars: [StageBar] = days.flatMap { d -> [StageBar] in
            guard let stages = d.stages else { return [] }
            return SleepStage.Kind.displayOrder.reversed().map { StageBar(day: d.day, kind: $0, minutes: stages.minutes($0)) }
        }
        let staged = days.compactMap(\.stages)
        return Card(title: "睡眠階段") {
            if bars.isEmpty {
                Text("這段期間沒有完整的睡眠階段資料。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Chart(bars) { b in
                    BarMark(x: .value("日期", b.day, unit: .day), y: .value("分鐘", b.minutes))
                        .foregroundStyle(by: .value("階段", b.kind.label))
                }
                .chartForegroundStyleScale(domain: SleepStage.Kind.displayOrder.map(\.label),
                                           range: SleepStage.Kind.displayOrder.map(\.color))
                .chartLegend(position: .bottom, alignment: .leading)
                .chartXScale(domain: interval.start...interval.end)
                .chartXAxis {
                    AxisMarks(values: ticks) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel(format: tickFormat)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .stride(by: 120)) { value in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel {
                            Text("\(Int((value.as(Double.self) ?? 0).rounded()) / 60) 時")
                        }
                    }
                }
                .frame(height: 200)
                .accessibilityLabel("每晚各睡眠階段的時間")

                let total = staged.reduce(0) { $0 + $1.total }
                ForEach(SleepStage.Kind.displayOrder, id: \.self) { kind in
                    let minutes = staged.reduce(0) { $0 + $1.minutes(kind) }
                    HStack {
                        LegendSwatch(color: kind.color, label: kind.label)
                        Spacer()
                        Text("平均 \(Fmt.duration(minutes / max(1, staged.count)))").monospacedDigit()
                        Text(SleepEpisodeCard.share(minutes, of: total))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    // MARK: Heart rate

    private func heartCard(_ days: [DayTrend], stats: PeriodStats, interval: DateInterval, ticks: [Date],
                           nightBaseline: Int?) -> some View {
        let bars: [HeartBar] = days.compactMap { d in
            guard let low = d.heartRateMin, let high = d.heartRateMax else { return nil }
            return HeartBar(day: d.day, low: low, high: high, resting: d.restingHeartRate)
        }
        let nights = days.filter { $0.nightHeartRate != nil }
        let nightValues = nights.compactMap(\.nightHeartRate)
        let nightAverage = nightValues.isEmpty ? nil
            : Int((Double(nightValues.reduce(0, +)) / Double(nightValues.count)).rounded())
        let baseline = nightValues.isEmpty ? nil : nightBaseline
        let lows = bars.map(\.low) + nightValues + (baseline.map { [$0] } ?? [])
        let highs = bars.map(\.high) + (baseline.map { [$0 + NightHeartRateBaseline.notableRise] } ?? [])
        return Card(title: "心率") {
            HStack {
                StatView(title: "平均靜息心率（估計）", value: stats.averageRestingHeartRate.map { "\($0)" } ?? "—",
                         unit: stats.averageRestingHeartRate == nil ? "" : "bpm")
                StatView(title: "夜間平均心率", value: nightAverage.map { "\($0)" } ?? "—",
                         unit: nightAverage == nil ? "" : "bpm")
            }
            if bars.isEmpty {
                Text("這段期間沒有心率資料。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(bars) { b in
                        BarMark(x: .value("日期", b.day, unit: .day),
                                yStart: .value("最低", b.low),
                                yEnd: .value("最高", b.high),
                                width: .ratio(0.45))
                            .foregroundStyle(Palette.heart)
                            .cornerRadius(3)
                    }
                    if let baseline {
                        RectangleMark(xStart: .value("開始", interval.start), xEnd: .value("結束", interval.end),
                                      yStart: .value("平常", baseline),
                                      yEnd: .value("平常 +5", baseline + NightHeartRateBaseline.notableRise))
                            .foregroundStyle(Palette.rem.opacity(0.12))
                    }
                    ForEach(bars.filter { $0.resting != nil }) { b in
                        PointMark(x: .value("日期", b.day, unit: .day), y: .value("靜息", b.resting ?? 0))
                            .foregroundStyle(Color.primary)
                            .symbolSize(28)
                    }
                    ForEach(nights, id: \.day) { d in
                        PointMark(x: .value("日期", d.day, unit: .day), y: .value("夜間", d.nightHeartRate ?? 0))
                            .foregroundStyle(Palette.rem)
                            .symbol(.diamond)
                            .symbolSize(36)
                    }
                }
                .chartXScale(domain: interval.start...interval.end)
                .chartYScale(domain: max(0, (lows.min() ?? 50) - 10)...((highs.max() ?? 120) + 10))
                .chartXAxis {
                    AxisMarks(values: ticks) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel(format: tickFormat)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine().foregroundStyle(Palette.grid)
                        AxisValueLabel()
                    }
                }
                .frame(height: 200)
                .accessibilityLabel("每天心率範圍與估計靜息心率")
                HStack(spacing: 16) {
                    LegendSwatch(color: Palette.heart, label: "當天最低～最高")
                    HStack(spacing: 6) {
                        Circle().fill(Color.primary).frame(width: 8, height: 8)
                        Text("估計靜息心率")
                    }
                    if !nights.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "diamond.fill").font(.system(size: 8)).foregroundStyle(Palette.rem)
                            Text("夜間平均")
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let baseline {
                    Text("淡紫色區域是這段期間之前的平常夜間心率（\(baseline) bpm）到高 \(NightHeartRateBaseline.notableRise) bpm 的範圍；夜間平均高過這個範圍時，睡眠頁會提醒。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
