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
                    chartCard(samples, exercises: summary.exercises)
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

    private func chartCard(_ samples: [VitalSample], exercises: [Exercise]) -> some View {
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
                ForEach(exercises.filter { $0.end > day && $0.start < end }, id: \.id) { e in
                    RectangleMark(xStart: .value("開始", max(e.start, day)), xEnd: .value("結束", min(e.end, end)),
                                  yStart: .value("心率", low), yEnd: .value("心率", high))
                        .foregroundStyle(Palette.heart.opacity(0.12))
                }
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
            Text(exercises.isEmpty ? "點住圖表可以看單一筆數值。"
                                   : "點住圖表可以看單一筆數值。淡紅色區塊是手環記錄的運動時段。")
                .font(.caption).foregroundStyle(.secondary)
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
                    let main = summary.sleeps.filter(\.isNight).max { $0.asleepMinutes < $1.asleepMinutes }
                    let baseline = main == nil ? nil : health.nightHeartRateBaseline(before: day)
                    ForEach(summary.sleeps, id: \.episode.id) { sleep in
                        SleepEpisodeCard(sleep: sleep,
                                         heartRateBaseline: sleep.episode.id == main?.episode.id ? baseline : nil)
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
    /// The usual night heart rate (only for the main night sleep).
    var heartRateBaseline: Int? = nil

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
                if !sleep.stages.isEmpty {
                    StatView(title: "醒來次數", value: "\(sleep.awakenings)", unit: "次")
                }
            }
            if let score = sleep.episode.score {
                StatView(title: "睡眠分數", value: "\(score)")
            }
            if !segments.isEmpty {
                TimelineRows(start: sleep.episode.start, end: sleep.episode.end, rows: SleepStage.Kind.displayOrder.map { kind -> TimelineRows.Row in
                    TimelineRows.Row(label: kind.label, color: kind.color,
                                     bars: sleep.stages.filter { $0.kind == kind }.map { ($0.start, $0.end) })
                })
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
            if let report = sleep.report {
                SleepNightReportView(episode: sleep.episode, report: report, showsMovementNote: sleep.stages.isEmpty,
                                     heartRateBaseline: heartRateBaseline)
            }
        }
    }

    static func share(_ minutes: Int, of total: Int) -> String {
        guard total > 0 else { return "" }
        return "\(Int((Double(minutes) / Double(total) * 100).rounded()))%"
    }
}

/// What the band measured during one sleep: wrist movement minute by minute, heart rate and SpO2.
/// No stages are inferred (see `SleepNightReport`).
struct SleepNightReportView: View {
    let episode: SleepEpisode
    let report: SleepNightReport
    /// Explain that the movement chart is not a stage chart (only when no stages are shown).
    let showsMovementNote: Bool
    var heartRateBaseline: Int? = nil

    private static let stillColor = Color.gray.opacity(0.45)
    private static let movingColor = Palette.steps

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !report.moving.isEmpty {
                Divider()
                Text("整晚動作").font(.subheadline.weight(.semibold))
                TimelineRows(start: episode.start, end: episode.end, rows: [
                    TimelineRows.Row(label: "有動作", color: Self.movingColor, bars: runs(true)),
                    TimelineRows.Row(label: "安穩", color: Self.stillColor, bars: runs(false)),
                ])
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("整晚動作：動作 \(report.movementCount) 次，安穩 \(report.stillPercent ?? 0)%")
                HStack {
                    StatView(title: "動作次數", value: "\(report.movementCount)", unit: "次")
                    StatView(title: "安穩比例", value: "\(report.stillPercent ?? 0)", unit: "%")
                    StatView(title: "最長安穩", value: Fmt.duration(report.longestStillMinutes))
                }
            }
            if report.lowestHeartRate != nil || report.lowestSpO2 != nil {
                if report.moving.isEmpty { Divider() }
                HStack {
                    if let low = report.lowestHeartRate, let average = report.averageHeartRate {
                        StatView(title: "心率 最低／平均", value: "\(low)／\(average)", unit: "bpm")
                    }
                    if let low = report.lowestSpO2 {
                        StatView(title: "血氧最低", value: "\(low)", unit: "%")
                        StatView(title: "血氧低於 90%", value: "\(report.spo2Below90)", unit: "筆")
                    }
                }
            }
            if let baseline = heartRateBaseline, let average = report.averageHeartRate,
               report.heartRateReadings >= NightHeartRateBaseline.minimumReadings {
                NightHeartRateComparison(average: average, baseline: baseline)
            }
            if let drops = report.spo2Drops {
                SpO2DropsView(report: report, drops: drops)
            }
            if showsMovementNote && !report.moving.isEmpty {
                Text("手環沒有提供睡眠階段。上面是每分鐘的手腕動作量，不是醒著或睡著的判斷；動作次數是連續有動作的段數。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Consecutive minutes that are (or are not) moving, as time ranges inside the sleep.
    private func runs(_ moving: Bool) -> [(Date, Date)] {
        var out: [(Date, Date)] = []
        var runStart: Int?
        for (i, m) in (report.moving + [!moving]).enumerated() {
            if m == moving {
                if runStart == nil { runStart = i }
            } else if let first = runStart {
                let a = report.start.addingTimeInterval(60 * Double(first))
                let b = min(episode.end, report.start.addingTimeInterval(60 * Double(i)))
                if b > a { out.append((max(a, episode.start), b)) }
                runStart = nil
            }
        }
        return out
    }
}

/// This night's average heart rate against the usual one (median of earlier nights).
struct NightHeartRateComparison: View {
    let average: Int
    let baseline: Int

    var body: some View {
        let diff = average - baseline
        let notable = diff >= NightHeartRateBaseline.notableRise
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("夜間平均心率比平常").font(.subheadline)
                Spacer()
                Text(diff == 0 ? "相同" : String(format: "%+d bpm", diff))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(notable ? Palette.awake : Color.primary)
            }
            Text("平常是 \(baseline) bpm：之前最多 \(NightHeartRateBaseline.window) 晚夜間平均心率的中位數（至少要有 \(NightHeartRateBaseline.minimumNights) 晚）。"
                 + (notable ? "感冒、熬夜、喝酒、壓力都可能讓夜間心率偏高；這不是醫療判斷。" : ""))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Night SpO2 drops, like the oxygen desaturation index, with its limits stated.
struct SpO2DropsView: View {
    let report: SleepNightReport
    let drops: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                StatView(title: "血氧下降", value: "\(drops)", unit: "次")
                if let perHour = report.spo2DropsPerHour {
                    StatView(title: "每小時", value: String(format: "%.1f", perHour), unit: "次")
                }
                if let baseline = report.spo2Baseline {
                    StatView(title: "這晚的基準", value: "\(baseline)", unit: "%")
                }
            }
            Text("血氧比這晚的中位數低 \(SleepNightReport.spo2DropPoints) 點以上、連續的分鐘算一次下降。類似醫療上的血氧下降指數（ODI），但手環是每分鐘平均值，短暫下降可能被平均掉；只供參考，不是睡眠呼吸中止的診斷。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Exercise

/// Every exercise the band recorded on one day.
struct ExerciseListView: View {
    @EnvironmentObject var health: HealthStore
    let day: Date

    var body: some View {
        let exercises = health.summary(for: day).exercises
        ScrollView {
            VStack(spacing: 16) {
                if exercises.isEmpty {
                    Card {
                        Text("這一天沒有運動。在手環上開始運動，或手環自動偵測到走路、跑步後，同步就會出現；走動時心率持續偏高的時段，App 也會算成運動。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    let meters = exercises.reduce(0) { $0 + ($1.distanceMeters ?? 0) }
                    let kcal = exercises.reduce(0) { $0 + ($1.kilocalories ?? 0) }
                    Card {
                        HStack {
                            StatView(title: "次數", value: "\(exercises.count)", unit: "次")
                            StatView(title: "總時間", value: Fmt.duration(DayDashboard.exerciseMinutes(exercises)))
                        }
                        HStack {
                            StatView(title: "總距離", value: meters > 0 ? Fmt.km(meters) : "—", unit: meters > 0 ? "公里" : "")
                            StatView(title: "總熱量", value: kcal > 0 ? "\(Int(kcal.rounded()))" : "—", unit: kcal > 0 ? "大卡" : "")
                        }
                    }
                    Card(title: "每一次運動") {
                        ForEach(exercises, id: \.id) { e in
                            NavigationLink {
                                ExerciseDetailView(exercise: e)
                            } label: {
                                ExerciseRow(exercise: e)
                            }
                            .buttonStyle(.plain)
                            if e.id != exercises.last?.id { Divider() }
                        }
                    }
                }
                if health.age == nil {
                    Text("到「心率」頁設定年齡後，App 才能用心率找出手環沒記到的運動（例如網球）。")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .background(Palette.page)
        .navigationTitle("運動・\(Fmt.dayTitle(day))")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ExerciseRow: View {
    let exercise: Exercise

    var body: some View {
        let e = exercise
        var parts = ["\(Fmt.time(e.start))–\(Fmt.time(e.end))", Fmt.duration(e.minutes)]
        if let d = e.distanceMeters { parts.append("\(Fmt.km(d)) 公里") }
        if let hr = e.meanHeartRate { parts.append("平均心率 \(hr)") }
        if e.isDetected { parts.append("App 依心率偵測") }
        return HStack(spacing: 12) {
            Image(systemName: e.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.heart)
                .frame(width: 32, height: 32)
                .background(Palette.heart.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).font(.subheadline.weight(.semibold))
                Text(parts.joined(separator: "・")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct ExerciseDetailView: View {
    @EnvironmentObject var health: HealthStore
    @Environment(\.dismiss) private var dismiss
    let exercise: Exercise
    @State private var confirmRemove = false

    var body: some View {
        // Read again, so a changed sport shows at once.
        let e = health.summary(for: exercise.start).exercises.first { $0.id == exercise.id } ?? exercise
        let samples = health.summary(for: e.start).heartRates.filter { $0.date >= e.start && $0.date <= e.end }
        ScrollView {
            VStack(spacing: 16) {
                Card(title: e.name) {
                    Text("\(Fmt.time(e.start)) – \(Fmt.time(e.end))").font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        StatView(title: "運動時間", value: Fmt.duration(e.minutes))
                        if let d = e.distanceMeters { StatView(title: "距離", value: Fmt.km(d), unit: "公里") }
                        if let k = e.kilocalories { StatView(title: "熱量", value: "\(Int(k.rounded()))", unit: "大卡") }
                    }
                    HStack {
                        if let s = e.steps { StatView(title: "步數", value: s.formatted(), unit: "步") }
                        if let speed = e.meanSpeed, let pace = Fmt.pace(speed) {
                            StatView(title: "平均配速", value: pace, unit: "／公里")
                        }
                        if let c = e.meanCadence {
                            StatView(title: "平均步頻", value: "\(c)", unit: "步／分")
                        }
                    }
                }
                if e.meanHeartRate != nil || e.maxHeartRate != nil {
                    Card(title: "心率") {
                        HStack {
                            if let v = e.minHeartRate { StatView(title: "最低", value: "\(v)", unit: "bpm") }
                            if let v = e.meanHeartRate { StatView(title: "平均", value: "\(v)", unit: "bpm") }
                            if let v = e.maxHeartRate { StatView(title: "最高", value: "\(v)", unit: "bpm") }
                        }
                        if samples.count >= 2 {
                            Chart(samples, id: \.date) { s in
                                LineMark(x: .value("時間", s.date), y: .value("心率", s.value))
                                    .foregroundStyle(Palette.heart)
                                    .interpolationMethod(.monotone)
                            }
                            .chartXScale(domain: e.start...e.end)
                            .frame(height: 140)
                            .accessibilityLabel("運動期間的心率")
                        }
                        if let age = health.age, let mean = e.meanHeartRate {
                            let maxHR = HeartRateZones.maxHeartRate(age: age)
                            Text("平均心率是最大心率（\(maxHR) bpm）的 \(Int((Double(mean) * 100 / Double(maxHR)).rounded()))%。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Card(title: "類型") {
                    Picker("類型", selection: Binding(get: { e.currentSport },
                                                    set: { health.setSport($0, for: e.id) })) {
                        ForEach(Sport.allCases, id: \.self) { sport in
                            Label(sport.name, systemImage: sport.icon).tag(sport)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("刪除這筆運動", role: .destructive) { confirmRemove = true }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(e.isDetected
                     ? "這段是 App 找出來的：走動期間心率至少連續 10 分鐘達到最大心率的 64%（中等強度）。手環每 10 分鐘量一次心率，所以開始和結束時間大約有 5 分鐘誤差；步數、距離、熱量是這段時間的步數紀錄加總。"
                     : "這是手環自己記錄的運動（自動偵測或在手環上開始）。")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .background(Palette.page)
        .navigationTitle(e.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("刪除這筆運動？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                health.removeExercise(e.id)
                dismiss()
            }
        } message: {
            Text("這筆運動不再顯示、不計入運動統計，也會從 Apple「健康」移除。")
        }
    }
}

// MARK: - SpO2 and stress

/// One row per category (a sleep stage, or still / moving): the name in its own column on the
/// left and its bars on the right, so names and bars can never overlap. Every row shares the
/// same time scale.
struct TimelineRows: View {
    struct Row {
        let label: String
        let color: Color
        let bars: [(Date, Date)]
    }

    let start: Date
    let end: Date
    let rows: [Row]

    private static let labelWidth: CGFloat = 64
    private static let barHeight: CGFloat = 16

    private struct Bar: Identifiable {
        let id: Int
        let start: Date
        let end: Date
    }

    var body: some View {
        let ticks = Self.ticks(from: start, to: end)
        VStack(spacing: 6) {
            ForEach(rows.indices, id: \.self) { index in
                let item = rows[index]
                let bars = item.bars.enumerated().map { Bar(id: $0.offset, start: $0.element.0, end: $0.element.1) }
                HStack(alignment: .top, spacing: 8) {
                    Text(item.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: Self.labelWidth, height: Self.barHeight, alignment: .leading)
                    row(bars, color: item.color, ticks: ticks)
                }
            }
            // Times in their own row: axis labels inside the charts could shift one row's plot.
            HStack(spacing: 8) {
                Color.clear.frame(width: Self.labelWidth, height: 1)
                GeometryReader { geo in
                    let total = max(1, end.timeIntervalSince(start))
                    ForEach(ticks, id: \.self) { tick in
                        let x = CGFloat(tick.timeIntervalSince(start) / total) * geo.size.width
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
        .chartXScale(domain: start...end)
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
                    if kind == .spo2,
                       let report = summary.sleeps.filter(\.isNight).max(by: { $0.asleepMinutes < $1.asleepMinutes })?.report,
                       let drops = report.spo2Drops {
                        Card(title: "夜間血氧下降") {
                            SpO2DropsView(report: report, drops: drops)
                        }
                    }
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
