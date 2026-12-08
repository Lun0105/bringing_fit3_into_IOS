// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Charts
import Fit3Kit

/// Week or month trends: steps, sleep duration and timing, sleep stages, heart rate.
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
            sleepCard(days, stats: stats, interval: interval, ticks: ticks)
            stagesCard(days, interval: interval, ticks: ticks)
            heartCard(days, stats: stats, interval: interval, ticks: ticks)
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
                    .annotation(position: .top, alignment: .leading) {
                        Text("目標 \(goal.formatted())").font(.caption2).foregroundStyle(.secondary)
                    }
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

    private func heartCard(_ days: [DayTrend], stats: PeriodStats, interval: DateInterval, ticks: [Date]) -> some View {
        let bars: [HeartBar] = days.compactMap { d in
            guard let low = d.heartRateMin, let high = d.heartRateMax else { return nil }
            return HeartBar(day: d.day, low: low, high: high, resting: d.restingHeartRate)
        }
        let lows = bars.map(\.low)
        let highs = bars.map(\.high)
        return Card(title: "心率") {
            HStack {
                StatView(title: "平均靜息心率（估計）", value: stats.averageRestingHeartRate.map { "\($0)" } ?? "—",
                         unit: stats.averageRestingHeartRate == nil ? "" : "bpm")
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
                    ForEach(bars.filter { $0.resting != nil }) { b in
                        PointMark(x: .value("日期", b.day, unit: .day), y: .value("靜息", b.resting ?? 0))
                            .foregroundStyle(Color.primary)
                            .symbolSize(28)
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
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}
