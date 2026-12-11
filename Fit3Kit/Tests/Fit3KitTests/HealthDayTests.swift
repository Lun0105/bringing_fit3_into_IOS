// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Fit3Kit

final class HealthDayTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }()

    /// A local date in Asia/Taipei.
    private func t(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    private func steps(_ start: Date, _ count: Int, durationMillis: Int = 60_000) -> HealthRecord {
        .steps(StepInterval(start: start, end: start.addingTimeInterval(60), steps: count, walkSteps: count,
                            runSteps: 0, distanceMeters: Double(count) * 0.7, kilocalories: Double(count) * 0.04,
                            durationMillis: durationMillis))
    }

    private func stage(_ id: String, _ s: Date, _ e: Date, _ k: SleepStage.Kind) -> HealthRecord {
        .sleepStage(SleepStage(sleepId: id, start: s, end: e, kind: k))
    }

    // MARK: Merge

    func testResentStepBinKeepsGreaterCount() {
        var store: [String: HealthRecord] = [:]
        XCTAssertEqual(HealthRecordMerge.merge([steps(t(2, 9), 30)], into: &store), 1)
        XCTAssertEqual(HealthRecordMerge.merge([steps(t(2, 9), 20)], into: &store), 0)   // smaller: ignored
        XCTAssertEqual(HealthRecordMerge.merge([steps(t(2, 9), 30)], into: &store), 0)   // identical: no change
        XCTAssertEqual(HealthRecordMerge.merge([steps(t(2, 9), 30, durationMillis: 50_000)], into: &store), 0)
        XCTAssertEqual(HealthRecordMerge.merge([steps(t(2, 9), 42)], into: &store), 1)   // greater: replaces
        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(HealthDaySummarizer.summary(of: Array(store.values), day: t(2, 12), calendar: cal).steps, 42)
    }

    func testResentVitalIsNotDuplicated() {
        var store: [String: HealthRecord] = [:]
        let hr = HealthRecord.heartRate(VitalSample(date: t(2, 10), value: 72))
        HealthRecordMerge.merge([hr, hr], into: &store)
        HealthRecordMerge.merge([hr], into: &store)
        XCTAssertEqual(store.count, 1)
    }

    func testPrune() {
        var store: [String: HealthRecord] = [:]
        HealthRecordMerge.merge([steps(t(1, 9), 5), steps(t(5, 9), 7)], into: &store)
        HealthRecordMerge.prune(&store, olderThan: t(3, 0))
        XCTAssertEqual(store.values.map(\.latestDate), [t(5, 9).addingTimeInterval(60)])
    }

    // MARK: Day summary

    func testDayTotalsAndHourlySteps() {
        let records: [HealthRecord] = [
            steps(t(2, 0, 0), 10), steps(t(2, 8, 15), 100), steps(t(2, 8, 16), 50), steps(t(2, 23, 59), 7),
            steps(t(1, 23, 59), 999), steps(t(3, 0, 0), 999),                     // other days
            .heartRate(VitalSample(date: t(2, 14), value: 80)), .heartRate(VitalSample(date: t(2, 9), value: 60)),
            .heartRate(VitalSample(date: t(3, 1), value: 99)),
            .spo2(VitalSample(date: t(2, 3), value: 97)), .stress(VitalSample(date: t(2, 11), value: 30)),
        ]
        let d = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal)
        XCTAssertEqual(d.day, t(2, 0))
        XCTAssertEqual(d.steps, 167)
        XCTAssertEqual(d.distanceMeters, 167 * 0.7, accuracy: 1e-9)
        XCTAssertEqual(d.kilocalories, 167 * 0.04, accuracy: 1e-9)
        XCTAssertEqual(d.activeMinutes, 4)
        XCTAssertEqual(d.hourlySteps.count, 24)
        XCTAssertEqual(d.hourlySteps[0], 10)
        XCTAssertEqual(d.hourlySteps[8], 150)
        XCTAssertEqual(d.hourlySteps[23], 7)
        XCTAssertEqual(d.hourlySteps.reduce(0, +), d.steps)
        XCTAssertEqual(d.heartRates.map(\.value), [60, 80])          // sorted, other day excluded
        XCTAssertEqual(d.spo2.map(\.value), [97])
        XCTAssertEqual(d.stress.map(\.value), [30])
        XCTAssertTrue(d.hasAnyData)
        XCTAssertFalse(HealthDaySummarizer.summary(of: records, day: t(10, 12), calendar: cal).hasAnyData)
    }

    // MARK: Sleep

    func testNightSleepWithCompleteStagesBelongsToItsEndDay() {
        let id = "aa"
        let records: [HealthRecord] = [
            .sleep(SleepEpisode(id: id, start: t(1, 23), end: t(2, 7), score: 81)),
            stage(id, t(1, 23), t(2, 1), .light),
            stage(id, t(2, 1), t(2, 2), .deep),
            stage(id, t(2, 2), t(2, 2, 20), .awake),
            stage(id, t(2, 2, 20), t(2, 4), .rem),
            stage(id, t(2, 4), t(2, 4, 10), .awake),
            stage(id, t(2, 4, 10), t(2, 7), .light),
            stage("other", t(2, 1), t(2, 2), .deep),                       // other episode: ignored
        ]
        XCTAssertTrue(HealthDaySummarizer.summary(of: records, day: t(1, 12), calendar: cal).sleeps.isEmpty)
        let d = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal)
        XCTAssertEqual(d.sleeps.count, 1)
        let s = d.sleeps[0]
        XCTAssertTrue(s.stagesComplete)
        XCTAssertTrue(s.isNight)
        XCTAssertEqual(s.episode.score, 81)
        XCTAssertEqual(s.stages.count, 6)
        XCTAssertEqual(s.awakeMinutes, 30)
        XCTAssertEqual(s.lightMinutes, 120 + 170)
        XCTAssertEqual(s.deepMinutes, 60)
        XCTAssertEqual(s.remMinutes, 100)
        XCTAssertEqual(s.asleepMinutes, 8 * 60 - 30)
        XCTAssertEqual(s.awakenings, 2)
        XCTAssertEqual(d.totalSleepMinutes, 450)
    }

    func testNightReportFromMovementHeartRateAndSpO2() throws {
        let id = "ee"
        let ep = SleepEpisode(id: id, start: t(2, 0), end: t(2, 0, 10), score: nil)
        // Minutes past the end of the sleep (the last two) are left out.
        let values: [UInt16] = [0, 700, 3000, 65535, 700, 700, 700, 2000, 2001, 700, 9999, 9999]
        let records: [HealthRecord] = [
            .sleep(ep),
            .sleepMovement(SleepMovement(sleepId: id, start: t(2, 0), movement: values)),
            .heartRate(VitalSample(date: t(2, 0, 5), value: 55)),
            .heartRate(VitalSample(date: t(2, 0, 9), value: 61)),
            .heartRate(VitalSample(date: t(2, 1), value: 99)),          // after the sleep
            .spo2(VitalSample(date: t(2, 0, 3), value: 96)),
            .spo2(VitalSample(date: t(2, 0, 4), value: 88)),
            .spo2(VitalSample(date: t(2, 0, 5), value: 89)),
        ]
        let s = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal).sleeps[0]
        let r = try XCTUnwrap(s.report)
        XCTAssertEqual(r.moving, [false, false, true, true, false, false, false, false, true, false])
        XCTAssertEqual(r.start, t(2, 0))
        XCTAssertEqual(r.movementCount, 2)
        XCTAssertEqual(r.stillMinutes, 7)
        XCTAssertEqual(r.stillPercent, 70)
        XCTAssertEqual(r.longestStillMinutes, 4)            // 2,000 is still: only above it moves
        XCTAssertEqual(r.lowestHeartRate, 55)
        XCTAssertEqual(r.averageHeartRate, 58)
        XCTAssertEqual(r.lowestSpO2, 88)
        XCTAssertEqual(r.spo2Below90, 2)
        XCTAssertEqual(s.asleepMinutes, 10)                 // movement never changes sleep time

        // Rows starting half a minute before the sleep: the first whole minute inside it is used.
        let early = SleepMovement(sleepId: id, start: t(2, 0).addingTimeInterval(-30), movement: values)
        let shifted = try XCTUnwrap(SleepNightReport.make(episode: ep, movement: early, heartRates: [], spo2: []))
        XCTAssertEqual(shifted.start, t(2, 0).addingTimeInterval(30))
        XCTAssertEqual(shifted.moving.count, 10)

        // Movement of another night is ignored; without anything else there is no report.
        let other = SleepMovement(sleepId: "zz", start: t(2, 0), movement: values)
        XCTAssertNil(SleepNightReport.make(episode: ep, movement: other, heartRates: [], spo2: []))
        XCTAssertNil(HealthDaySummarizer.summary(of: [.sleep(ep)], day: t(2, 12), calendar: cal).sleeps[0].report)
    }

    func testIncompleteStagesCountWholeEpisode() {
        let id = "bb"
        let records: [HealthRecord] = [
            .sleep(SleepEpisode(id: id, start: t(2, 0), end: t(2, 6), score: nil)),
            stage(id, t(2, 0), t(2, 2), .light),                           // gap 02:00–03:00
            stage(id, t(2, 3), t(2, 3, 30), .awake),
            stage(id, t(2, 3, 30), t(2, 6), .deep),
        ]
        let s = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal).sleeps[0]
        XCTAssertFalse(s.stagesComplete)
        XCTAssertEqual(s.asleepMinutes, 360)
        XCTAssertEqual(s.awakeMinutes, 30)
    }

    func testContradictoryStagesAreIncomplete() {
        let id = "cc"
        let ep = SleepEpisode(id: id, start: t(2, 0), end: t(2, 2), score: nil)
        let rows = [SleepStage(sleepId: id, start: t(2, 0), end: t(2, 1, 30), kind: .light),
                    SleepStage(sleepId: id, start: t(2, 1), end: t(2, 2), kind: .deep)]
        XCTAssertFalse(SleepAnalysis.isComplete(ep, stages: rows))
    }

    func testStagesAreClippedToEpisode() {
        let id = "dd"
        let ep = SleepEpisode(id: id, start: t(2, 1), end: t(2, 3), score: nil)
        let all = [SleepStage(sleepId: id, start: t(2, 0), end: t(2, 2), kind: .light),
                   SleepStage(sleepId: id, start: t(2, 2), end: t(2, 4), kind: .deep),
                   SleepStage(sleepId: id, start: t(2, 5), end: t(2, 6), kind: .rem)]
        let rows = SleepAnalysis.stages(of: ep, in: all)
        XCTAssertEqual(rows.map(\.start), [t(2, 1), t(2, 2)])
        XCTAssertEqual(rows.map(\.end), [t(2, 2), t(2, 3)])
        XCTAssertTrue(SleepAnalysis.isComplete(ep, stages: rows))
    }

    func testNapIsNotNight() {
        let records: [HealthRecord] = [.sleep(SleepEpisode(id: "nap", start: t(2, 13), end: t(2, 14), score: nil))]
        let s = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal).sleeps[0]
        XCTAssertFalse(s.isNight)
        XCTAssertEqual(s.asleepMinutes, 60)
    }

    func testOverlappingEpisodesCountOnceInDayTotal() {
        let records: [HealthRecord] = [
            .sleep(SleepEpisode(id: "x", start: t(2, 0), end: t(2, 4), score: nil)),
            .sleep(SleepEpisode(id: "y", start: t(2, 3), end: t(2, 6), score: nil)),
        ]
        let d = HealthDaySummarizer.summary(of: records, day: t(2, 12), calendar: cal)
        XCTAssertEqual(d.sleeps.map(\.episode.id), ["x", "y"])
        XCTAssertEqual(d.totalSleepMinutes, 360)
    }

    func testAwakeningsMergeTouchingRuns() {
        let rows = [SleepStage(sleepId: "e", start: t(2, 1), end: t(2, 1, 10), kind: .awake),
                    SleepStage(sleepId: "e", start: t(2, 1, 5), end: t(2, 1, 20), kind: .awake),
                    SleepStage(sleepId: "e", start: t(2, 3), end: t(2, 3, 5), kind: .awake)]
        XCTAssertEqual(SleepAnalysis.awakenings(rows), 2)
    }
}
