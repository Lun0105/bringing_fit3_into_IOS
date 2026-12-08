// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Fit3Kit

final class HealthInsightsTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    private func t(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    private func steps(_ start: Date, _ count: Int) -> StepInterval {
        StepInterval(start: start, end: start.addingTimeInterval(60), steps: count, walkSteps: count, runSteps: 0,
                     distanceMeters: Double(count) * 0.7, kilocalories: Double(count) * 0.04, durationMillis: 60_000)
    }

    private func hr(_ d: Date, _ v: Int) -> VitalSample { VitalSample(date: d, value: v) }

    // MARK: Zones

    func testZoneBoundaries() {
        let maxHR = HeartRateZones.maxHeartRate(age: 40)
        XCTAssertEqual(maxHR, 180)
        XCTAssertEqual(HeartRateZones.zone(bpm: 89, maxHeartRate: maxHR), .rest)
        XCTAssertEqual(HeartRateZones.zone(bpm: 90, maxHeartRate: maxHR), .warmUp)
        XCTAssertEqual(HeartRateZones.zone(bpm: 108, maxHeartRate: maxHR), .fatBurn)
        XCTAssertEqual(HeartRateZones.zone(bpm: 126, maxHeartRate: maxHR), .cardio)
        XCTAssertEqual(HeartRateZones.zone(bpm: 144, maxHeartRate: maxHR), .hard)
        XCTAssertEqual(HeartRateZones.zone(bpm: 162, maxHeartRate: maxHR), .peak)
        XCTAssertEqual(HeartRateZones.zone(bpm: 250, maxHeartRate: maxHR), .peak)
        XCTAssertEqual(HeartRateZones.lowerBound(.cardio, maxHeartRate: maxHR), 126)
        XCTAssertEqual(HeartRateZones.lowerBound(.warmUp, maxHeartRate: 195), 98)   // 97.5 rounds up
    }

    func testTimeInZonesCapsGaps() {
        let samples = [hr(t(2, 10, 0), 70), hr(t(2, 10, 5), 130), hr(t(2, 12, 0), 70)]
        let zones = HeartRateZones.timeInZones(samples, maxHeartRate: 180, window: 600, until: t(2, 12, 3))
        XCTAssertEqual(zones[.rest], 5 * 60 + 3 * 60)   // first: until next (5 min); last: until `end` (3 min)
        XCTAssertEqual(zones[.cardio], 600)             // gap of 115 min is capped at 10 min
        XCTAssertNil(zones[.peak])
    }

    // MARK: Resting heart rate

    func testRestingSkipsSleepAndWalking() {
        let sleep = SleepEpisode(id: "s", start: t(2, 0), end: t(2, 7), score: nil)
        let samples = [hr(t(2, 3), 45),            // asleep: ignored
                       hr(t(2, 9, 0), 50),         // walking at 9:02: ignored
                       hr(t(2, 10), 60), hr(t(2, 11), 62), hr(t(2, 12), 64), hr(t(2, 13), 90)]
        let walk = [steps(t(2, 9, 2), 100)]
        XCTAssertEqual(RestingHeartRate.estimate(heartRates: samples, sleeps: [sleep], steps: walk, lowest: 3), 62)
        XCTAssertNil(RestingHeartRate.estimate(heartRates: Array(samples.prefix(4)), sleeps: [sleep], steps: walk))
    }

    // MARK: Activity and timeline

    func testActivitySessions() {
        let intervals = [steps(t(2, 8, 0), 100), steps(t(2, 8, 3), 100), steps(t(2, 8, 8), 100),   // gaps 2 and 4 min
                         steps(t(2, 9, 0), 100),                                                  // alone: too few
                         steps(t(2, 18, 0), 400)]
        let sessions = ActivitySessions.find(intervals)
        XCTAssertEqual(sessions.map(\.steps), [300, 400])
        XCTAssertEqual(sessions[0].start, t(2, 8, 0))
        XCTAssertEqual(sessions[0].end, t(2, 8, 9))
        XCTAssertEqual(sessions[0].distanceMeters, 210, accuracy: 1e-9)
    }

    func testTimelineOrder() {
        let records: [HealthRecord] = [
            .sleep(SleepEpisode(id: "n", start: t(1, 23), end: t(2, 7), score: nil)),
            .steps(steps(t(2, 12, 0), 500)),
            .heartRate(hr(t(2, 12, 30), 120)), .heartRate(hr(t(2, 9), 70)),
        ]
        let day = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal)
        let events = TimelineEvent.timeline(for: day)
        XCTAssertEqual(events.map(\.date), [t(2, 7), t(2, 12), t(2, 12, 30)])
        if case .peakHeartRate(let v) = events[2] { XCTAssertEqual(v.value, 120) } else { XCTFail() }
    }

    // MARK: Trends

    func testDayTrendAndPeriodStats() {
        let records: [HealthRecord] = [
            .sleep(SleepEpisode(id: "n", start: t(1, 23, 30), end: t(2, 7), score: nil)),
            .sleepStage(SleepStage(sleepId: "n", start: t(1, 23, 30), end: t(2, 3), kind: .light)),
            .sleepStage(SleepStage(sleepId: "n", start: t(2, 3), end: t(2, 3, 30), kind: .awake)),
            .sleepStage(SleepStage(sleepId: "n", start: t(2, 3, 30), end: t(2, 7), kind: .deep)),
            .sleep(SleepEpisode(id: "nap", start: t(2, 14), end: t(2, 15), score: nil)),
            .steps(steps(t(2, 10), 1000)),
            .heartRate(hr(t(2, 16), 60)), .heartRate(hr(t(2, 17), 70)), .heartRate(hr(t(2, 18), 80)),
        ]
        let trend = DayTrend(HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal))
        XCTAssertEqual(trend.steps, 1000)
        XCTAssertEqual(trend.mainSleep, SleepTiming(bedtimeMinutes: -30, wakeMinutes: 7 * 60))   // night, not the nap
        XCTAssertEqual(trend.stages, StageMinutes(awake: 30, rem: 0, light: 210, deep: 210))
        XCTAssertEqual(trend.sleepMinutes, 420 + 60)
        XCTAssertEqual(trend.heartRateMin, 60)
        XCTAssertEqual(trend.heartRateMax, 80)
        XCTAssertEqual(trend.heartRateAverage, 70)
        XCTAssertEqual(trend.restingHeartRate, 70)

        let empty = DayTrend(HealthDaySummarizer.summary(of: [], day: t(3, 12), calendar: cal))
        XCTAssertNil(empty.mainSleep)
        XCTAssertNil(empty.stages)
        let stats = PeriodStats([trend, empty])
        XCTAssertEqual(stats.totalSteps, 1000)
        XCTAssertEqual(stats.averageSteps, 1000)          // the empty day is not averaged in
        XCTAssertEqual(stats.averageSleepMinutes, 480)
        XCTAssertEqual(stats.averageBedtimeMinutes, -30)
    }
}
