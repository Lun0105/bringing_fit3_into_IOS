// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Charts
import Fit3Kit

// MARK: - Heart rate

struct HeartRateDetailView: View {
    @EnvironmentObject var health: HealthStore
    let day: Date
    @State private var selected: Date?

    private struct ZoneRow: Identifiable {
        let zone: HeartRateZone
        let minutes: Int
        let range: String
        var id: Int { zone.rawValue }
    }

    var body: some View {
        let summary = health.summary(for: day)
        let samples = summary.heartRates
        ScrollView {
            VStack(spacing: 16) {
                if samples.isEmpty {
                    Card {
                        Text("這一天沒有心率資料。").foregroundStyle(.secondary)
                    }
                } else {
                    statsCard(samples, resting: RestingHeartRate.estimate(for: summary))
                    chartCard(samples)
                    zonesCard(samples)
                }
            }
            .padding()
        }
        .background(Palette.page)
        .navigationTitle("心率・\(Fmt.dayTitle(day))")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func statsCard(_ samples: [VitalSample], resting: Int?) -> some View {
        let values = samples.map(\.value)
        let average = Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
        return Card {
            HStack {
                StatView(title: "最低", value: "\(values.min() ?? 0)", unit: "bpm")
                StatView(title: "平均", value: "\(average)", unit: "bpm")
                StatView(title: "最高", value: "\(values.max() ?? 0)", unit: "bpm")
            }
            HStack {
                StatView(title: "估計靜息心率", value: resting.map { "\($0)" } ?? "—", unit: resting == nil ? "" : "bpm")
                StatView(title: "量測次數", value: "\(samples.count)", unit: "次")
            }
            Text("靜息心率是 App 的估計：清醒、而且前後 5 分鐘沒有走動時量到的心率中，最低 5 筆的平均（至少要有 3 筆）。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func chartCard(_ samples: [VitalSample]) -> some View {
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        let values = samples.map(\.value)
        let low = max(0, (values.min() ?? 60) - 10)
        let high = (values.max() ?? 100) + 10
        let hit: VitalSample? = selected.flatMap { sel in
            samples.min { abs($0.date.timeIntervalSince(sel)) < abs($1.date.timeIntervalSince(sel)) }
        }
        return Card(title: "全天心率") {
            Chart {
                ForEach(samples, id: \.date) { s in
                    LineMark(x: .value("時間", s.date), y: .value("心率", s.value))
                        .foregroundStyle(Palette.heart)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.monotone)
                }
                if samples.count == 1, let only = samples.first {
                    PointMark(x: .value("時間", only.date), y: .value("心率", only.value))
                        .foregroundStyle(Palette.heart)
                }
                if let hit {
                    RuleMark(x: .value("時間", hit.date)).foregroundStyle(Color.secondary.opacity(0.4))
                    PointMark(x: .value("時間", hit.date), y: .value("心率", hit.value))
                        .foregroundStyle(Palette.heart)
                        .symbolSize(70)
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            ChartCallout(title: Fmt.time(hit.date), value: "\(hit.value) bpm")
                        }
                }
            }
            .chartXScale(domain: day...end)
            .chartYScale(domain: low...high)
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine().foregroundStyle(Palette.grid)
                    AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine().foregroundStyle(Palette.grid)
                    AxisValueLabel()
                }
            }
            .chartXSelection(value: $selected)
            .frame(height: 200)
            .accessibilityLabel("全天心率變化")
            Text("點住圖表可以看單一筆數值。").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func zonesCard(_ samples: [VitalSample]) -> some View {
        if let age = health.age {
            let maxHR = HeartRateZones.maxHeartRate(age: age)
            let calendar = Calendar.current
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) ?? day
            let times = HeartRateZones.timeInZones(samples, maxHeartRate: maxHR, until: min(dayEnd, Date()))
            let rows: [ZoneRow] = HeartRateZone.allCases.reversed().map { zone in
                ZoneRow(zone: zone, minutes: Int((times[zone] ?? 0) / 60), range: Self.range(zone, maxHR: maxHR))
            }
            Card(title: "心率區間") {
                Chart(rows) { row in
                    BarMark(x: .value("分鐘", row.minutes), y: .value("區間", row.zone.label))
                        .foregroundStyle(Palette.heart)
                        .cornerRadius(3)
                        .annotation(position: .trailing) {
                            Text(Fmt.duration(row.minutes)).font(.caption).foregroundStyle(.secondary)
                        }
                }
                .chartYScale(domain: rows.map(\.zone.label))
                .chartXScale(domain: 0...(Int(Double(max(1, rows.map(\.minutes).max() ?? 1)) * 1.45) + 1))   // room for labels
                .chartXAxis(.hidden)
                .frame(height: 210)
                .accessibilityLabel("各心率區間的估計時間")

                ForEach(rows) { row in
                    HStack {
                        Text(row.zone.label)
                        Spacer()
                        Text(row.range).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
                ageStepper(age)
                Text("最大心率以「220 − 年齡」估計（\(maxHR) bpm）。手環每隔幾分鐘才量一次，每筆量測代表到下一筆為止、最多 10 分鐘，所以時間是估計值。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Card(title: "心率區間") {
                Text("心率區間需要用年齡估計最大心率。設定年齡後就會顯示。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("設定年齡") { health.age = 30 }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func ageStepper(_ age: Int) -> some View {
        Stepper(value: Binding(get: { health.age ?? age }, set: { health.age = $0 }), in: 10...100) {
            Text("年齡 \(age) 歲")
        }
    }

    static func range(_ zone: HeartRateZone, maxHR: Int) -> String {
        let low = HeartRateZones.lowerBound(zone, maxHeartRate: maxHR)
        let all = HeartRateZone.allCases
        guard let index = all.firstIndex(of: zone) else { return "" }
        if zone == .rest {
            return "< \(HeartRateZones.lowerBound(.warmUp, maxHeartRate: maxHR)) bpm"
        }
        if index + 1 < all.count {
            let next = HeartRateZones.lowerBound(all[index + 1], maxHeartRate: maxHR)
            return "\(low)–\(next - 1) bpm"
        }
        return "≥ \(low) bpm"
    }
}

// MARK: - Sleep

struct SleepDetailView: View {
    @EnvironmentObject var health: HealthStore
    let day: Date

    var body: some View {
        let summary = health.summary(for: day)
        ScrollView {
            VStack(spacing: 16) {
                if summary.sleeps.isEmpty {
                    Card {
                        Text("這一天沒有睡眠紀錄。睡眠算在醒來的那一天。").foregroundStyle(.secondary)
                    }
                } else {
                    Card {
                        HStack {
                            StatView(title: "總睡眠", value: Fmt.duration(summary.totalSleepMinutes))
                            StatView(title: "睡眠段數", value: "\(summary.sleeps.count)", unit: "段")
                        }
                        Text("睡眠算在醒來的那一天；重疊的睡眠只算一次。").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(summary.sleeps, id: \.episode.id) { sleep in
                        SleepEpisodeCard(sleep: sleep)
                    }
                }
            }
            .padding()
        }
        .background(Palette.page)
        .navigationTitle("睡眠・\(Fmt.dayTitle(day))")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SleepEpisodeCard: View {
    let sleep: SleepSummary

    private struct Segment: Identifiable {
        let index: Int
        let stage: SleepStage
        var id: Int { index }
    }

    var body: some View {
        let staged = SleepStage.Kind.displayOrder.reduce(0) { $0 + sleep.minutes($1) }
        let segments = sleep.stages.enumerated().map { Segment(index: $0.offset, stage: $0.element) }
        Card(title: sleep.isNight ? "夜間睡眠" : "小睡") {
            Text("\(Fmt.time(sleep.episode.start)) – \(Fmt.time(sleep.episode.end))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack {
                StatView(title: "睡著", value: Fmt.duration(sleep.asleepMinutes))
                StatView(title: "醒來次數", value: "\(sleep.awakenings)", unit: "次")
            }
            if let score = sleep.episode.score {
                StatView(title: "睡眠分數", value: "\(score)")
            }
            if !segments.isEmpty {
                SleepStageRows(episode: sleep.episode, stages: sleep.stages)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("睡眠階段")

                ForEach(SleepStage.Kind.displayOrder, id: \.self) { kind in
                    let minutes = sleep.minutes(kind)
                    HStack {
                        LegendSwatch(color: kind.color, label: kind.label)
                        Spacer()
                        Text(Self.share(minutes, of: staged)).foregroundStyle(.secondary).monospacedDigit()
                        Text(Fmt.duration(minutes)).monospacedDigit().frame(minWidth: 96, alignment: .trailing)
                    }
                    .font(.subheadline)
                }
            }
            if !sleep.stagesComplete {
                Text(sleep.stages.isEmpty ? "這段睡眠沒有睡眠階段資料，「睡著」以整段時間計算。"
                                          : "睡眠階段資料不完整，「睡著」以整段時間計算。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    static func share(_ minutes: Int, of total: Int) -> String {
        guard total > 0 else { return "" }
        return "\(Int((Double(minutes) / Double(total) * 100).rounded()))%"
    }
}

// MARK: - SpO2 and stress

/// One row per sleep stage: the name in its own column on the left and that stage's bars on
/// the right, so names and bars can never overlap. Every row shares the same time scale.
struct SleepStageRows: View {
    let episode: SleepEpisode
    let stages: [SleepStage]

    private static let labelWidth: CGFloat = 64
    private static let barHeight: CGFloat = 16

    private struct Bar: Identifiable {
        let id: Int
        let start: Date
        let end: Date
    }

    var body: some View {
        let ticks = Self.ticks(from: episode.start, to: episode.end)
        let kinds = SleepStage.Kind.displayOrder
        VStack(spacing: 6) {
            ForEach(kinds, id: \.self) { kind in
                let bars = stages.enumerated()
                    .filter { $0.element.kind == kind }
                    .map { Bar(id: $0.offset, start: $0.element.start, end: $0.element.end) }
                HStack(alignment: .top, spacing: 8) {
                    Text(kind.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: Self.labelWidth, height: Self.barHeight, alignment: .leading)
                    row(bars, color: kind.color, ticks: ticks)
                }
            }
            // Times in their own row: axis labels inside the charts could shift one row's plot.
            HStack(spacing: 8) {
                Color.clear.frame(width: Self.labelWidth, height: 1)
                GeometryReader { geo in
                    let total = max(1, episode.end.timeIntervalSince(episode.start))
                    ForEach(ticks, id: \.self) { tick in
                        let x = CGFloat(tick.timeIntervalSince(episode.start) / total) * geo.size.width
                        Text(Fmt.time(tick))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .position(x: min(max(x, 18), max(18, geo.size.width - 18)), y: 8)
                    }
                }
                .frame(height: 16)
            }
        }
    }

    private func row(_ bars: [Bar], color: Color, ticks: [Date]) -> some View {
        Chart(bars) { bar in
            RectangleMark(xStart: .value("開始", bar.start), xEnd: .value("結束", bar.end),
                          yStart: .value("下", 0), yEnd: .value("上", 1))
                .foregroundStyle(color)
        }
        .chartXScale(domain: episode.start...episode.end)
        .chartYScale(domain: 0...1)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: ticks) { _ in
                AxisGridLine().foregroundStyle(Palette.grid)
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { plot in
            plot.background(Color(uiColor: .tertiarySystemFill).opacity(0.5))
        }
        .frame(height: Self.barHeight)
    }

    /// Whole hours inside the episode, every 1, 2 or 3 hours depending on its length.
    static func ticks(from start: Date, to end: Date) -> [Date] {
        let calendar = Calendar.current
        let hours = end.timeIntervalSince(start) / 3600
        let step = hours <= 4 ? 1 : hours <= 8 ? 2 : 3
        guard var t = calendar.nextDate(after: start, matching: DateComponents(minute: 0, second: 0),
                                        matchingPolicy: .nextTime) else { return [] }
        var result: [Date] = []
        while t < end {
            if calendar.component(.hour, from: t) % step == 0 { result.append(t) }
            guard let next = calendar.date(byAdding: .hour, value: 1, to: t) else { break }
            t = next
        }
        return result
    }
}

struct VitalDetailView: View {
    enum Kind {
        case spo2, stress

        var title: String { self == .spo2 ? "血氧" : "壓力" }
        var unit: String { self == .spo2 ? "%" : "" }
        var color: Color { self == .spo2 ? Palette.spo2 : Palette.stress }
        var note: String {
            self == .spo2 ? "手環量到的血氧濃度（SpO₂）。這不是醫療器材的量測結果。"
                          : "手環的壓力指數，0–100，越高代表壓力越大。"
        }
    }

    @EnvironmentObject var health: HealthStore
    let kind: Kind
    let day: Date

    var body: some View {
        let summary = health.summary(for: day)
        let samples = kind == .spo2 ? summary.spo2 : summary.stress
        ScrollView {
            VStack(spacing: 16) {
                if samples.isEmpty {
                    Card {
                        Text("這一天沒有\(kind.title)資料。").foregroundStyle(.secondary)
                    }
                } else {
                    statsCard(samples)
                    chartCard(samples)
                    listCard(samples)
                }
            }
            .padding()
        }
        .background(Palette.page)
        .navigationTitle("\(kind.title)・\(Fmt.dayTitle(day))")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func statsCard(_ samples: [VitalSample]) -> some View {
        let values = samples.map(\.value)
        let average = Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
        return Card {
            HStack {
                StatView(title: "最低", value: "\(values.min() ?? 0)", unit: kind.unit)
                StatView(title: "平均", value: "\(average)", unit: kind.unit)
                StatView(title: "最高", value: "\(values.max() ?? 0)", unit: kind.unit)
            }
            Text(kind.note).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func chartCard(_ samples: [VitalSample]) -> some View {
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        let low = kind == .spo2 ? max(50, (samples.map(\.value).min() ?? 90) - 3) : 0
        return Card(title: "全天變化") {
            Chart(samples, id: \.date) { s in
                PointMark(x: .value("時間", s.date), y: .value(kind.title, s.value))
                    .foregroundStyle(kind.color)
                    .symbolSize(40)
            }
            .chartXScale(domain: day...end)
            .chartYScale(domain: low...100)
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine().foregroundStyle(Palette.grid)
                    AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine().foregroundStyle(Palette.grid)
                    AxisValueLabel()
                }
            }
            .frame(height: 180)
            .accessibilityLabel("\(kind.title)全天變化")
        }
    }

    private func listCard(_ samples: [VitalSample]) -> some View {
        Card(title: "每一筆量測") {
            ForEach(samples.reversed(), id: \.date) { s in
                HStack {
                    Text(Fmt.time(s.date)).monospacedDigit()
                    Spacer()
                    Text("\(s.value)\(kind.unit)").monospacedDigit()
                }
                .font(.subheadline)
                Divider()
            }
        }
    }
}
