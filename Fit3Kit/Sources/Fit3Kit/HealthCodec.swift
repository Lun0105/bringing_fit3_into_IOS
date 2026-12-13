// Fit3 Link – Galaxy Fit3 companion for iPhone.
// SPDX-License-Identifier: GPL-3.0-only
//
// Health agent (SAP service 10). Ported from Fit3HealthCodec.kt, Fit3VitalCodec.kt, Fit3Sleep.kt
// and Fit3HealthLargeDataReceiver.kt in yuriyurin/Fit3-App (GPL-3.0-only), which recovered the
// command ids and record layouts from Samsung's Fit3 plugin and real AZA3 captures.
//
// Flow (all driven by the band after the phone sends the one-byte host probe 0x34):
//   band  GM_REQUEST_CAPABILITY (A2 …)        -> phone replies E2 … (S Health "installed")
//   phone 0x34 again
//   band  WEARABLE_REQUEST_CAPABILITY (A0 …)  -> phone replies E0 … (capability JSON, > 500 bytes)
//   phone REQUEST_DATA (03 E0 <seq> …)
//   band  SYNC_DATA (82 03 E0 <seq> <type> …) -> phone replies 42 02 E0 <seq> 04 02 01 01
//         (big batches arrive as large-data chunks, message id 63, acknowledged with id 62)
//   band  REQUEST_DATA / CHECK_STATUS / WEARABLE_MSG -> phone answers with an empty success.
//
// Only record layouts the Android project verified are decoded; anything else is ignored
// (never guessed from byte windows).
import Foundation

public enum HealthCodec {
    // Outer command ids (Moden constants).
    public static let cmdCheckStatus = 1
    public static let cmdSyncData = 2
    public static let cmdRequestData = 3
    public static let cmdWearableMessage = 4
    public static let cmdPedometerBackSync = 7
    public static let cmdWearableRequestCapability = 32
    public static let cmdMobileRequestCapability = 33
    public static let cmdGmRequestCapability = 34
    public static let cmdGmCapabilityNoti = 35
    public static let cmdHostCapabilityProbe = 52

    // Record data types.
    public static let dataSteps = 7
    public static let dataHeartRate = 10
    public static let dataSleep = 16
    public static let dataSleepStage = 17
    public static let dataStress = 19
    public static let dataSpO2 = 112
    /// Per-minute wrist movement of one night ("sleep_raw_data" in a Samsung Health export).
    public static let dataSleepRaw = 139
    /// An exercise the band recorded (detected by itself or started on the band).
    public static let dataExercise = 128

    /// The record data type of a SYNC_DATA message (byte 5), if it has one.
    public static func dataType(_ message: [UInt8]) -> Int? {
        guard message.count >= 6, message[0] == 0x82, message[2] == 0xE0 else { return nil }
        return Int(message[5])
    }

    /// A readable name for a record data type, for the log.
    public static func dataTypeName(_ type: Int?) -> String {
        switch type {
        case dataSteps?: return "步數"
        case dataHeartRate?: return "心率"
        case dataSleep?: return "睡眠"
        case dataSleepStage?: return "睡眠階段"
        case dataStress?: return "壓力"
        case dataSpO2?: return "血氧"
        case dataSleepRaw?: return "睡眠動作"
        case dataExercise?: return "運動"
        case let t?: return "類型 \(t)"
        case nil: return "未知類型"
        }
    }

    /// The data types this codec decodes.
    public static let decodedDataTypes: Set<Int> = [dataSteps, dataHeartRate, dataSleep, dataSleepStage,
                                                    dataStress, dataSpO2, dataSleepRaw, dataExercise]

    /// Health timestamps are seconds since 1990-01-01T00:00:00Z.
    static let epoch1990: Int64 = 631_152_000

    static func healthDate(_ raw: UInt32) -> Date {
        Date(timeIntervalSince1970: TimeInterval(Int64(raw) + epoch1990))
    }

    /// The one-byte probe the official plugin sends to start the Health handshake.
    public static let hostCapabilityProbe: [UInt8] = [0x34]

    /// REQUEST_DATA with a zero cursor (asks for everything the band has not yet delivered).
    public static func requestData(sequence: Int, now: Date) -> [UInt8] {
        precondition((1...0xffff).contains(sequence))
        let seconds = Int64(now.timeIntervalSince1970) - epoch1990
        let end = UInt32(clamping: max(0, min(seconds, Int64(UInt32.max))))
        var out: [UInt8] = [3]
        out += SAParam.short(0xE0, sequence)
        out += [5, 25, 1, 0, 2, 0, 0, 3, 4, 51]
        out += [4] + LE.u32(0)
        out += [5] + LE.u32(0)
        out += [6] + LE.u32(end)
        out += [7, 1]
        return out
    }

    /// The `E0` sequence number of a Health message, if present.
    public static func sequence(_ message: [UInt8]) -> Int? {
        guard let h = SAHeader(message) else { return nil }
        let offset = h.id == cmdPedometerBackSync ? 1 :
            (h.id == cmdSyncData || h.format == SAHeader.variable) ? 2 : 1
        guard offset < message.count, message[offset] == 0xE0 else { return nil }
        return LE.readU16(message, offset + 1)
    }

    // MARK: Incoming messages

    public enum Event: Equatable {
        case gmCapabilityRequest
        case wearableCapabilityRequest
        case capability
        case checkStatus
        case syncData
        case requestData
        case wearableMessage
        case pedometerBackSync
        case other
    }

    public struct Incoming {
        public let event: Event
        /// Reply to send on service 10, if the message needs one.
        public let reply: [UInt8]?
        /// Records decoded from a SYNC_DATA message.
        public let records: [HealthRecord]
    }

    public static func handle(_ message: [UInt8]) -> Incoming {
        guard let h = SAHeader(message) else { return Incoming(event: .other, reply: nil, records: []) }
        let isRequest = h.type == SAHeader.request
        switch h.id {
        case cmdGmRequestCapability:
            if isRequest, let gm = parseGmRequest(message) {
                return Incoming(event: .gmCapabilityRequest, reply: gmCapabilityResponse(gm), records: [])
            }
            return Incoming(event: .capability, reply: nil, records: [])
        case cmdWearableRequestCapability:
            if isRequest, let seq = parseCapabilitySequence(message) {
                return Incoming(event: .wearableCapabilityRequest, reply: wearableCapabilityResponse(sequence: seq),
                                records: [])
            }
            return Incoming(event: .capability, reply: nil, records: [])
        case cmdGmCapabilityNoti, cmdMobileRequestCapability, cmdHostCapabilityProbe:
            return Incoming(event: .capability, reply: nil, records: [])
        case cmdCheckStatus:
            return Incoming(event: .checkStatus, reply: isRequest ? [SAHeader.byte(format: 0, type: 1, id: 1)] : nil,
                            records: [])
        case cmdSyncData:
            return Incoming(event: .syncData, reply: isRequest ? syncDataSuccessResponse(message) : nil,
                            records: parseRecords(message))
        case cmdPedometerBackSync:
            return Incoming(event: .pedometerBackSync, reply: nil, records: [])
        case cmdRequestData:
            return Incoming(event: .requestData, reply: isRequest ? requestDataEmptySuccessResponse(message) : nil,
                            records: [])
        case cmdWearableMessage:
            return Incoming(event: .wearableMessage, reply: isRequest ? [SAHeader.byte(format: 0, type: 1, id: 4)] : nil,
                            records: [])
        default:
            return Incoming(event: .other, reply: nil, records: [])
        }
    }

    /// `42 02 E0 <seq LE> 04 02 01 01` – tells the band this batch was stored.
    static func syncDataSuccessResponse(_ request: [UInt8]) -> [UInt8]? {
        guard request.count >= 5, request[2] == 0xE0, let seq = LE.readU16(request, 3) else { return nil }
        return [0x42, 0x02, 0xE0] + LE.u16(seq) + [0x04, 0x02, 0x01, 0x01]
    }

    /// `43 E0 <seq LE> 04 02 01 01` – no field count, no records (we have no phone-side data to give).
    static func requestDataEmptySuccessResponse(_ request: [UInt8]) -> [UInt8]? {
        guard request.count >= 4, request[1] == 0xE0, let seq = LE.readU16(request, 2) else { return nil }
        return [0x43, 0xE0] + LE.u16(seq) + [0x04, 0x02, 0x01, 0x01]
    }

    struct GmRequest { let sequence: Int; let protocolVersion: Int }

    static func parseGmRequest(_ message: [UInt8]) -> GmRequest? {
        guard let h = SAHeader(message), h.id == cmdGmRequestCapability, h.format == SAHeader.variable,
              message.count >= 2 else { return nil }
        let count = Int(message[1])
        var i = 2
        var seq: Int?
        var proto: Int?
        fieldLoop: for _ in 0..<count {
            guard i < message.count else { break }
            let id = message[i]
            i += 1
            switch id {
            case 0xE0: seq = LE.readU16(message, i); i += 2
            case 0xE1: proto = LE.readU16(message, i); i += 2
            case 0xD0, 0xD1: i += 1
            case 0xD2, 0xD3: i += 4
            default: break fieldLoop   // unknown width: stop rather than desynchronise
            }
        }
        guard let seq, let proto else { return nil }
        return GmRequest(sequence: seq, protocolVersion: proto)
    }

    static let emulatedSHealthVersion: Int32 = 7_006_011
    static let fit3MinSHealthVersion: Int32 = 6_040_000

    static func gmCapabilityResponse(_ req: GmRequest) -> [UInt8] {
        var out: [UInt8] = [SAHeader.byte(format: 1, type: 1, id: cmdGmRequestCapability), 6]
        out += SAParam.byte(0xD0, 2)                              // S Health installed
        out += SAParam.byte(0xD1, 0)                              // result success
        out += SAParam.int(0xD2, emulatedSHealthVersion)
        out += SAParam.int(0xD3, fit3MinSHealthVersion)
        out += SAParam.short(0xE0, req.sequence)
        out += SAParam.short(0xE1, req.protocolVersion)
        return out
    }

    static func parseCapabilitySequence(_ message: [UInt8]) -> Int? {
        if message.count >= 5, message[2] == 0xE0 { return LE.readU16(message, 3) }
        var i = 2
        while i < message.count - 2 {
            if message[i] == 0xE0 { return LE.readU16(message, i + 1) }
            i += 1
        }
        return nil
    }

    /// Host capability as Samsung Health 7.0.6.011 advertises it (protocol 4.51).
    /// Every JSON string stays below 255 bytes (one-byte length form).
    static func wearableCapabilityResponse(sequence: Int) -> [UInt8] {
        let binning = #"{"pedometer":4}"#
        let protocolFeature = #"{"wearable_messaging":true,"compression":true,"wm_chunk_size":10000,"sync_duration":30,"blob_compression":true}"#
        let syncAddress = #"{"common_sync":"com.samsung.android.app.shealth.wearable.syncmanager"}"#
        let trackerFeature = #"{"pedometer_sync":{"support_wearable_all_step":true},"goal_support":{"pedometer":1,"floor":1,"water":0},"daily_activity":{"support":false},"dashboard_config_sync":{"version":1000,"is_support":true}}"#
        let config = #"{"os":"android","os_version":"16","country_iso":"","one_ui_version":-1}"#
        let wearableMessage = #"{"message_version":5.18,"message_support":true,"message_compression":true,"message_compression_format":"gzip","message_size":10000}"#
        let launchSupport = #"{"support":false,"target_list":"settings.band.manage_exercises"}"#

        let params: [[UInt8]] = [
            SAParam.short(0xE0, sequence),
            [0xA1, 4, 0x51],                                       // protocol 4.51 (major, BCD minor)
            SAParam.int(0xA2, emulatedSHealthVersion),
            SAParam.string(0xC0, "com.samsung.android.app.shealth.RESPONSE_CAPABILITY"),
            SAParam.string(0xC1, "shealth"),
            SAParam.string(0xC2, "wearable"),
            SAParam.string(0xAE, binning),
            SAParam.string(0xAF, protocolFeature),
            SAParam.string(0xB1, syncAddress),
            SAParam.string(0xB3, trackerFeature),
            SAParam.string(0xAC, config),
            SAParam.string(0xC3, wearableMessage),
            SAParam.string(0xAD, launchSupport),
        ]
        var out: [UInt8] = [SAHeader.byte(format: 1, type: 1, id: cmdWearableRequestCapability), UInt8(params.count)]
        for p in params { out += p }
        return out
    }

    // MARK: Records

    /// Decodes the records of one SYNC_DATA message. Unknown layouts give an empty list.
    public static func parseRecords(_ message: [UInt8]) -> [HealthRecord] {
        guard message.count >= 6, message[0] == 0x82, message[2] == 0xE0 else { return [] }
        switch Int(message[5]) {
        case dataSteps:
            return (parseStepIntervals(message) ?? []).map(HealthRecord.steps)
        case dataHeartRate, dataStress, dataSpO2, dataSleep, dataSleepRaw:
            return parseVitals(message) ?? []
        case dataSleepStage:
            return (parseSleepStages(message) ?? []).map(HealthRecord.sleepStage)
        case dataExercise:
            return (parseExercises(message) ?? []).map(HealthRecord.exercise)
        default:
            return []
        }
    }

    /// Type 7: a "more" byte, then 12 fixed fields per record (field 23 is 1 byte, the rest 4).
    /// One message can hold hundreds of records (a whole night); the loop bound is only a safety net.
    static func parseStepIntervals(_ m: [UInt8]) -> [StepInterval]? {
        guard m.count >= 8, m[0] == 0x82, m[2] == 0xE0, Int(m[5]) == dataSteps else { return nil }
        var result: [StepInterval] = []
        var i = 6
        let order: [UInt8] = [5, 1, 2, 3, 16, 17, 18, 19, 20, 21, 22, 23]
        for _ in 0..<100_000 {
            if i >= m.count { return result.isEmpty ? nil : result }
            let more = m[i]; i += 1
            guard more <= 1 else { return nil }
            var start: UInt32?, end: UInt32?, count: Int32?
            var walk: Int32 = 0, run: Int32 = 0, duration: Int32 = 0
            var distance: Float = 0, calories: Float = 0
            for field in order {
                guard i < m.count, m[i] == field else { return nil }
                i += 1
                let width = field == 23 ? 1 : 4
                guard i + width <= m.count else { return nil }
                if width == 4, let raw = LE.readU32(m, i) {
                    let signed = Int32(bitPattern: raw)
                    switch field {
                    case 1: start = raw
                    case 2: end = raw
                    case 16: count = (0...100_000).contains(signed) ? signed : nil
                    case 17: distance = Float(bitPattern: raw)
                    case 19: calories = Float(bitPattern: raw)
                    case 20: run = signed
                    case 21: walk = signed
                    case 22: duration = signed
                    default: break
                    }
                }
                i += width
            }
            // A well-formed record with an implausible value is skipped, not the whole batch.
            guard let start, let count,
                  (0...count).contains(walk), (0...count).contains(run),
                  distance.isFinite, (0...100_000).contains(distance),
                  calories.isFinite, (0...10_000).contains(calories),
                  (0...86_400_000).contains(duration) else {
                if more == 0 { return result }
                continue
            }
            let startDate = healthDate(start)
            var endDate = end.map(healthDate) ?? startDate
            if endDate <= startDate { endDate = startDate.addingTimeInterval(60) }
            result.append(StepInterval(start: startDate, end: endDate, steps: Int(count), walkSteps: Int(walk),
                                       runSteps: Int(run), distanceMeters: Double(distance),
                                       kilocalories: Double(calories), durationMillis: Int(duration)))
            if more == 0 { return result }
        }
        return nil
    }

    /// Types 10 (heart rate), 16 (sleep), 19 (stress) and 112 (SpO2): a "more" byte, a 4-byte
    /// record length, then id/value fields with fixed widths. Unknown fields reject the packet.
    static func parseVitals(_ m: [UInt8]) -> [HealthRecord]? {
        guard m.count >= 12, m[0] == 0x82, m[2] == 0xE0 else { return nil }
        let type = Int(m[5])
        guard [dataHeartRate, dataSleep, dataStress, dataSpO2, dataSleepRaw].contains(type) else { return nil }
        var offset = 6
        var out: [HealthRecord] = []
        for _ in 0..<100_000 {
            guard offset + 5 <= m.count else { return nil }
            let more = m[offset]; offset += 1
            guard more <= 1, let rawLength = LE.readI32(m, offset) else { return nil }
            offset += 4
            let length = Int(rawLength)
            guard length > 0, length <= 65_536, offset + length <= m.count else { return nil }
            guard let fields = parseVitalFields(type: type, m, offset, offset + length) else { return nil }
            offset += length
            out += vitalRecords(type: type, fields)
            if more == 0 { return out }
        }
        return nil
    }

    static func vitalFieldWidth(type: Int, id: Int) -> Int {
        if [1, 2, 3, 5, 151, 153].contains(id) { return 4 }
        switch type {
        case dataHeartRate:
            switch id { case 32, 33, 34, 35: return 1; case 36: return -1; case 37: return 2; default: return 0 }
        case dataStress:
            switch id { case 96, 102, 103: return 1; case 97: return 4; case 98: return -1; default: return 0 }
        case dataSpO2:
            switch id {
            case 117: return 16
            case 169, 170, 171, 172: return 1
            case 173: return 2
            case 174: return 4
            case 175: return -1
            default: return 0
            }
        case dataSleepRaw:
            switch id { case 83, 117: return 16; case 173: return -1; default: return 0 }
        case dataSleep:
            switch id {
            case 28...37: return 2
            case 40, 80: return 4
            case 81, 83, 86: return 1
            case 82, 117: return 16
            default: return 0
            }
        default:
            return 0
        }
    }

    /// Returns the fields of one record (blobs too, without their length), or nil if malformed.
    static func parseVitalFields(type: Int, _ b: [UInt8], _ start: Int, _ end: Int) -> [Int: [UInt8]]? {
        var fields: [Int: [UInt8]] = [:]
        var offset = start
        while offset < end {
            let id = Int(b[offset]); offset += 1
            let width = vitalFieldWidth(type: type, id: id)
            if width == 0 { return nil }
            if width < 0 {
                guard offset + 4 <= end, let blob = LE.readI32(b, offset) else { return nil }
                offset += 4
                guard blob >= 0, blob <= 65_536, offset + Int(blob) <= end else { return nil }
                fields[id] = Array(b[offset..<(offset + Int(blob))])
                offset += Int(blob)
            } else {
                guard offset + width <= end else { return nil }
                fields[id] = Array(b[offset..<(offset + width)])
                offset += width
            }
        }
        return fields
    }

    static func vitalRecords(type: Int, _ f: [Int: [UInt8]]) -> [HealthRecord] {
        if type == dataSleepRaw { return parseSleepMovement(f).map { [.sleepMovement($0)] } ?? [] }
        // An overnight SpO2 record carries its per-minute readings in field 175; use them
        // instead of the one summary value when they all look right.
        if type == dataSpO2, let blob = f[175], let minutes = parseSpO2Minutes(blob), !minutes.isEmpty {
            return minutes.map(HealthRecord.spo2)
        }
        return vitalRecord(type: type, f).map { [$0] } ?? []
    }

    /// SpO2 field 175: 11-byte rows of value, minimum, maximum (1 byte each), then the start and
    /// end time of the minute (4 bytes each). Verified on a real night: 385 rows of 59 seconds,
    /// whose lowest minimum and highest maximum match the record's fields 171 and 172.
    /// Each reading is dated at the end of its minute, like the Samsung Health export.
    /// Returns nil if any row is implausible, so a misread never replaces the summary.
    static func parseSpO2Minutes(_ blob: [UInt8]) -> [VitalSample]? {
        guard blob.count % 11 == 0 else { return nil }
        var out: [VitalSample] = []
        for offset in stride(from: 0, to: blob.count, by: 11) {
            let value = Int(blob[offset]), low = Int(blob[offset + 1]), high = Int(blob[offset + 2])
            guard let s = LE.readU32(blob, offset + 3), let e = LE.readU32(blob, offset + 7),
                  (50...100).contains(low), (50...100).contains(high), low <= value, value <= high,
                  e >= s, e - s <= 3600 else { return nil }
            let end = healthDate(e)
            guard end.timeIntervalSince1970 >= 946_684_800 else { return nil }
            out.append(VitalSample(date: end, value: value))
        }
        return out
    }

    /// Type 139: field 83 is the id of the sleep it belongs to (field 117 of that sleep record),
    /// field 5 the start of the sleep, field 173 one row per minute from that start: 7 UInt16
    /// accelerometer statistics, then a UInt32 count N and N × 4 bytes of heartbeat-interval
    /// slots (always empty on the Fit3). Verified against six nights of a Samsung Health export,
    /// whose `sleep_raw_data` has the same rows as JSON ("acc", "rri_info"). Only the second
    /// statistic is kept: it is small (about 600–1,000) while the wrist is still and jumps to
    /// thousands or tens of thousands when it moves. Rows run on past the end of the sleep.
    static func parseSleepMovement(_ f: [Int: [UInt8]]) -> SleepMovement? {
        guard let id = f[83], id.count == 16, let startRaw = f[5].flatMap({ LE.readU32($0, 0) }),
              let blob = f[173], !blob.isEmpty else { return nil }
        let start = healthDate(startRaw)
        guard start.timeIntervalSince1970 >= 946_684_800 else { return nil }
        var movement: [UInt16] = []
        var offset = 0
        while offset < blob.count {
            guard offset + 18 <= blob.count, let value = LE.readU16(blob, offset + 2),
                  let slots = LE.readU32(blob, offset + 14), slots <= 60 else { return nil }
            let next = offset + 18 + Int(slots) * 4
            guard next <= blob.count else { return nil }
            movement.append(UInt16(value))
            offset = next
        }
        guard movement.count <= 36 * 60 else { return nil }
        return SleepMovement(sleepId: id.hex, start: start, movement: movement)
    }

    /// Type 128: one record per exercise. The summary fields come first, in a fixed order, each
    /// 4 bytes (117, the id, is 16) and ending with field 67; per-10-second rows, location and
    /// weather follow in blobs that are not read. The fields match the `exercise` table of a
    /// Samsung Health export: 17 calories, 18 active time (ms), 19 distance (m), 20 exercise type,
    /// 22 count (steps when 23 is 30001), 26/27 max/mean speed (m/s), 34/35 max/mean cadence,
    /// 36/37/38 max/min/mean heart rate. Checked on six real exercises (identical field order;
    /// field 18 within 64 s of end − start; min ≤ mean ≤ max heart rate).
    static func parseExercises(_ m: [UInt8]) -> [Exercise]? {
        guard m.count >= 12, m[0] == 0x82, m[2] == 0xE0, Int(m[5]) == dataExercise else { return nil }
        var offset = 6
        var out: [Exercise] = []
        for _ in 0..<1_000 {
            guard offset + 5 <= m.count else { return nil }
            let more = m[offset]; offset += 1
            guard more <= 1, let rawLength = LE.readI32(m, offset) else { return nil }
            offset += 4
            let length = Int(rawLength)
            guard length > 0, length <= 1_000_000, offset + length <= m.count else { return nil }
            let end = offset + length
            var fields: [Int: [UInt8]] = [:]
            var i = offset
            while true {
                guard i < end else { return nil }
                let id = Int(m[i]); i += 1
                let known: Set<Int> = [1, 2, 3, 5, 151, 153]
                guard id == 117 || known.contains(id) || (17...67).contains(id) else { return nil }
                let width = id == 117 ? 16 : 4
                guard i + width <= end else { return nil }
                fields[id] = Array(m[i..<(i + width)])
                i += width
                if id == 67 { break }
            }
            guard let exercise = exercise(fields) else { return nil }
            out.append(exercise)
            offset = end
            if more == 0 { return out }
        }
        return nil
    }

    static func exercise(_ f: [Int: [UInt8]]) -> Exercise? {
        guard let id = f[117], let s = f[1].flatMap({ LE.readU32($0, 0) }),
              let e = f[2].flatMap({ LE.readU32($0, 0) }), e > s, e - s <= 24 * 3600 else { return nil }
        let start = healthDate(s), end = healthDate(e)
        guard start.timeIntervalSince1970 >= 946_684_800 else { return nil }
        func int(_ k: Int) -> Int? { f[k].flatMap { LE.readI32($0, 0) }.map(Int.init) }
        func float(_ k: Int, _ range: ClosedRange<Double>) -> Double? {
            guard let raw = f[k].flatMap({ LE.readU32($0, 0) }) else { return nil }
            let v = Double(Float(bitPattern: raw))
            return v.isFinite && v > 0 && range.contains(v) ? v : nil
        }
        func heart(_ k: Int) -> Int? { float(k, 25...250).map { Int($0.rounded()) } }
        let duration = int(18).flatMap { (1...86_400_000).contains($0) ? $0 / 1000 : nil }
        let steps = int(23) == 30001 ? int(22).flatMap { (1...200_000).contains($0) ? $0 : nil } : nil
        return Exercise(id: id.hex, type: int(20) ?? 0, start: start, end: end,
                        activeSeconds: duration ?? Int(end.timeIntervalSince(start)),
                        kilocalories: float(17, 0...10_000), distanceMeters: float(19, 0...500_000),
                        steps: steps, meanSpeed: float(27, 0...30), maxSpeed: float(26, 0...30),
                        meanCadence: float(35, 0...300).map { Int($0.rounded()) },
                        maxCadence: float(34, 0...300).map { Int($0.rounded()) },
                        meanHeartRate: heart(38), minHeartRate: heart(37), maxHeartRate: heart(36))
    }

    static func vitalRecord(type: Int, _ f: [Int: [UInt8]]) -> HealthRecord? {
        let start = f[1].flatMap { LE.readU32($0, 0) }.map(healthDate)
        let end = f[2].flatMap { LE.readU32($0, 0) }.map(healthDate)
        func byte(_ id: Int) -> Int? { f[id].map { Int($0[0]) } }
        switch type {
        case dataHeartRate:
            guard let at = end ?? start, let bpm = byte(32), (25...250).contains(bpm) else { return nil }
            return .heartRate(VitalSample(date: at, value: bpm))
        case dataSpO2:
            guard let at = end ?? start, let pct = byte(169), (50...100).contains(pct) else { return nil }
            return .spo2(VitalSample(date: at, value: pct))
        case dataStress:
            guard let at = end ?? start, let level = byte(96), (0...100).contains(level) else { return nil }
            return .stress(VitalSample(date: at, value: level))
        case dataSleep:
            guard let start, let end, end > start, end.timeIntervalSince(start) <= 36 * 3600,
                  start.timeIntervalSince1970 >= 946_684_800 else { return nil }
            let id = f[117].map { $0.hex } ?? "\(Int64(start.timeIntervalSince1970)):\(Int64(end.timeIntervalSince1970))"
            let score = byte(83).flatMap { (0...100).contains($0) ? $0 : nil }
            return .sleep(SleepEpisode(id: id, start: start, end: end, score: score))
        default:
            return nil
        }
    }

    /// Type 17: a "more" byte, then exactly 8 fields (ids 1, 2, 3, 5, 82, 151, 153 = 4 bytes; 85 = 16 bytes).
    static func parseSleepStages(_ m: [UInt8]) -> [SleepStage]? {
        guard m.count >= 6, m[0] == 0x82, m[2] == 0xE0, Int(m[5]) == dataSleepStage else { return nil }
        var offset = 6
        var result: [SleepStage] = []
        for _ in 0..<10_000 {
            guard offset < m.count else { return nil }
            let more = m[offset]; offset += 1
            guard more <= 1 else { return nil }
            var fields: [Int: [UInt8]] = [:]
            for _ in 0..<8 {
                guard offset < m.count else { return nil }
                let id = Int(m[offset]); offset += 1
                let width: Int
                switch id {
                case 1, 2, 3, 5, 82, 151, 153: width = 4
                case 85: width = 16
                default: return nil
                }
                guard fields[id] == nil, offset + width <= m.count else { return nil }
                fields[id] = Array(m[offset..<(offset + width)])
                offset += width
            }
            guard let s = fields[1].flatMap({ LE.readU32($0, 0) }),
                  let e = fields[2].flatMap({ LE.readU32($0, 0) }),
                  let kind = fields[82].flatMap({ LE.readI32($0, 0) }),
                  let sleepId = fields[85]?.hex else { return nil }
            let start = healthDate(s), end = healthDate(e)
            if end > start, end.timeIntervalSince(start) <= 36 * 3600, start.timeIntervalSince1970 >= 946_684_800,
               let stageKind = SleepStage.Kind(rawValue: Int(kind)) {
                result.append(SleepStage(sleepId: sleepId, start: start, end: end, kind: stageKind))
            }
            if more == 0 { return result }
        }
        return nil
    }
}

// MARK: - Record types

public struct StepInterval: Equatable, Codable, Sendable {
    public let start: Date
    public let end: Date
    public let steps: Int
    public let walkSteps: Int
    public let runSteps: Int
    public let distanceMeters: Double
    public let kilocalories: Double
    public let durationMillis: Int
    /// nil for data from the band; otherwise where it was imported from (e.g. "shealth").
    public var importedFrom: String? = nil
}

public struct VitalSample: Equatable, Codable, Sendable {
    public let date: Date
    public let value: Int
}

public struct SleepEpisode: Equatable, Codable, Sendable {
    public let id: String
    public let start: Date
    public let end: Date
    public let score: Int?
}

public struct SleepStage: Equatable, Codable, Sendable {
    /// Samsung HealthConstants.SleepStage values.
    public enum Kind: Int, Codable, Sendable { case awake = 40001, light = 40002, deep = 40003, rem = 40004 }
    public let sleepId: String
    public let start: Date
    public let end: Date
    public let kind: Kind
}

/// An exercise the band recorded. Values the band left at 0 are nil.
public struct Exercise: Equatable, Codable, Sendable {
    /// Samsung Health exercise type: 0 custom / other, 1001 walking, 1002 running, …
    public static let walking = 1001
    public static let running = 1002

    public let id: String
    public let type: Int
    public let start: Date
    public let end: Date
    public let activeSeconds: Int
    public let kilocalories: Double?
    public let distanceMeters: Double?
    public let steps: Int?
    /// m/s
    public let meanSpeed: Double?
    public let maxSpeed: Double?
    /// Steps per minute.
    public let meanCadence: Int?
    public let maxCadence: Int?
    public let meanHeartRate: Int?
    public let minHeartRate: Int?
    public let maxHeartRate: Int?
    /// What the user said this exercise was; nil keeps the band's `type`.
    public var sport: Sport? = nil

    public init(id: String, type: Int, start: Date, end: Date, activeSeconds: Int, kilocalories: Double?,
                distanceMeters: Double?, steps: Int?, meanSpeed: Double?, maxSpeed: Double?,
                meanCadence: Int?, maxCadence: Int?, meanHeartRate: Int?, minHeartRate: Int?, maxHeartRate: Int?) {
        self.id = id; self.type = type; self.start = start; self.end = end; self.activeSeconds = activeSeconds
        self.kilocalories = kilocalories; self.distanceMeters = distanceMeters; self.steps = steps
        self.meanSpeed = meanSpeed; self.maxSpeed = maxSpeed; self.meanCadence = meanCadence
        self.maxCadence = maxCadence; self.meanHeartRate = meanHeartRate; self.minHeartRate = minHeartRate
        self.maxHeartRate = maxHeartRate
    }
}

/// How much the wrist moved in each minute of one night, from its start.
public struct SleepMovement: Equatable, Codable, Sendable {
    /// The `SleepEpisode.id` of the night.
    public let sleepId: String
    public let start: Date
    /// One value per minute; 65535 means more than the band can count.
    public let movement: [UInt16]

    public init(sleepId: String, start: Date, movement: [UInt16]) {
        self.sleepId = sleepId
        self.start = start
        self.movement = movement
    }
}

public enum HealthRecord: Equatable, Codable, Sendable {
    case steps(StepInterval)
    case heartRate(VitalSample)
    case spo2(VitalSample)
    case stress(VitalSample)
    case sleep(SleepEpisode)
    case sleepStage(SleepStage)
    case sleepMovement(SleepMovement)
    case exercise(Exercise)

    /// Stable identity used to de-duplicate re-sent records (also used as the HealthKit sync id).
    public var syncIdentifier: String {
        func t(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970) }
        switch self {
        case .steps(let s):
            if let source = s.importedFrom { return "\(source).steps.\(t(s.start) / 60)" }
            return "fit3.steps.\(t(s.start) / 60)"
        case .heartRate(let v): return "fit3.hr.\(t(v.date))"
        case .spo2(let v): return "fit3.spo2.\(t(v.date))"
        case .stress(let v): return "fit3.stress.\(t(v.date))"
        case .sleep(let e): return "fit3.sleep.\(e.id)"
        case .sleepStage(let s): return "fit3.stage.\(s.sleepId).\(t(s.start)).\(t(s.end))"
        case .sleepMovement(let m): return "fit3.move.\(m.sleepId)"
        case .exercise(let e): return "fit3.exercise.\(e.id)"
        }
    }
}

// MARK: - Large-data chunks (message id 63) on service 10

/// Reassembles Health large-data chunks before `HealthCodec.handle` sees them.
public final class HealthLargeDataReceiver {
    public struct Result {
        /// The complete Health message once the last chunk arrived.
        public let payload: [UInt8]?
        /// Transport acknowledgement (id 62) to send back, if any.
        public let reply: [UInt8]?
    }

    static let chunkId: UInt8 = 63
    static let ackId: UInt8 = 62
    static let headerSize = 6
    static let maxChunks = 256
    static let maxBytes = 1024 * 1024

    private var chunks: [UInt8] = []
    private var nextChunk = 0

    public init() {}

    public func reset() {
        chunks = []
        nextChunk = 0
    }

    /// Returns nil for a message that is not a large-data chunk.
    public func accept(_ message: [UInt8]) -> Result? {
        guard let first = message.first, first & 0x3f == Self.chunkId else { return nil }
        guard message.count >= Self.headerSize else {
            reset()
            return Result(payload: nil, reply: Self.acknowledgement(0, accepted: false))
        }
        let flag = Int(message[1] & 0x03)
        let number = Int(LE.readU32(message, 2) ?? 0)
        if flag == 0 && number == 0 { reset() }
        if flag > 2 || (flag == 0) != (number == 0) || number != nextChunk ||
            nextChunk >= Self.maxChunks || chunks.count + message.count - Self.headerSize > Self.maxBytes {
            reset()
            return Result(payload: nil, reply: Self.acknowledgement(min(number, Int(Int32.max)), accepted: false))
        }
        chunks += message[Self.headerSize...]
        nextChunk += 1
        guard flag == 2 else { return Result(payload: nil, reply: nil) }
        let payload = chunks
        let reply = Self.acknowledgement(nextChunk, accepted: true)
        reset()
        return Result(payload: payload, reply: reply)
    }

    static func acknowledgement(_ count: Int, accepted: Bool) -> [UInt8] {
        [ackId, accepted ? 0x09 : 0x08] + LE.u32(UInt32(truncatingIfNeeded: count))
    }
}
