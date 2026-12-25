// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Charts
import Fit3Kit

/// Health data: a day view (step ring, summary tiles, timeline) and week/month trends.
struct HealthView: View {
    enum Scope: String, CaseIterable, Identifiable {
        case day = "日", week = "週", month = "月"
        var id: String { rawValue }
    }

    @EnvironmentObject var health: HealthStore
    @EnvironmentObject var band: BandManager
    @State private var scope: Scope = .day
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var anchor = Date()
    @State private var showScanner = false
    @ObservedObject private var buds = BudsManager.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !band.hasSavedBand {
                    Card(title: "尚未連接手環") {
                        Text("連接 Galaxy Fit3 後，手環的步數、心率、睡眠等資料會自動同步到這裡。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("搜尋 Galaxy Fit3") { showScanner = true }
                            .buttonStyle(.borderedProminent)
                    }
                }

                if buds.hasKnownEarbuds, !buds.battery.isEmpty {
                    NavigationLink { BudsView() } label: { BudsBatteryCard(buds: buds) }
                        .buttonStyle(.plain)
                }

                Picker("範圍", selection: $scope) {
                    ForEach(Scope.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                switch scope {
                case .day:
                    DayDashboard(day: $day)
                case .week:
                    TrendView(period: .weekOfYear, anchor: $anchor)
                case .month:
                    TrendView(period: .month, anchor: $anchor)
                }

                SyncCard()
            }
            .padding()
        }
        .background(Palette.page)
        .navigationTitle("健康資料")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showScanner) { ScannerView() }
        .onAppear { if buds.hasKnownEarbuds { buds.start("home") } }
        .onDisappear { buds.pause("home") }
    }
}

/// Galaxy Buds battery on the home screen: left, right and the case.
private struct BudsBatteryCard: View {
    @ObservedObject var buds: BudsManager

    var body: some View {
        Card {
            HStack(spacing: 6) {
                Image(systemName: "earbuds").foregroundStyle(.secondary)
                Text(buds.modelNumber ?? buds.broadcastModel ?? buds.name ?? "Galaxy Buds").font(.headline)
                Spacer()
                if let updated = buds.batteryUpdated {
                    Text(Self.updatedText(updated)).font(.caption).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            HStack {
                level("左耳", .left)
                level("右耳", .right)
                level("充電盒", .chargingCase)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func level(_ title: String, _ part: BudsGATT.Part) -> some View {
        let percent = buds.battery[part]
        return VStack(spacing: 2) {
            Text(percent.map { "\($0)%" } ?? "—")
                .font(.title3.weight(.semibold)).monospacedDigit()
                .foregroundStyle(percent.map { $0 <= 20 ? Color.red : Color.primary } ?? Color.secondary)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private static func updatedText(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 120 ? "剛剛更新" : "更新於 \(Fmt.time(date))"
    }
}

// MARK: - Day

struct DayDashboard: View {
    @EnvironmentObject var health: HealthStore
    @Binding var day: Date
    @State private var editingGoal = false

    var body: some View {
        let summary = health.summary(for: day)
        VStack(spacing: 16) {
            DayNavigator(day: $day)
            ringCard(summary)
            tiles(summary)
            timelineCard(summary)
        }
        .sheet(isPresented: $editingGoal) {
            StepGoalSheet().environmentObject(health)
        }
    }

    private func ringCard(_ s: DaySummary) -> some View {
        Card {
            HStack(spacing: 20) {
                Button {
                    editingGoal = true
                } label: {
                    StepRing(steps: s.steps, goal: health.stepGoal)
                }
                .buttonStyle(.plain)
                .accessibilityHint("點一下修改每日步數目標")

                VStack(alignment: .leading, spacing: 12) {
                    StatView(title: "距離", value: Fmt.km(s.distanceMeters), unit: "公里")
                    StatView(title: "活動熱量", value: "\(Int(s.kilocalories.rounded()))", unit: "大卡")
                    StatView(title: "活動時間", value: "\(s.activeMinutes)", unit: "分鐘")
                    let intensity = IntensityAnalysis.minutes(steps: s.stepIntervals, exercises: s.exercises,
                                                              maxHeartRate: health.age.map { HeartRateZones.maxHeartRate(age: $0) })
                    StatView(title: "中高強度", value: "\(intensity.moderate + intensity.vigorous)", unit: "分鐘")
                }
            }
            if s.steps > 0 {
                HourlyStepsChart(day: s.day, hourly: s.hourlySteps)
            }
        }
    }

    private func tiles(_ s: DaySummary) -> some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            NavigationLink {
                HeartRateDetailView(day: s.day)
            } label: {
                SummaryTile(icon: "heart.fill", tint: Palette.heart, title: "心率",
                            value: s.heartRates.last.map { "\($0.value)" } ?? "—", unit: "bpm",
                            detail: Self.rangeText(s.heartRates, unit: "bpm") ?? "沒有資料")
            }
            NavigationLink {
                SleepDetailView(day: s.day)
            } label: {
                SummaryTile(icon: "bed.double.fill", tint: Palette.rem, title: "睡眠",
                            value: s.sleeps.isEmpty ? "—" : Fmt.duration(s.totalSleepMinutes), unit: "",
                            detail: Self.sleepDetail(s))
            }
            NavigationLink {
                VitalDetailView(kind: .spo2, day: s.day)
            } label: {
                SummaryTile(icon: "drop.fill", tint: Palette.spo2, title: "血氧",
                            value: Self.average(s.spo2).map { "\($0)" } ?? "—", unit: "%",
                            detail: Self.rangeText(s.spo2, unit: "%") ?? "沒有資料")
            }
            NavigationLink {
                VitalDetailView(kind: .stress, day: s.day)
            } label: {
                SummaryTile(icon: "waveform.path.ecg", tint: Palette.stress, title: "壓力",
                            value: Self.average(s.stress).map { "\($0)" } ?? "—", unit: "",
                            detail: Self.rangeText(s.stress, unit: "") ?? "沒有資料")
            }
            NavigationLink {
                ExerciseListView(day: s.day)
            } label: {
                SummaryTile(icon: "figure.run", tint: Palette.heart, title: "運動",
                            value: s.exercises.isEmpty ? "—" : Fmt.duration(Self.exerciseMinutes(s.exercises)), unit: "",
                            detail: Self.exerciseDetail(s.exercises))
            }
        }
        .buttonStyle(.plain)
    }

    private func timelineCard(_ s: DaySummary) -> some View {
        let events = TimelineEvent.timeline(for: s)
        return Card(title: "時間軸") {
            if events.isEmpty {
                Text("這一天還沒有活動或睡眠紀錄。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.offset) { index, event in
                        if case .exercise(let e) = event {
                            NavigationLink {
                                ExerciseDetailView(exercise: e)
                            } label: {
                                TimelineRow(event: event, isLast: index == events.count - 1, showsChevron: true)
                            }
                            .buttonStyle(.plain)
                        } else {
                            TimelineRow(event: event, isLast: index == events.count - 1)
                        }
                    }
                }
            }
        }
    }

    // MARK: Text

    static func average(_ samples: [VitalSample]) -> Int? {
        guard !samples.isEmpty else { return nil }
        let total = samples.reduce(0) { $0 + $1.value }
        return Int((Double(total) / Double(samples.count)).rounded())
    }

    static func rangeText(_ samples: [VitalSample], unit: String) -> String? {
        guard let low = samples.map(\.value).min(), let high = samples.map(\.value).max() else { return nil }
        let suffix = unit.isEmpty ? "" : " \(unit)"
        return low == high ? "\(low)\(suffix)" : "\(low)–\(high)\(suffix)"
    }

    static func exerciseMinutes(_ exercises: [Exercise]) -> Int {
        Int((Double(exercises.reduce(0) { $0 + $1.activeSeconds }) / 60).rounded())
    }

    static func exerciseDetail(_ exercises: [Exercise]) -> String {
        guard !exercises.isEmpty else { return "沒有紀錄" }
        let meters = exercises.reduce(0) { $0 + ($1.distanceMeters ?? 0) }
        return meters > 0 ? "\(exercises.count) 次・\(Fmt.km(meters)) 公里" : "\(exercises.count) 次"
    }

    static func sleepDetail(_ s: DaySummary) -> String {
        guard let main = s.sleeps.filter(\.isNight).max(by: { $0.asleepMinutes < $1.asleepMinutes })
                ?? s.sleeps.max(by: { $0.asleepMinutes < $1.asleepMinutes }) else { return "沒有紀錄" }
        return "\(Fmt.time(main.episode.start))–\(Fmt.time(main.episode.end))"
    }
}

struct DayNavigator: View {
    @EnvironmentObject var health: HealthStore
    @Binding var day: Date

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let earliest = health.earliestAllowedDay
        HStack {
            Button {
                move(-1, earliest: earliest, today: today)
            } label: {
                Image(systemName: "chevron.left").padding(8)
            }
            .disabled(day <= earliest)
            .accessibilityLabel("前一天")

            Spacer()
            Text(Fmt.dayTitle(day)).font(.headline)
            Spacer()

            Button {
                move(1, earliest: earliest, today: today)
            } label: {
                Image(systemName: "chevron.right").padding(8)
            }
            .disabled(day >= today)
            .accessibilityLabel("後一天")
        }
        .buttonStyle(.borderless)
    }

    private func move(_ days: Int, earliest: Date, today: Date) {
        let calendar = Calendar.current
        guard let next = calendar.date(byAdding: .day, value: days, to: day) else { return }
        day = min(max(calendar.startOfDay(for: next), earliest), today)
    }
}

struct StepRing: View {
    let steps: Int
    let goal: Int

    var body: some View {
        let progress = goal > 0 ? Double(steps) / Double(goal) : 0
        ZStack {
            Circle()
                .stroke(Palette.steps.opacity(0.18), lineWidth: 16)
            Circle()
                .trim(from: 0, to: min(progress, 1))
                .stroke(Palette.steps, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Text(steps.formatted()).font(.title2.weight(.bold)).monospacedDigit()
                Text("/ \(goal.formatted()) 步").font(.caption).foregroundStyle(.secondary)
                if progress >= 1 {
                    Text("已達成").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 140, height: 140)
        .padding(4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("步數 \(steps)，目標 \(goal)")
    }
}

struct HourlyStepsChart: View {
    let day: Date
    let hourly: [Int]
    @State private var selected: Date?

    private struct Hour: Identifiable {
        let start: Date
        let steps: Int
        var id: Date { start }
    }

    var body: some View {
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        let hours: [Hour] = (0..<24).compactMap { h in
            calendar.date(byAdding: .hour, value: h, to: day).map { Hour(start: $0, steps: hourly[h]) }
        }
        let hit: Hour? = selected.flatMap { sel in
            hours.first { calendar.isDate($0.start, equalTo: sel, toGranularity: .hour) }
        }
        Chart {
            ForEach(hours) { item in
                BarMark(x: .value("時間", item.start, unit: .hour), y: .value("步數", item.steps))
                    .foregroundStyle(Palette.steps)
                    .cornerRadius(2)
            }
            if let hit {
                RuleMark(x: .value("時間", hit.start, unit: .hour))
                    .foregroundStyle(Color.secondary.opacity(0.4))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        ChartCallout(title: Self.hourRange(hit.start), value: "\(hit.steps) 步")
                    }
            }
        }
        .chartXScale(domain: day...end)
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
        .frame(height: 140)
        .accessibilityLabel("每小時步數")
    }

    static func hourRange(_ start: Date) -> String {
        let h = Calendar.current.component(.hour, from: start)
        return String(format: "%02d:00–%02d:00", h, (h + 1) % 24)
    }
}

struct SummaryTile: View {
    let icon: String
    let tint: Color
    let title: String
    let value: String
    let unit: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: icon).foregroundStyle(tint)
                }
                .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title2.weight(.bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct TimelineRow: View {
    let event: TimelineEvent
    let isLast: Bool
    var showsChevron = false

    private struct RowContent {
        let icon: String
        let tint: Color
        let title: String
        let detail: String
    }

    private var content: RowContent {
        switch event {
        case .wake(let s):
            let title = s.isNight ? "起床" : "小睡結束"
            let detail = "睡了 \(Fmt.duration(s.asleepMinutes))（\(Fmt.time(s.episode.start)) 入睡）"
            return RowContent(icon: s.isNight ? "sun.max.fill" : "moon.zzz.fill", tint: Palette.rem,
                           title: title, detail: detail)
        case .activity(let a):
            let minutes = max(1, Int(a.end.timeIntervalSince(a.start) / 60))
            return RowContent(icon: "figure.walk", tint: Palette.steps, title: "活動 \(minutes) 分鐘",
                           detail: "\(a.steps.formatted()) 步・\(Fmt.km(a.distanceMeters)) 公里")
        case .peakHeartRate(let v):
            return RowContent(icon: "heart.fill", tint: Palette.heart, title: "今日最高心率",
                           detail: "\(v.value) bpm")
        case .exercise(let e):
            var parts: [String] = []
            if let d = e.distanceMeters { parts.append("\(Fmt.km(d)) 公里") }
            if let s = e.steps { parts.append("\(s.formatted()) 步") }
            if let hr = e.meanHeartRate { parts.append("平均心率 \(hr)") }
            return RowContent(icon: e.icon, tint: Palette.heart, title: "\(e.name) \(e.minutes) 分鐘",
                           detail: parts.isEmpty ? "手環記錄的運動" : parts.joined(separator: "・"))
        }
    }

    var body: some View {
        let c = content
        HStack(alignment: .top, spacing: 12) {
            Text(Fmt.time(event.date))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
                .padding(.top, 6)
            VStack(spacing: 0) {
                Image(systemName: c.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(c.tint)
                    .frame(width: 28, height: 28)
                    .background(c.tint.opacity(0.15), in: Circle())
                if !isLast {
                    Rectangle().fill(Palette.grid).frame(width: 2).frame(minHeight: 18)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.subheadline.weight(.semibold))
                Text(c.detail).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            .padding(.bottom, isLast ? 0 : 12)
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).padding(.top, 8)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sync and settings

struct SyncCard: View {
    @EnvironmentObject var health: HealthStore
    @EnvironmentObject var band: BandManager
    @State private var importing = false

    var body: some View {
        Card(title: "同步") {
            if let at = health.lastRecordsAt {
                Text("上次收到資料：\(ContentView.short(at))").font(.subheadline)
            }
            if !band.healthStatus.isEmpty {
                Text(band.healthStatus).font(.footnote).foregroundStyle(.secondary)
            }
            if let error = health.loadError {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
            Button {
                band.requestHealthSync()
            } label: {
                Label("立即同步健康資料", systemImage: "arrow.triangle.2.circlepath")
            }
                .buttonStyle(.bordered)
                .disabled(band.phase != .ready)
            Button {
                importing = true
            } label: {
                Label("匯入 Samsung Health 資料…", systemImage: "tray.and.arrow.down")
            }
                .buttonStyle(.bordered)
            Text("資料只存在這支 iPhone 的 App 裡，刪除 App 才會清除。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $importing) {
            SamsungImportView().environmentObject(health)
        }
    }
}

struct StepGoalSheet: View {
    @EnvironmentObject var health: HealthStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $health.stepGoal, in: 1000...50000, step: 500) {
                        Text("\(health.stepGoal.formatted()) 步").monospacedDigit()
                    }
                } footer: {
                    Text("圓環會顯示今天的步數離目標還有多少。預設 6,000 步。")
                }
            }
            .navigationTitle("每日步數目標")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
