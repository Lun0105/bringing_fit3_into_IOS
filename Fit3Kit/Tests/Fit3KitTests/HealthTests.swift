// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Fit3Kit

private func h(_ s: String) -> [UInt8] { [UInt8](hex: s)! }

private func healthTime(_ d: Date) -> [UInt8] { LE.u32(UInt32(Int64(d.timeIntervalSince1970) - 631_152_000)) }

final class HealthHandshakeTests: XCTestCase {
    func testRepliesToCapturedGmCapabilityRequest() {
        let r = HealthCodec.handle([0xA2, 0x02, 0xE0, 0x17, 0x27, 0xE1, 0x2D, 0x01])
        XCTAssertEqual(r.event, .gmCapabilityRequest)
        XCTAssertEqual(r.reply?.hex, "e206" + "d002" + "d100" + "d23be76a00" + "d3c0295c00" + "e01727" + "e12d01")
    }

    func testRepliesToCapturedWearableCapabilityRequest() throws {
        let r = HealthCodec.handle([0xA0, 0x17, 0xE0, 0x3A, 0x27, 0xA0, 0x01, 0xA1, 0x04, 0x33, 0xA3, 0x11])
        XCTAssertEqual(r.event, .wearableCapabilityRequest)
        let reply = try XCTUnwrap(r.reply)
        XCTAssertEqual(Array(reply.prefix(5)), [0xE0, 13, 0xE0, 0x3A, 0x27])
        XCTAssertEqual(Array(reply[5..<8]), [0xA1, 4, 0x51])
        XCTAssertGreaterThan(reply.count, 500)   // needs SAP fragmentation
        XCTAssertLessThanOrEqual(try SapCodec.encodeMessage(service: 10, message: reply, transportMtu: 500, maxFrame: 182).count, 16)
        // Every JSON parameter must be valid JSON.
        var i = 2, params = 0
        while i < reply.count {
            let id = reply[i]; i += 1; params += 1
            switch id {
            case 0xE0: i += 2
            case 0xA1: i += 2
            case 0xA2: i += 4
            default:
                let len = Int(reply[i]); i += 1
                let bytes = Data(reply[i..<(i + len)]); i += len
                if [0xAE, 0xAF, 0xB1, 0xB3, 0xAC, 0xC3, 0xAD].contains(id) {
                    XCTAssertNoThrow(try JSONSerialization.jsonObject(with: bytes), "param \(id)")
                }
            }
        }
        XCTAssertEqual(i, reply.count)
        XCTAssertEqual(params, 13)
    }

    func testSyncDataAndRequestDataAcks() {
        XCTAssertEqual(HealthCodec.handle([0x82, 0x03, 0xE0, 0x6D, 0x28, 0x07]).reply,
                       [0x42, 0x02, 0xE0, 0x6D, 0x28, 0x04, 0x02, 0x01, 0x01])
        XCTAssertNil(HealthCodec.handle([0x82]).reply)
        let captured: [UInt8] = [0x03, 0xE0, 0x4C, 0x27, 0x04, 0x02, 0x01, 0x01, 0x05, 0x19, 0x01, 0x19, 0x02, 0x4C, 0x27]
        let r = HealthCodec.handle(captured)
        XCTAssertEqual(r.event, .requestData)
        XCTAssertEqual(r.reply, [0x43, 0xE0, 0x4C, 0x27, 0x04, 0x02, 0x01, 0x01])
        XCTAssertNil(HealthCodec.handle([0x03]).reply)
        for seq in [0, 255, 256, 65535] {
            let lo = UInt8(seq & 0xff), hi = UInt8(seq >> 8)
            XCTAssertEqual(HealthCodec.handle([0x82, 1, 0xE0, lo, hi]).reply, [0x42, 2, 0xE0, lo, hi, 4, 2, 1, 1])
            XCTAssertEqual(HealthCodec.handle([3, 0xE0, lo, hi]).reply, [0x43, 0xE0, lo, hi, 4, 2, 1, 1])
        }
        XCTAssertEqual(HealthCodec.handle([0x01, 0x01, 0xE0, 0x11, 0x27]).reply, [0x41])
        XCTAssertEqual(HealthCodec.handle([0x04]).reply, [0x44])
    }

    func testRequestDataMatchesStock31ByteRequest() {
        let now = Date(timeIntervalSince1970: TimeInterval(631_152_000 + 1_234_567))
        let r = HealthCodec.requestData(sequence: 10001, now: now)
        XCTAssertEqual(r.count, 31)
        XCTAssertEqual(Array(r.prefix(14)), [3, 0xE0, 0x11, 0x27, 5, 25, 1, 0, 2, 0, 0, 3, 4, 51])
        XCTAssertEqual(LE.readI32(r, 25), 1_234_567)
        XCTAssertEqual(HealthCodec.sequence(r), 10001)
        XCTAssertEqual(HealthCodec.hostCapabilityProbe, [0x34])
    }
}

final class HealthRecordTests: XCTestCase {
    func testCapturedStepIntervals() throws {
        // Two type-7 records from a real AZA3 trace: 8 + 21 steps.
        let packet = h("""
            82 03 E0 19 27 07 01
            05 30 8F 19 45 01 F4 8E 19 45 02 30 8F 19 45 03 80 C8 A4 00
            10 08 00 00 00 11 E0 16 F2 40 12 67 67 EB 3E 13 F2 19 E0 3E
            14 00 00 00 00 15 08 00 00 00 16 C8 1B 00 00 17 03 00
            05 E4 8F 19 45 01 A8 8F 19 45 02 E4 8F 19 45 03 80 C8 A4 00
            10 15 00 00 00 11 E0 A6 67 41 12 C3 02 EE 3F 13 13 50 A4 3F
            14 00 00 00 00 15 15 00 00 00 16 E0 38 00 00 17 03 00
            """)
        let records = HealthCodec.parseRecords(packet)
        XCTAssertEqual(records.count, 2)
        guard case .steps(let a) = records[0], case .steps(let b) = records[1] else { return XCTFail() }
        XCTAssertEqual(a.steps, 8)
        XCTAssertEqual(b.steps, 21)
        XCTAssertEqual(a.walkSteps, 8)
        XCTAssertEqual(a.start.timeIntervalSince1970, TimeInterval(0x45198EF4) + 631_152_000)
        XCTAssertEqual(a.end.timeIntervalSince(a.start), 60)
        XCTAssertEqual(a.distanceMeters, Double(Float(bitPattern: 0x40F216E0)), accuracy: 1e-9)
        XCTAssertEqual(a.kilocalories, Double(Float(bitPattern: 0x3EE019F2)), accuracy: 1e-9)
        XCTAssertEqual(a.durationMillis, 0x1BC8)
        XCTAssertNotEqual(records[0].syncIdentifier, records[1].syncIdentifier)
        XCTAssertEqual(HealthCodec.parseRecords(packet), records)  // deterministic re-parse
    }

    func testCapturedFourIntervalsWithTrailingDeviceInfo() {
        let packet = h("""
            82 03 E0 33 27 07 01 05 30 8F 19 45 01 F4 8E 19 45 02 30 8F 19 45 03 80
            CB A4 00 10 0B 00 00 00 11 50 16 F2 40 12 57 67 E8 3E 13 F2 19 E0 3E 14
            00 00 00 00 15 0B 00 00 00 16 58 1B 00 00 17 03 01 05 E4 8F 19 45 01 A8
            8F 19 45 02 E4 8F 19 45 03 80 CB A4 00 10 15 00 00 00 11 E0 A6 67 41 12
            C3 62 5E 3F 13 13 50 44 3F 14 00 00 00 00 15 15 00 00 00 16 B0 36 00 00
            17 03 01 05 24 9B 19 45 01 E8 9A 19 45 02 24 9B 19 45 03 80 CB A4 00 10
            0B 00 00 00 11 0F 0D 07 41 12 23 A6 01 3F 13 CA 60 C7 3E 14 00 00 00 00
            15 0B 00 00 00 16 58 1B 00 00 17 03 00 05 D4 9F 19 45 01 98 9F 19 45 02
            D4 9F 19 45 03 80 CB A4 00 10 18 00 00 00 11 45 9A 88 41 12 76 23 83 3F
            13 6B 4E 64 3F 14 00 00 00 00 15 18 00 00 00 16 80 3E 00 00 17 03 05 19
            01 19 02 4C 27 03 05 03 04 66 A8 19 45 05 DB A8 19 45 06 DB A8 19 45 07
            00
            """)
        let steps = HealthCodec.parseRecords(packet).compactMap { r -> Int? in
            if case .steps(let s) = r { return s.steps } else { return nil }
        }
        XCTAssertEqual(steps, [11, 21, 11, 24])
    }

    /// A night away from the phone gives one message with far more than 128 records (seen:
    /// about 370 step intervals and 200 heart-rate records in one sync). All must be decoded.
    func testBatchesWithManyRecords() {
        let base: UInt32 = 0x4579_7B00
        let device: [UInt8] = LE.u32(0x01B7_7400)
        let trailer: [UInt8] = [5, 0x19, 1, 0x19, 2, 0x4C, 0x27, 3, 5, 3, 7, 0]
        var steps: [UInt8] = [0x82, 3, 0xE0, 1, 0, 7]
        let stepCount = 400
        for n in 0..<stepCount {
            let end: UInt32 = base + UInt32(n) * 60
            var r: [UInt8] = [n == stepCount - 1 ? 0 : 1]
            r += [5]; r += LE.u32(end)
            r += [1]; r += LE.u32(end - 60)
            r += [2]; r += LE.u32(end)
            r += [3]; r += device
            r += [0x10]; r += LE.u32(30)
            r += [0x11]; r += LE.u32(Float(20).bitPattern)
            r += [0x12]; r += LE.u32(Float(1).bitPattern)
            r += [0x13]; r += LE.u32(Float(1).bitPattern)
            r += [0x14]; r += LE.u32(0)
            r += [0x15]; r += LE.u32(30)
            r += [0x16]; r += LE.u32(60_000)
            r += [0x17, 3]
            steps += r
        }
        steps += trailer
        XCTAssertEqual(HealthCodec.parseRecords(steps).count, stepCount)

        var hr: [UInt8] = [0x82, 3, 0xE0, 2, 0, 10]
        let hrCount = 220
        for n in 0..<hrCount {
            let at: UInt32 = base + UInt32(n) * 600
            var f: [UInt8] = [1]; f += LE.u32(at)
            f += [2]; f += LE.u32(at)
            f += [5]; f += LE.u32(at)
            f += [3]; f += device
            f += [0x20, 60, 0x21, 60, 0x22, 60, 0x23, 0, 0x25, 0x20, 0x4E]
            f += [0x97]; f += LE.u32(100_503)
            f += [0x99]; f += LE.u32(100_505)
            hr += [n == hrCount - 1 ? 0 : 1]
            hr += LE.u32(UInt32(f.count))
            hr += f
        }
        hr += trailer
        XCTAssertEqual(HealthCodec.parseRecords(hr).count, hrCount)
    }

    /// One record with an implausible value is skipped; the rest of the batch is kept.
    func testImplausibleStepRecordIsSkippedNotWholeBatch() {
        let packet = h("""
            82 03 E0 19 27 07 01
            05 30 8F 19 45 01 F4 8E 19 45 02 30 8F 19 45 03 80 C8 A4 00
            10 08 00 00 00 11 E0 16 F2 40 12 67 67 EB 3E 13 F2 19 E0 3E
            14 00 00 00 00 15 09 00 00 00 16 C8 1B 00 00 17 03 00
            05 E4 8F 19 45 01 A8 8F 19 45 02 E4 8F 19 45 03 80 C8 A4 00
            10 15 00 00 00 11 E0 A6 67 41 12 C3 02 EE 3F 13 13 50 A4 3F
            14 00 00 00 00 15 15 00 00 00 16 E0 38 00 00 17 03 00
            """)
        let steps = HealthCodec.parseRecords(packet).compactMap { r -> Int? in
            if case .steps(let s) = r { return s.steps } else { return nil }
        }
        XCTAssertEqual(steps, [21])   // the first record claims 9 walking steps out of 8
    }

    func testMalformedStepRecordIsRejected() {
        var packet = h("82 03 E0 19 27 07 00 05 30 8F 19 45 01 F4 8E 19 45 02 30 8F 19 45 03 80 C8 A4 00 10 08 00 00 00 11 E0 16 F2 40 12 67 67 EB 3E 13 F2 19 E0 3E 14 00 00 00 00 15 08 00 00 00 16 C8 1B 00 00 17 03")
        XCTAssertEqual(HealthCodec.parseRecords(packet).count, 1)
        packet[packet.count - 2] = 0x18      // wrong field id
        XCTAssertTrue(HealthCodec.parseRecords(packet).isEmpty)
        XCTAssertTrue(HealthCodec.parseRecords(Array(packet.dropLast())).isEmpty)
    }

    private func vitalPacket(_ type: UInt8, _ fields: [[UInt8]]) -> [UInt8] {
        let record = fields.flatMap { $0 }
        return [0x82, 3, 0xE0, 1, 0, type, 0] + LE.u32(UInt32(record.count)) + record + [5, 0]
    }

    func testHeartRateSpO2StressSleep() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let hr = vitalPacket(10, [[1] + healthTime(now - 120), [2] + healthTime(now - 60), [32, 75], [33, 60], [34, 90]])
        XCTAssertEqual(HealthCodec.parseRecords(hr), [.heartRate(VitalSample(date: now - 60, value: 75))])
        let o2 = vitalPacket(112, [[1] + healthTime(now - 30), [169, 97], [170, 78]])
        XCTAssertEqual(HealthCodec.parseRecords(o2), [.spo2(VitalSample(date: now - 30, value: 97))])
        let stress = vitalPacket(19, [[1] + healthTime(now - 60), [96, 42], [102, 20], [103, 70]])
        XCTAssertEqual(HealthCodec.parseRecords(stress), [.stress(VitalSample(date: now - 60, value: 42))])
        let sleep = vitalPacket(16, [[1] + healthTime(now - 440 * 60), [2] + healthTime(now), [83, 82]])
        guard case .sleep(let e)? = HealthCodec.parseRecords(sleep).first else { return XCTFail() }
        XCTAssertEqual(e.end.timeIntervalSince(e.start), 440 * 60)
        XCTAssertEqual(e.score, 82)
    }

    func testOvernightSpO2UsesPerMinuteReadings() {
        let end = Date(timeIntervalSince1970: 1_790_000_000), start = end - 6 * 3600
        func row(_ value: UInt8, _ low: UInt8, _ high: UInt8, _ minuteEnd: Date) -> [UInt8] {
            [value, low, high] + healthTime(minuteEnd - 59) + healthTime(minuteEnd)
        }
        func packet(_ rows: [UInt8]) -> [UInt8] {
            vitalPacket(112, [[1] + healthTime(start), [2] + healthTime(end), [3] + LE.u32(28_800_000),
                              [169, 97], [170, 0], [171, 94], [172, 100], [174] + LE.u32(0), [173, 0x45, 0x7a],
                              [175] + LE.u32(UInt32(rows.count)) + rows])
        }
        let good = row(99, 99, 100, start + 60) + row(95, 94, 96, start + 120)
        XCTAssertEqual(HealthCodec.parseRecords(packet(good)),
                       [.spo2(VitalSample(date: start + 60, value: 99)), .spo2(VitalSample(date: start + 120, value: 95))])

        // One implausible row (value above its maximum): keep the summary, never a misread.
        let bad = row(99, 99, 100, start + 60) + row(97, 94, 96, start + 120)
        XCTAssertEqual(HealthCodec.parseRecords(packet(bad)), [.spo2(VitalSample(date: end, value: 97))])
        // Minimum above maximum must not crash.
        XCTAssertEqual(HealthCodec.parseRecords(packet(row(95, 99, 90, start + 60))),
                       [.spo2(VitalSample(date: end, value: 97))])
        // A length that is not whole rows: summary.
        XCTAssertEqual(HealthCodec.parseRecords(packet(Array(good.dropLast()))),
                       [.spo2(VitalSample(date: end, value: 97))])
    }

    func testSleepMovementFromRawSleepData() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let sleepId = [UInt8](repeating: 0x31, count: 15) + [0]
        func row(_ moving: UInt16, slots: UInt32 = 6) -> [UInt8] {
            var r: [UInt8] = []
            for v in [44000, moving, 44000, 35000, 900, 2300, 400] as [UInt16] { r += [UInt8(v & 0xff), UInt8(v >> 8)] }
            r += LE.u32(slots)
            for _ in 0..<slots { r += [1, 0xff, 0xff, 0xff] }   // empty heartbeat-interval slots
            return r
        }
        func packet(_ blob: [UInt8]) -> [UInt8] {
            vitalPacket(139, [[117] + [UInt8](repeating: 0x32, count: 16), [5] + healthTime(start),
                              [151] + LE.u32(100_000), [153] + LE.u32(100_000), [83] + sleepId,
                              [173] + LE.u32(UInt32(blob.count)) + blob])
        }
        let blob = row(0, slots: 5) + row(650) + row(26199) + row(65535)
        XCTAssertEqual(HealthCodec.parseRecords(packet(blob)),
                       [.sleepMovement(SleepMovement(sleepId: sleepId.hex, start: start, movement: [0, 650, 26199, 65535]))])
        XCTAssertEqual(HealthRecord.sleepMovement(SleepMovement(sleepId: "ab", start: start, movement: [])).syncIdentifier,
                       "fit3.move.ab")
        XCTAssertTrue(HealthCodec.decodedDataTypes.contains(HealthCodec.dataSleepRaw))
        XCTAssertEqual(HealthCodec.dataTypeName(139), "睡眠動作")

        // A row cut short, or an implausible slot count, rejects the whole record.
        XCTAssertTrue(HealthCodec.parseRecords(packet(Array(blob.dropLast()))).isEmpty)
        XCTAssertTrue(HealthCodec.parseRecords(packet(row(650, slots: 61))).isEmpty)
    }

    func testExerciseRecord() {
        let start = Date(timeIntervalSince1970: 1_790_000_000), end = start + 600
        let id = [UInt8](repeating: 0x41, count: 16)
        func f(_ v: Float) -> [UInt8] { LE.u32(v.bitPattern) }
        func packet(start s: Date = start, end e: Date = end, countType: UInt32 = 30001, extra: [[UInt8]] = []) -> [UInt8] {
            vitalPacket(128, [[117] + id, [5] + healthTime(e), [1] + healthTime(s), [2] + healthTime(e),
                              [151] + LE.u32(100_000), [153] + LE.u32(100_000), [3] + LE.u32(28_800_000),
                              [17] + f(50), [18] + LE.u32(590_000), [19] + f(965), [20] + LE.u32(1002),
                              [22] + LE.u32(1094), [23] + LE.u32(countType), [26] + f(2.25), [27] + f(1.5),
                              [34] + f(130), [35] + f(110), [36] + f(150), [37] + f(90), [38] + f(120)]
                        + extra + [[67] + LE.u32(0),
                                   [0x2e] + LE.u32(3) + [1, 2, 3]])   // blobs after field 67 are not read
        }
        let expected = Exercise(id: id.hex, type: Exercise.running, start: start, end: end, activeSeconds: 590,
                                kilocalories: 50, distanceMeters: 965, steps: 1094, meanSpeed: 1.5, maxSpeed: 2.25,
                                meanCadence: 110, maxCadence: 130, meanHeartRate: 120, minHeartRate: 90, maxHeartRate: 150)
        XCTAssertEqual(HealthCodec.parseRecords(packet()), [.exercise(expected)])
        XCTAssertEqual(HealthRecord.exercise(expected).syncIdentifier, "fit3.exercise.\(id.hex)")
        XCTAssertTrue(HealthCodec.decodedDataTypes.contains(HealthCodec.dataExercise))
        XCTAssertEqual(HealthCodec.dataTypeName(128), "運動")

        // The count is steps only when its type says so; a zero value means "not measured".
        guard case .exercise(let other)? = HealthCodec.parseRecords(packet(countType: 0, extra: [[17] + f(0)])).first else {
            return XCTFail("not parsed")
        }
        XCTAssertNil(other.steps)
        XCTAssertNil(other.kilocalories)

        // An end before the start, an unknown field or a record cut short rejects it.
        XCTAssertTrue(HealthCodec.parseRecords(packet(start: end, end: start)).isEmpty)
        XCTAssertTrue(HealthCodec.parseRecords(packet(extra: [[99] + LE.u32(1)])).isEmpty)
        var cut = packet()
        cut.removeLast(30)
        XCTAssertTrue(HealthCodec.parseRecords(cut).isEmpty)
    }

    func testHeartRateWithMinuteBinBlobIsSkippedNotMisread() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let blob: [UInt8] = [36] + LE.u32(3) + [32, 200, 32]   // bytes inside the blob must be ignored
        let hr = vitalPacket(10, [[1] + healthTime(now), blob, [32, 70]])
        XCTAssertEqual(HealthCodec.parseRecords(hr), [.heartRate(VitalSample(date: now, value: 70))])
    }

    func testMalformedVitalIsRejected() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        var bytes = vitalPacket(112, [[1] + healthTime(now), [169, 98]])
        bytes[7] = 0x7f
        XCTAssertTrue(HealthCodec.parseRecords(bytes).isEmpty)
        let unknown = vitalPacket(10, [[1] + healthTime(now), [99, 1]])
        XCTAssertTrue(HealthCodec.parseRecords(unknown).isEmpty)
    }

    func testSleepStages() {
        let start = Date(timeIntervalSince1970: 1_790_000_000), end = start + 8 * 3600
        let id = [UInt8](repeating: 1, count: 16)
        func stage(_ more: UInt8, _ kind: Int32) -> [UInt8] {
            var out: [UInt8] = [more, 1]
            out += healthTime(start)
            out += [2]; out += healthTime(end)
            out += [3]; out += LE.u32(0)
            out += [5]; out += healthTime(end)
            out += [82]; out += LE.i32(kind)
            out += [85]; out += id
            out += [151]; out += LE.u32(1)
            out += [153]; out += LE.u32(1)
            return out
        }
        let packet: [UInt8] = [0x82, 3, 0xE0, 1, 0, 17] + stage(1, 40003) + stage(0, 40001)
        let records = HealthCodec.parseRecords(packet)
        XCTAssertEqual(records.count, 2)
        guard case .sleepStage(let s)? = records.first else { return XCTFail() }
        XCTAssertEqual(s.kind, .deep)
        XCTAssertEqual(s.sleepId, String(repeating: "01", count: 16))
        XCTAssertTrue(HealthCodec.parseRecords(Array(packet.dropLast())).isEmpty)
    }

    func testSleepArchiveRoundTrip() {
        let end = Date(timeIntervalSince1970: 1_790_000_000), start = end - 7 * 3600
        let sleep = vitalPacket(16, [[1] + healthTime(start), [2] + healthTime(end), [83, 75]])
        var stage: [UInt8] = [0x82, 3, 0xE0, 2, 0, 17, 0, 1]
        stage += healthTime(start)
        stage += [2]; stage += healthTime(start + 1800)
        stage += [3]; stage += LE.u32(0)
        stage += [5]; stage += healthTime(end)
        stage += [82]; stage += LE.i32(40002)
        stage += [85]; stage += [UInt8](repeating: 7, count: 16)
        stage += [151]; stage += LE.u32(1)
        stage += [153]; stage += LE.u32(1)
        let steps: [UInt8] = [0x82, 3, 0xE0, 3, 0, 7, 0]
        let raw139: [UInt8] = [0x82, 3, 0xE0, 4, 0, 139, 0, 1, 2]
        let o2 = vitalPacket(112, [[1] + healthTime(end - 60), [169, 96]])

        XCTAssertTrue(HealthArchive.shouldArchive(sleep))
        XCTAssertTrue(HealthArchive.shouldArchive(stage))
        XCTAssertTrue(HealthArchive.shouldArchive(raw139))
        XCTAssertTrue(HealthArchive.shouldArchive(o2))
        XCTAssertFalse(HealthArchive.shouldArchive(steps))
        XCTAssertFalse(HealthArchive.shouldArchive([0x03, 0xE0, 1, 0]))

        let utc = TimeZone(identifier: "UTC")!
        let line = HealthArchive.line(date: end, message: sleep, timeZone: utc)
        XCTAssertTrue(line.hasPrefix("2026-09-21T14:13:20Z SYNC_DATA type=16 \(sleep.count)B "))
        XCTAssertTrue(line.hasSuffix("\n"))

        let text = line + "\n" + "not a message\n" + "2026-12-10T08:00:00+08:00 SYNC_DATA type=17 3B zz\n"
            + HealthArchive.line(date: end, message: stage, timeZone: utc)
            + HealthArchive.line(date: end, message: raw139, timeZone: utc)
            + HealthArchive.line(date: end, message: o2, timeZone: utc)
        XCTAssertEqual(HealthArchive.messages(in: text), [sleep, stage, raw139, o2])

        let records = HealthArchive.records(in: text)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.last, .spo2(VitalSample(date: end - 60, value: 96)))
        guard case .sleep(let episode)? = records.first else { return XCTFail() }
        XCTAssertEqual(episode.start, start)
        XCTAssertEqual(episode.end, end)
        XCTAssertEqual(episode.score, 75)
        guard case .sleepStage(let s)? = records.dropFirst().first else { return XCTFail() }
        XCTAssertEqual(s.kind, .light)
        XCTAssertEqual(s.end, start + 1800)
    }

    func testLargeDataReassemblyAndAck() {
        let payload: [UInt8] = [0x82, 3, 0xE0, 0x6D, 0x28, 7] + (0..<200).map { UInt8($0) }
        let rx = HealthLargeDataReceiver()
        let first = rx.accept([0x3f, 0x08, 0, 0, 0, 0] + payload[0..<90])!
        XCTAssertNil(first.payload)
        XCTAssertNil(first.reply)
        let last = rx.accept([0x3f, 0x0a, 1, 0, 0, 0] + payload[90...])!
        XCTAssertEqual(last.payload, payload)
        XCTAssertEqual(last.reply, [0x3e, 0x09, 2, 0, 0, 0])
        XCTAssertNil(rx.accept([0x82, 1, 0xE0, 0, 0]))

        let rx2 = HealthLargeDataReceiver()
        XCTAssertNil(rx2.accept([0x3f, 0x08, 0, 0, 0, 0, 1, 2])!.payload)
        let rejected = rx2.accept([0x3f, 0x0a, 2, 0, 0, 0, 3])!
        XCTAssertNil(rejected.payload)
        XCTAssertEqual(rejected.reply, [0x3e, 0x08, 2, 0, 0, 0])
    }

    func testRecordsAreCodable() throws {
        let r: [HealthRecord] = [.heartRate(VitalSample(date: Date(timeIntervalSince1970: 5), value: 60))]
        let data = try JSONEncoder().encode(r)
        XCTAssertEqual(try JSONDecoder().decode([HealthRecord].self, from: data), r)
    }

    func testDataTypeOfSyncData() {
        XCTAssertEqual(HealthCodec.dataType([0x82, 3, 0xE0, 1, 0, 17, 0]), 17)
        XCTAssertNil(HealthCodec.dataType([0x42, 2, 0xE0, 1, 0, 17]))
        XCTAssertNil(HealthCodec.dataType([0x82, 3, 0xE0]))
        XCTAssertEqual(HealthCodec.dataTypeName(17), "睡眠階段")
        XCTAssertEqual(HealthCodec.dataTypeName(99), "類型 99")
        XCTAssertTrue(HealthCodec.decodedDataTypes.contains(HealthCodec.dataSleepStage))
    }
}
