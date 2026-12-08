// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Reads a Samsung Health personal data export (Samsung Health on Android: Settings →
/// Download personal data) into the same records the band sends.
///
/// The export is a folder of CSV files named `<data type>.<timestamp>.csv`; the first line of each
/// is a description, the second the column names. Large values sit in JSON files under
/// `jsons/<data type>/<first character>/<file name>`.
///
/// What is read:
/// - Steps: `com.samsung.shealth.step_daily_trend`, the row with `source_type` -2 (all devices
///   merged, the total Samsung Health shows). Each day has 144 ten-minute bins in local time.
/// - Heart rate: `com.samsung.shealth.tracker.heart_rate`. Single readings, plus per-minute values
///   from hourly rows that carry a `binning_data` file.
/// - Blood oxygen: `com.samsung.shealth.tracker.oxygen_saturation`. Single readings, plus
///   per-minute values from overnight rows that carry a `binning` file.
/// - Sleep: `com.samsung.shealth.sleep` and its stages `com.samsung.health.sleep_stage`.
///
/// Times in the CSV files are UTC (`time_offset` gives the local offset). A sleep record's id is
/// the same 16 bytes the band uses, so a night that was also received from the band is stored once.
public enum SamsungHealthImport {
    /// `StepInterval.importedFrom` of imported steps.
    public static let stepSource = "shealth"

    public struct Summary: Equatable, Sendable {
        public var stepDays = 0
        public var heartRates = 0
        public var spo2 = 0
        public var sleeps = 0
        public var sleepStages = 0
        /// JSON files a row pointed to that were not found or could not be read.
        public var missingFiles = 0
        public var first: Date?
        public var last: Date?
    }

    public struct Result: Sendable {
        public let records: [HealthRecord]
        public let summary: Summary
    }

    public enum ImportError: Error, Equatable, Sendable {
        /// The folder holds no Samsung Health CSV files.
        case notAnExport
        /// A CSV file exists but could not be read.
        case unreadable(String)
    }

    static let stepsType = "com.samsung.shealth.step_daily_trend"
    static let heartRateType = "com.samsung.shealth.tracker.heart_rate"
    static let spo2Type = "com.samsung.shealth.tracker.oxygen_saturation"
    static let sleepType = "com.samsung.shealth.sleep"
    static let stageType = "com.samsung.health.sleep_stage"
    static let pedometerType = "com.samsung.shealth.tracker.pedometer_step_count"

    /// Reads the export in `folder` (the export folder itself, or a folder holding exactly one).
    /// `timeZone` places step bins of days for which the export records no local offset.
    public static func read(folder: URL, timeZone: TimeZone = .current) throws -> Result {
        let root = try exportRoot(folder)
        let files = try csvFiles(in: root)

        var records: [HealthRecord] = []
        var summary = Summary()

        let heartRates = try files[heartRateType].map { try Table(url: $0) }
        let oxygen = try files[spo2Type].map { try Table(url: $0) }
        let sleeps = try files[sleepType].map { try Table(url: $0) }
        let stages = try files[stageType].map { try Table(url: $0) }
        let pedometer = try files[pedometerType].map { try Table(url: $0) }

        // Local offset of each local day, from every table that records one.
        var offsetVotes: [Int: [Int: Int]] = [:]
        for table in [heartRates, oxygen, stages, pedometer].compactMap({ $0 }) {
            for row in table.rows {
                guard let start = table.date(row, "start_time"),
                      let offset = table.value(row, "time_offset").flatMap(parseOffset) else { continue }
                offsetVotes[utcDay(start.addingTimeInterval(Double(offset))), default: [:]][offset, default: 0] += 1
            }
        }
        let offsets = offsetVotes.mapValues { votes in votes.max { $0.value < $1.value }!.key }

        if let url = files[stepsType] {
            let table = try Table(url: url)
            let index = JSONIndex(root: root, type: stepsType)
            let steps = readSteps(table, index: index, offsets: offsets, timeZone: timeZone, summary: &summary)
            records += steps
        }
        if let table = heartRates {
            let index = JSONIndex(root: root, type: heartRateType)
            let hr = readVitals(table, valueColumn: "heart_rate", binColumn: "binning_data", binValue: "heart_rate",
                                range: 25...250, index: index, missing: &summary.missingFiles)
            summary.heartRates = hr.count
            records += hr.map { .heartRate($0) }
        }
        if let table = oxygen {
            let index = JSONIndex(root: root, type: spo2Type)
            let o2 = readVitals(table, valueColumn: "spo2", binColumn: "binning", binValue: "spo2",
                                range: 50...100, index: index, missing: &summary.missingFiles)
            summary.spo2 = o2.count
            records += o2.map { .spo2($0) }
        }
        if let table = sleeps {
            let episodes = readSleeps(table)
            summary.sleeps = episodes.count
            records += episodes.map { .sleep($0) }
        }
        if let table = stages {
            let list = readStages(table)
            summary.sleepStages = list.count
            records += list.map { .sleepStage($0) }
        }

        let dates = records.map(\.latestDate)
        summary.first = dates.min()
        summary.last = dates.max()
        return Result(records: records, summary: summary)
    }

    // MARK: Files

    static func exportRoot(_ folder: URL) throws -> URL {
        if try !csvFiles(in: folder).isEmpty { return folder }
        let children = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let exports = children.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && (try? csvFiles(in: url).isEmpty) == false
        }
        guard exports.count == 1 else { throw ImportError.notAnExport }
        return exports[0]
    }

    /// Data type → CSV file. A name is `<type>.<digits>.csv`.
    static func csvFiles(in folder: URL) throws -> [String: URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var out: [String: URL] = [:]
        for name in names where name.hasPrefix("com.samsung.") && name.hasSuffix(".csv") {
            let stem = name.dropLast(4)
            guard let dot = stem.lastIndex(of: "."), !stem[stem.index(after: dot)...].isEmpty,
                  stem[stem.index(after: dot)...].allSatisfy(\.isNumber) else { continue }
            out[String(stem[..<dot])] = folder.appendingPathComponent(name)
        }
        return out
    }

    /// Finds the JSON files of one data type by name.
    struct JSONIndex {
        let directory: URL
        private var urls: [String: URL] = [:]

        init(root: URL, type: String) {
            directory = root.appendingPathComponent("jsons").appendingPathComponent(type)
            let fm = FileManager.default
            if let walker = fm.enumerator(at: directory, includingPropertiesForKeys: nil) {
                for case let url as URL in walker where url.pathExtension == "json" {
                    urls[url.lastPathComponent] = url
                }
            }
        }

        func data(_ name: String) -> Data? {
            guard !name.isEmpty, !name.contains("/"), let url = urls[name] else { return nil }
            return try? Data(contentsOf: url)
        }
    }

    // MARK: Steps

    struct StepBin: Decodable {
        let count: Double?
        let distance: Double?
        let calorie: Double?
        let speed: Double?
    }

    static func readSteps(_ table: Table, index: JSONIndex, offsets: [Int: Int], timeZone: TimeZone,
                          summary: inout Summary) -> [HealthRecord] {
        var out: [HealthRecord] = []
        var days = Set<Int>()
        for row in table.rows where table.value(row, "source_type") == "-2" {
            guard let dayStart = table.date(row, "day_time") else { continue }
            let total = Int(Double(table.value(row, "count") ?? "") ?? 0)
            guard let name = table.value(row, "binning_data"),
                  let data = index.data(name),
                  let bins = try? JSONDecoder().decode([StepBin].self, from: data),
                  !bins.isEmpty, 86_400 % bins.count == 0 else {
                if total > 0 { summary.missingFiles += 1 }
                continue
            }
            let day = utcDay(dayStart)
            let noon = Date(timeIntervalSince1970: Double(day) * 86_400 + 43_200)
            let offset = offsets[day] ?? timeZone.secondsFromGMT(for: noon)
            let localMidnight = Double(day) * 86_400 - Double(offset)
            let width = 86_400 / bins.count
            var any = false
            for (i, bin) in bins.enumerated() {
                let count = Int((bin.count ?? 0).rounded())
                guard count > 0, count <= 100_000 else { continue }
                let start = Date(timeIntervalSince1970: localMidnight + Double(i * width))
                let distance = max(0, bin.distance ?? 0)
                out.append(.steps(StepInterval(
                    start: start, end: start.addingTimeInterval(Double(width)),
                    steps: count, walkSteps: count, runSteps: 0,
                    distanceMeters: distance, kilocalories: max(0, bin.calorie ?? 0),
                    durationMillis: activeMillis(steps: count, meters: distance, kmh: bin.speed ?? 0, width: width),
                    importedFrom: stepSource)))
                any = true
            }
            if any { days.insert(day) }
        }
        summary.stepDays = days.count
        return out
    }

    /// Time spent walking in a bin: distance at the bin's speed (km/h), or 0.5 s a step.
    static func activeMillis(steps: Int, meters: Double, kmh: Double, width: Int) -> Int {
        let seconds = kmh > 0.5 && meters > 0 ? meters / (kmh / 3.6) : Double(steps) * 0.5
        return Int(min(Double(width), max(1, seconds)) * 1000)
    }

    // MARK: Heart rate and blood oxygen

    static func readVitals(_ table: Table, valueColumn: String, binColumn: String, binValue: String,
                           range: ClosedRange<Int>, index: JSONIndex, missing: inout Int) -> [VitalSample] {
        var out: [Int64: VitalSample] = [:]
        func add(_ date: Date, _ value: Double) {
            let v = Int(value.rounded())
            guard range.contains(v) else { return }
            out[Int64(date.timeIntervalSince1970)] = VitalSample(date: date, value: v)
        }
        for row in table.rows {
            if let name = table.value(row, binColumn), !name.isEmpty {
                guard let data = index.data(name),
                      let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                    missing += 1
                    continue
                }
                for item in list {
                    guard let value = number(item[binValue]),
                          let ms = number(item["end_time"]) ?? number(item["start_time"]) else { continue }
                    add(Date(timeIntervalSince1970: (ms / 1000).rounded(.down)), value)
                }
            } else if let value = table.value(row, valueColumn).flatMap(Double.init),
                      let at = table.date(row, "end_time") ?? table.date(row, "start_time") {
                add(at, value)
            }
        }
        return out.values.sorted { $0.date < $1.date }
    }

    static func number(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        default: return nil
        }
    }

    // MARK: Sleep

    /// "00353839-3137-…" → "00353839313732…", the band's form of the same id.
    static func sleepId(_ uuid: String) -> String? {
        let hex = uuid.lowercased().filter { $0 != "-" }
        guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex
    }

    static func readSleeps(_ table: Table) -> [SleepEpisode] {
        var out: [String: SleepEpisode] = [:]
        for row in table.rows {
            guard let id = table.value(row, "datauuid").flatMap(sleepId),
                  let start = table.date(row, "start_time"), let end = table.date(row, "end_time"),
                  end > start, end.timeIntervalSince(start) <= 36 * 3600 else { continue }
            let score = table.value(row, "sleep_score").flatMap(Double.init).map { Int($0.rounded()) }
            out[id] = SleepEpisode(id: id, start: start, end: end,
                                   score: score.flatMap { (0...100).contains($0) ? $0 : nil })
        }
        return out.values.sorted { $0.start < $1.start }
    }

    static func readStages(_ table: Table) -> [SleepStage] {
        var out: [SleepStage] = []
        for row in table.rows {
            guard let id = table.value(row, "sleep_id").flatMap(sleepId),
                  let start = table.date(row, "start_time"), let end = table.date(row, "end_time"),
                  end > start, end.timeIntervalSince(start) <= 36 * 3600,
                  let raw = table.value(row, "stage").flatMap(Int.init),
                  let kind = SleepStage.Kind(rawValue: raw) else { continue }
            out.append(SleepStage(sleepId: id, start: start, end: end, kind: kind))
        }
        return out
    }

    // MARK: Values

    static func utcDay(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 86_400)) }

    /// "UTC+0800" → 28800 seconds.
    static func parseOffset(_ text: String) -> Int? {
        guard text.hasPrefix("UTC") else { return nil }
        let rest = Array(text.dropFirst(3))
        guard let sign = rest.first, sign == "+" || sign == "-" else { return text == "UTC" ? 0 : nil }
        let digits = rest.dropFirst().filter { $0 != ":" }
        guard digits.count == 4, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
              let hh = Int(String(digits.prefix(2))), let mm = Int(String(digits.suffix(2))),
              hh <= 14, mm < 60 else { return nil }
        return (sign == "-" ? -1 : 1) * (hh * 3600 + mm * 60)
    }

    /// "2026-02-11 10:30:09.000" (UTC) → Date.
    static func parseUTC(_ text: String) -> Date? {
        let b = Array(text.utf8)
        guard b.count >= 19 else { return nil }
        func num(_ from: Int, _ count: Int) -> Int? {
            var v = 0
            for i in from..<(from + count) {
                guard b[i] >= 48, b[i] <= 57 else { return nil }
                v = v * 10 + Int(b[i] - 48)
            }
            return v
        }
        guard b[4] == 45, b[7] == 45, b[10] == 32 || b[10] == 84, b[13] == 58, b[16] == 58,
              let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
              let h = num(11, 2), let mi = num(14, 2), let s = num(17, 2),
              (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, s < 61 else { return nil }
        var millis = 0
        if b.count >= 23, b[19] == 46, let ms = num(20, 3) { millis = ms }
        let days = daysFromCivil(y, mo, d)
        return Date(timeIntervalSince1970: Double(days * 86_400 + h * 3600 + mi * 60 + s) + Double(millis) / 1000)
    }

    /// Days since 1970-01-01 of a proleptic Gregorian date (H. Hinnant's algorithm).
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    // MARK: CSV

    struct Table {
        /// Column name (the part after the last ".") → index.
        let columns: [String: Int]
        let rows: [[String]]

        init(url: URL) throws {
            guard let data = try? Data(contentsOf: url) else {
                throw ImportError.unreadable(url.lastPathComponent)
            }
            try self.init(data: data, name: url.lastPathComponent)
        }

        init(data: Data, name: String = "") throws {
            let lines = CSV.parse(data)
            guard lines.count >= 2 else { throw ImportError.unreadable(name) }
            var columns: [String: Int] = [:]
            for (i, header) in lines[1].enumerated() {
                let short = header.split(separator: ".").last.map(String.init) ?? header
                if columns[short] == nil { columns[short] = i }
            }
            self.columns = columns
            rows = Array(lines.dropFirst(2))
        }

        func value(_ row: [String], _ column: String) -> String? {
            guard let i = columns[column], i < row.count else { return nil }
            let v = row[i]
            return v.isEmpty ? nil : v
        }

        func date(_ row: [String], _ column: String) -> Date? {
            value(row, column).flatMap(SamsungHealthImport.parseUTC)
        }
    }

    enum CSV {
        /// RFC 4180: comma separated, fields may be quoted, "" is a quote inside a quoted field.
        /// A UTF-8 byte order mark and CR LF line ends are accepted.
        static func parse(_ data: Data) -> [[String]] {
            var bytes = [UInt8](data)
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
            var lines: [[String]] = []
            var row: [String] = []
            var field: [UInt8] = []
            var quoted = false
            var i = 0
            func endField() {
                row.append(String(decoding: field, as: UTF8.self))
                field.removeAll(keepingCapacity: true)
            }
            func endRow() {
                endField()
                if !(row.count == 1 && row[0].isEmpty) { lines.append(row) }
                row = []
            }
            while i < bytes.count {
                let c = bytes[i]
                if quoted {
                    if c == 0x22 {
                        if i + 1 < bytes.count, bytes[i + 1] == 0x22 {
                            field.append(0x22)
                            i += 1
                        } else {
                            quoted = false
                        }
                    } else {
                        field.append(c)
                    }
                } else {
                    switch c {
                    case 0x22 where field.isEmpty: quoted = true
                    case 0x2C: endField()
                    case 0x0A: endRow()
                    case 0x0D: if i + 1 < bytes.count, bytes[i + 1] == 0x0A { break } else { endRow() }
                    default: field.append(c)
                    }
                }
                i += 1
            }
            if !field.isEmpty || !row.isEmpty { endRow() }
            return lines
        }
    }
}
