// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Fit3Kit

final class SamsungHealthImportTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shealth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func utc(_ text: String) -> Date { SamsungHealthImport.parseUTC(text)! }

    private func write(_ text: String, _ path: String, in root: URL? = nil) throws {
        let url = (root ?? folder).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    // MARK: Values

    func testParsesUTCTimes() {
        XCTAssertEqual(SamsungHealthImport.parseUTC("1970-01-01 00:00:00.000")?.timeIntervalSince1970, 0)
        // 2026-02-11 10:30:09 UTC
        XCTAssertEqual(SamsungHealthImport.parseUTC("2026-02-11 10:30:09.000")?.timeIntervalSince1970, 1_770_805_809)
        XCTAssertEqual(SamsungHealthImport.parseUTC("2024-02-29 23:59:59.500")?.timeIntervalSince1970, 1_709_251_199.5)
        XCTAssertEqual(SamsungHealthImport.parseUTC("2026-02-11 10:30:09")?.timeIntervalSince1970, 1_770_805_809)
        XCTAssertNil(SamsungHealthImport.parseUTC("2026-13-01 00:00:00.000"))
        XCTAssertNil(SamsungHealthImport.parseUTC("2026/02/11 10:30:09"))
        XCTAssertNil(SamsungHealthImport.parseUTC(""))
    }

    func testParsesOffsets() {
        XCTAssertEqual(SamsungHealthImport.parseOffset("UTC+0800"), 28_800)
        XCTAssertEqual(SamsungHealthImport.parseOffset("UTC+0900"), 32_400)
        XCTAssertEqual(SamsungHealthImport.parseOffset("UTC-0330"), -12_600)
        XCTAssertEqual(SamsungHealthImport.parseOffset("UTC+05:45"), 20_700)
        XCTAssertNil(SamsungHealthImport.parseOffset("GMT+0800"))
        XCTAssertNil(SamsungHealthImport.parseOffset("UTC+08"))
    }

    func testSleepIdMatchesBandForm() {
        XCTAssertEqual(SamsungHealthImport.sleepId("00353839-3137-3238-3437-353830373731"),
                       "00353839313732383437353830373731")
        XCTAssertEqual(SamsungHealthImport.sleepId("ABCDEF01-0000-0000-0000-000000000000"),
                       "abcdef01000000000000000000000000")
        XCTAssertNil(SamsungHealthImport.sleepId("not-a-uuid"))
    }

    func testCSVHandlesQuotesBOMAndCRLF() {
        let text = "\u{FEFF}a,b,c\r\n\"x, y\",\"say \"\"hi\"\"\",\r\nlast,,z"
        let rows = SamsungHealthImport.CSV.parse(Data(text.utf8))
        XCTAssertEqual(rows, [["a", "b", "c"], ["x, y", "say \"hi\"", ""], ["last", "", "z"]])
    }

    func testTableUsesShortColumnNamesAndToleratesTrailingComma() throws {
        let csv = "com.samsung.health.heart_rate,1,2\ncom.samsung.health.heart_rate.start_time,tag_id\n2026-02-11 10:30:09.000,20000,\n"
        let table = try SamsungHealthImport.Table(data: Data(csv.utf8))
        XCTAssertEqual(table.rows.count, 1)
        XCTAssertEqual(table.value(table.rows[0], "tag_id"), "20000")
        XCTAssertEqual(table.date(table.rows[0], "start_time"), utc("2026-02-11 10:30:09.000"))
        XCTAssertNil(table.value(table.rows[0], "missing"))
    }

    // MARK: Whole export

    /// A small export: one step day (with a phone-only row that must be ignored), heart rate,
    /// blood oxygen and one night of sleep. The heart rate rows say the day was at UTC+0900.
    private func writeExport(in root: URL) throws {
        let stamp = "20261208223074"
        // 144 bins; bin 0 = local 00:00, bin 60 = local 10:00, bin 143 = local 23:50.
        var bins = Array(repeating: #"{"count":0,"distance":0.0,"calorie":0.0,"speed":0.0}"#, count: 144)
        bins[0] = #"{"count":12,"distance":9.0,"calorie":0.5,"speed":3.6}"#
        bins[60] = #"{"count":641,"distance":481.62,"calorie":19.43,"speed":4.755}"#
        bins[143] = #"{"count":100,"distance":70.0,"calorie":3.0,"speed":0.0}"#
        try write("[" + bins.joined(separator: ",") + "]",
                  "jsons/com.samsung.shealth.step_daily_trend/7/7a6f.binning_data.json", in: root)
        try write("""
            com.samsung.shealth.step_daily_trend,7013005,6
            binning_data,update_time,create_time,source_pkg_name,source_type,count,speed,distance,calorie,deviceuuid,pkg_name,datauuid,day_time
            7a6f.binning_data.json,,,com.sec.android.app.shealth,-2,753,1.7,560.62,22.93,V,com.sec.android.app.shealth,7a6f,2026-03-10 00:00:00.000,
            phone.binning_data.json,,,com.sec.android.app.shealth,0,999,1.7,1.0,1.0,X,com.sec.android.app.shealth,p,2026-03-10 00:00:00.000,
            gone.binning_data.json,,,com.sec.android.app.shealth,-2,500,1.7,1.0,1.0,V,com.sec.android.app.shealth,g,2026-03-11 00:00:00.000,
            """, "com.samsung.shealth.step_daily_trend.\(stamp).csv", in: root)

        try write(#"[{"end_time":1773100859000,"heart_rate":72,"start_time":1773100800000},{"end_time":1773100919000,"heart_rate":0,"start_time":1773100860000}]"#,
                  "jsons/com.samsung.shealth.tracker.heart_rate/d/d2f7.com.samsung.health.heart_rate.binning_data.json", in: root)
        try write("""
            com.samsung.shealth.tracker.heart_rate,1,2
            tag_id,com.samsung.health.heart_rate.start_time,com.samsung.health.heart_rate.binning_data,com.samsung.health.heart_rate.time_offset,com.samsung.health.heart_rate.end_time,com.samsung.health.heart_rate.heart_rate
            20000,2026-03-10 01:00:00.000,,UTC+0900,2026-03-10 01:00:00.000,68.0,
            20000,2026-03-10 02:00:00.000,,UTC+0900,2026-03-10 02:00:00.000,300.0,
            21313,2026-03-10 00:00:00.000,d2f7.com.samsung.health.heart_rate.binning_data.json,UTC+0900,2026-03-10 00:59:00.000,72.0,
            21313,2026-03-10 03:00:00.000,lost.binning_data.json,UTC+0900,2026-03-10 03:59:00.000,72.0,
            """, "com.samsung.shealth.tracker.heart_rate.\(stamp).csv", in: root)

        try write(#"[{"spo2":98,"end_time":1773099909000,"start_time":1773099850000},{"spo2":40,"end_time":1773099969000,"start_time":1773099910000}]"#,
                  "jsons/com.samsung.shealth.tracker.oxygen_saturation/0/0036.com.samsung.health.oxygen_saturation.binning.json", in: root)
        try write("""
            com.samsung.shealth.tracker.oxygen_saturation,1,2
            start_time,end_time,spo2,binning,time_offset
            2026-03-09 15:09:36.000,2026-03-09 15:09:36.000,99.0,,UTC+0900,
            2026-03-09 17:00:00.000,2026-03-10 01:00:00.000,0.0,0036.com.samsung.health.oxygen_saturation.binning.json,UTC+0900,
            2026-03-09 17:00:00.000,2026-03-10 01:00:00.000,0.0,0036.com.samsung.health.oxygen_saturation.binning.json,UTC+0900,
            """, "com.samsung.shealth.tracker.oxygen_saturation.\(stamp).csv", in: root)

        try write("""
            com.samsung.shealth.sleep,1,2
            sleep_score,com.samsung.health.sleep.start_time,com.samsung.health.sleep.end_time,com.samsung.health.sleep.datauuid
            73,2026-03-09 16:00:00.000,2026-03-09 23:00:00.000,00353839-3137-3238-3437-353830373731,
            ,2026-03-09 05:00:00.000,2026-03-09 04:00:00.000,00000000-0000-0000-0000-000000000001,
            """, "com.samsung.shealth.sleep.\(stamp).csv", in: root)
        try write("""
            com.samsung.health.sleep_stage,1,2
            start_time,sleep_id,stage,time_offset,end_time
            2026-03-09 16:00:00.000,00353839-3137-3238-3437-353830373731,40002,UTC+0900,2026-03-09 18:00:00.000,
            2026-03-09 18:00:00.000,00353839-3137-3238-3437-353830373731,40003,UTC+0900,2026-03-09 19:00:00.000,
            2026-03-09 19:00:00.000,00353839-3137-3238-3437-353830373731,49999,UTC+0900,2026-03-09 20:00:00.000,
            """, "com.samsung.health.sleep_stage.\(stamp).csv", in: root)
    }

    func testReadsExport() throws {
        try writeExport(in: folder)
        let result = try SamsungHealthImport.read(folder: folder, timeZone: TimeZone(identifier: "Asia/Taipei")!)

        // Steps: only the merged (-2) row, three non-empty bins at local UTC+0900 (from the heart
        // rate rows of that day). The day whose bin file is missing is counted as missing.
        let steps = result.records.compactMap { r -> StepInterval? in if case .steps(let s) = r { return s }; return nil }
            .sorted { $0.start < $1.start }
        XCTAssertEqual(steps.map(\.steps), [12, 641, 100])
        XCTAssertEqual(steps.reduce(0) { $0 + $1.steps }, 753)
        XCTAssertEqual(steps[0].start, utc("2026-03-09 15:00:00.000"))          // 2026-03-10 00:00 at UTC+9
        XCTAssertEqual(steps[1].start, utc("2026-03-10 01:00:00.000"))          // 10:00 at UTC+9
        XCTAssertEqual(steps[2].end, utc("2026-03-10 15:00:00.000"))            // 24:00 at UTC+9
        XCTAssertTrue(steps.allSatisfy { $0.importedFrom == "shealth" && $0.end.timeIntervalSince($0.start) == 600 })
        XCTAssertEqual(steps[0].durationMillis, 9_000)                          // 9 m at 1 m/s
        XCTAssertEqual(steps[1].durationMillis, Int(481.62 / (4.755 / 3.6) * 1000))
        XCTAssertEqual(steps[2].durationMillis, 50_000)                         // no speed: 0.5 s a step
        XCTAssertEqual(steps[1].distanceMeters, 481.62, accuracy: 0.001)
        XCTAssertEqual(HealthRecord.steps(steps[1]).syncIdentifier, "shealth.steps.\(Int(utc("2026-03-10 01:00:00.000").timeIntervalSince1970) / 60)")

        // Heart rate: the single reading in range, and the per-minute value (by its end time).
        let hr = result.records.compactMap { r -> VitalSample? in if case .heartRate(let v) = r { return v }; return nil }
        XCTAssertEqual(hr, [VitalSample(date: Date(timeIntervalSince1970: 1_773_100_859), value: 72),
                            VitalSample(date: utc("2026-03-10 01:00:00.000"), value: 68)].sorted { $0.date < $1.date })

        // Blood oxygen: the single reading and the valid per-minute value, once despite the duplicate row.
        let o2 = result.records.compactMap { r -> VitalSample? in if case .spo2(let v) = r { return v }; return nil }
        XCTAssertEqual(o2, [VitalSample(date: utc("2026-03-09 15:09:36.000"), value: 99),
                            VitalSample(date: Date(timeIntervalSince1970: 1_773_099_909), value: 98)])

        // Sleep: the valid night with the band's id form; stages of a known kind only.
        let sleeps = result.records.compactMap { r -> SleepEpisode? in if case .sleep(let e) = r { return e }; return nil }
        XCTAssertEqual(sleeps, [SleepEpisode(id: "00353839313732383437353830373731", start: utc("2026-03-09 16:00:00.000"),
                                             end: utc("2026-03-09 23:00:00.000"), score: 73)])
        let stages = result.records.compactMap { r -> SleepStage? in if case .sleepStage(let s) = r { return s }; return nil }
        XCTAssertEqual(stages.map(\.kind), [.light, .deep])
        XCTAssertTrue(stages.allSatisfy { $0.sleepId == sleeps[0].id })

        XCTAssertEqual(result.summary.stepDays, 1)
        XCTAssertEqual(result.summary.heartRates, 2)
        XCTAssertEqual(result.summary.spo2, 2)
        XCTAssertEqual(result.summary.sleeps, 1)
        XCTAssertEqual(result.summary.sleepStages, 2)
        XCTAssertEqual(result.summary.missingFiles, 2)   // the step day and the heart rate hour
        XCTAssertEqual(result.summary.first, utc("2026-03-09 15:09:36.000"))
        XCTAssertEqual(result.summary.last, utc("2026-03-10 15:00:00.000"))
    }

    func testStepDayWithoutOffsetUsesTimeZone() throws {
        var bins = Array(repeating: #"{"count":0}"#, count: 144)
        bins[6] = #"{"count":50}"#   // 01:00 local
        try write("[" + bins.joined(separator: ",") + "]", "jsons/com.samsung.shealth.step_daily_trend/a/a.json")
        try write("""
            com.samsung.shealth.step_daily_trend,1,2
            binning_data,source_type,count,day_time
            a.json,-2,50,2023-02-07 00:00:00.000
            """, "com.samsung.shealth.step_daily_trend.1.csv")
        let result = try SamsungHealthImport.read(folder: folder, timeZone: TimeZone(identifier: "Asia/Taipei")!)
        guard case .steps(let s)? = result.records.first else { return XCTFail("no steps") }
        XCTAssertEqual(s.start, utc("2023-02-06 17:00:00.000"))   // 2023-02-07 01:00 at UTC+8
    }

    func testFindsExportInsideChosenFolder() throws {
        let inner = folder.appendingPathComponent("samsunghealth_user_20261208223074")
        try writeExport(in: inner)
        let result = try SamsungHealthImport.read(folder: folder)
        XCTAssertEqual(result.summary.sleeps, 1)
    }

    func testRejectsFolderWithoutExport() throws {
        try write("hello", "notes.txt")
        XCTAssertThrowsError(try SamsungHealthImport.read(folder: folder)) { error in
            XCTAssertEqual(error as? SamsungHealthImport.ImportError, .notAnExport)
        }
    }

    // MARK: Band and imported steps together

    private func interval(_ start: Date, _ seconds: Double, _ count: Int, imported: Bool) -> HealthRecord {
        .steps(StepInterval(start: start, end: start.addingTimeInterval(seconds), steps: count, walkSteps: count,
                            runSteps: 0, distanceMeters: 0, kilocalories: 0, durationMillis: Int(seconds * 1000),
                            importedFrom: imported ? "shealth" : nil))
    }

    func testImportedBinOverlappedByBandIsLeftOut() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Taipei")!
        let day = cal.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        let at = { (h: Int, m: Int) in cal.date(byAdding: .minute, value: h * 60 + m, to: day)! }
        let records = [
            interval(at(10, 0), 600, 500, imported: true),    // band has 10:04 → left out
            interval(at(10, 4), 60, 90, imported: false),
            interval(at(10, 10), 600, 300, imported: true),   // nothing from the band → kept
            interval(at(9, 50), 600, 200, imported: true),    // ends 10:00, band starts 10:04 → kept
        ]
        let summary = HealthDaySummarizer.summary(of: records, day: day, calendar: cal)
        XCTAssertEqual(summary.steps, 90 + 300 + 200)
        XCTAssertEqual(summary.hourlySteps[10], 390)
        XCTAssertEqual(summary.hourlySteps[9], 200)
    }

    func testImportedAndBandStepIdsDiffer() {
        let start = Date(timeIntervalSince1970: 1_773_100_800)
        XCTAssertNotEqual(interval(start, 600, 1, imported: true).syncIdentifier,
                          interval(start, 60, 1, imported: false).syncIdentifier)
    }

    func testOldStoredStepRecordsStillDecode() throws {
        let json = #"[{"steps":{"_0":{"start":0,"end":60,"steps":5,"walkSteps":5,"runSteps":0,"distanceMeters":3,"kilocalories":0.1,"durationMillis":60000}}}]"#
        let decoded = try JSONDecoder().decode([HealthRecord].self, from: Data(json.utf8))
        guard case .steps(let s)? = decoded.first else { return XCTFail("not steps") }
        XCTAssertEqual(s.steps, 5)
        XCTAssertNil(s.importedFrom)
        // And a band record is written without the new key.
        let encoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        XCTAssertFalse(encoded.contains("importedFrom"))
    }
}
