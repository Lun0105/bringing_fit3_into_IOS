// SPDX-License-Identifier: GPL-3.0-only
// Vectors marked "captured" come from real Galaxy Fit3 (AZA3 firmware) traces published in the
// unit tests of yuriyurin/Fit3-App and GokulArumugam/Fit3Bridge.
import XCTest
@testable import Fit3Kit

private func h(_ s: String) -> [UInt8] { [UInt8](hex: s)! }

final class TransportTests: XCTestCase {
    func testCrcCheckValue() {
        XCTAssertEqual(SapCodec.crc16(Array("123456789".utf8)), 0xBB3D)
    }

    func testWatchInfoFrameMatchesCapturedVector() throws {
        let frame = try SapCodec.encodeSingle(service: 1, message: SapCodec.watchInfoRequest, transportMtu: 500)
        XCTAssertEqual(frame.hex, "000dc5c10040010101040200000005000e60ea")
        let decoded = try SapCodec.decodeFrame(frame)
        XCTAssertEqual(decoded.serviceId, 1)
        XCTAssertEqual(decoded.payload, SapCodec.watchInfoRequest)
    }

    func testCapabilityReplyOnlyChangesOpcode() throws {
        var request = [UInt8](repeating: 0, count: 105)
        request[0] = 104
        request[1] = 0x14
        request[0x2c] = 1
        request[0x2d] = 0xf4
        XCTAssertTrue(SapCodec.isCapabilityRequest(request))
        XCTAssertEqual(try SapCodec.negotiatedTransportMtu(request), 500)
        let response = try SapCodec.capabilityResponse(request)
        XCTAssertEqual(response[1], 0x15)
        for i in request.indices where i != 1 { XCTAssertEqual(request[i], response[i]) }
    }

    func testBadCrcIsRejected() throws {
        var frame = try SapCodec.encodeSingle(service: 6, message: [0x02], transportMtu: 500)
        frame[frame.count - 1] ^= 1
        XCTAssertThrowsError(try SapCodec.decodeFrame(frame))
    }

    func testShortPrefixForSmallTransportMtu() throws {
        let frame = try SapCodec.encodeSingle(service: 11, message: [0x02], transportMtu: 200)
        XCTAssertEqual(frame[0], frame[1])
        XCTAssertEqual(Int(frame[0]) + 4, frame.count)
        XCTAssertEqual(try SapCodec.decodeFrame(frame).payload, [0x02])
    }

    func testOneByteLastFragmentIsAccepted() throws {
        // Captured: the band ended an SpO2 batch chunk with this 9-byte frame (stream 2, sequence 1,
        // payload 01). It used to be rejected as too short, so the batch never completed.
        let last = try SapCodec.decodeFrame(h("000301400641019111"))
        XCTAssertEqual(last.kind, 3)
        XCTAssertEqual(last.stream, 2)
        XCTAssertEqual(last.sequence, 1)
        XCTAssertEqual(last.payload, [0x01])

        let firstBody: [UInt8] = [1 << 1, 0x40, 10, 10] + [0x3f, 0x0a, 0xaa, 0xbb]
        let first = try SapCodec.decodeFrame(try SapCodec.encodeTransportBody(firstBody, transportMtu: 500))
        let assembler = SapReassembler()
        XCTAssertNil(assembler.push(first))
        let result = assembler.push(last)
        XCTAssertEqual(result?.service, 10)
        XCTAssertEqual(result?.message, [0x3f, 0x0a, 0xaa, 0xbb, 0x01])
    }

    func testOneByteLastFragmentWithShortPrefix() throws {
        let frame = try SapCodec.encodeTransportBody([3 << 1, 0x01, 0x7e], transportMtu: 200)
        XCTAssertEqual(frame.count, 7)
        XCTAssertEqual(try SapCodec.decodeFrame(frame).payload, [0x7e])
    }

    func testFragmentationRoundTrip() throws {
        for (mtu, maxFrame) in [(500, 500), (500, 182), (200, 200), (247, 100)] {
            let message = (0..<1500).map { UInt8($0 & 0xff) }
            let frames = try SapCodec.encodeMessage(service: 10, message: message, transportMtu: mtu, maxFrame: maxFrame)
            XCTAssertGreaterThan(frames.count, 1)
            XCTAssertTrue(frames.allSatisfy { $0.count <= min(mtu, maxFrame) })
            let assembler = SapReassembler()
            var result: (service: Int, message: [UInt8])?
            for f in frames { result = assembler.push(try SapCodec.decodeFrame(f)) ?? result }
            XCTAssertEqual(result?.service, 10)
            XCTAssertEqual(result?.message, message)
        }
    }

    func testOutOfOrderContinuationIsDropped() throws {
        let message = (0..<1200).map { UInt8($0 & 0xff) }
        let frames = try SapCodec.encodeMessage(service: 10, message: message, transportMtu: 500)
        XCTAssertEqual(frames.count, 3)
        let assembler = SapReassembler()
        XCTAssertNil(assembler.push(try SapCodec.decodeFrame(frames[0])))
        XCTAssertNil(assembler.push(try SapCodec.decodeFrame(frames[2])))
        XCTAssertNil(assembler.push(try SapCodec.decodeFrame(frames[1])))
    }

    func testFindsFirmwareVersion() {
        XCTAssertEqual(SapCodec.findSoftwareVersion([0x41, 0x01] + Array("xxR390XXU0AZA3\u{0}".utf8)), "R390XXU0AZA3")
    }
}

final class SetupTests: XCTestCase {
    func testInitSettingsMatchesCapturedVector() {
        let packet = OobeCodec.initSettingsRequest(date: Date(timeIntervalSince1970: 1_700_000_000),
                                                   timeZone: TimeZone(identifier: "Europe/Moscow")!,
                                                   localeId: 57, hour24: true)
        XCTAssertEqual(packet.hex, "830139000200030a313730303030303030300400302a0501")
    }

    func testInitSettingsTaipei12h() {
        let packet = OobeCodec.initSettingsRequest(date: Date(timeIntervalSince1970: 1_700_000_000),
                                                   timeZone: TimeZone(identifier: "Asia/Taipei")!,
                                                   localeId: 81, hour24: false)
        // +08:00 = 28800 s = 0x7080 -> 80 70; locale 81 = 0x51.
        XCTAssertEqual(packet.hex, "830151000200030a3137303030303030303004008070" + "0500")
    }

    func testNegativeOffset() {
        let packet = OobeCodec.initSettingsRequest(date: Date(timeIntervalSince1970: 1_700_000_000),
                                                   timeZone: TimeZone(identifier: "America/New_York")!,
                                                   localeId: 100, hour24: true)
        // 2023-11-14 is EST, -05:00 = 18000 s = 0x4650.
        XCTAssertTrue(packet.hex.hasSuffix("0401504605" + "01"))
    }

    func testFixedOobePackets() {
        XCTAssertEqual(OobeCodec.deviceStatusRequest, [0x02, 0x01, 0x00])
        XCTAssertEqual(OobeCodec.userAgreementRequest, [0x84, 0x01, 0x01])
        XCTAssertEqual(OobeCodec.responseId([0x43]), 3)
        XCTAssertNil(OobeCodec.responseId([0x03]))
        XCTAssertNil(OobeCodec.responseId([]))
    }

    func testBattery() {
        XCTAssertEqual(BatteryCodec.parse([0x42, 5, 58, 6, 0]), .init(percent: 58, charging: false))
        XCTAssertEqual(BatteryCodec.parse([0x42, 5, 100, 6, 1]), .init(percent: 100, charging: true))
        XCTAssertEqual(BatteryCodec.parse([0x42, 6, 0, 9, 77, 5, 58]), .init(percent: 58, charging: false))
        XCTAssertNil(BatteryCodec.parse([0x42, 5, 101, 6, 0]))
        XCTAssertNil(BatteryCodec.parse([0x42, 5, 58, 6]))
        XCTAssertNil(BatteryCodec.parse([0x41, 5, 58, 6, 0]))
    }

    func testLanguage() {
        XCTAssertEqual(SettingsCodec.languagePacket(localeId: 81), [0x01, 0x04, 0x51, 0x00])
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "zh-Hant-TW"), 81)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "zh-Hant"), 81)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "zh-TW"), 81)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "zh-Hant-HK"), 80)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "zh-Hans-CN"), 96)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "en-US"), 100)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "en-GB"), 13)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "ja-JP"), 32)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "pt-BR"), 82)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "es"), 14)
        XCTAssertEqual(BandLanguages.localeId(forLanguageTag: "xx"), 13)
    }
}

final class AlertTests: XCTestCase {
    func testNotificationLayout() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000.5)
        let p = NotificationCodec.newNotification(sequence: 42, title: "Hi", text: "Body", appName: "Msg",
                                                  packageName: "com.apple.MobileSMS", when: date, appId: 20,
                                                  category: "msg")
        var expected: [UInt8] = [0x80, 11, 0x00, 0x01, 0x01, 42, 0, 0, 0, 0x06, 2] + Array("20".utf8)
        expected += [0x02] + LE.i64(1_700_000_000_500)
        expected += [0x03, 2] + Array("Hi".utf8)
        expected += [0x04, 4, 0] + Array("Body".utf8)
        expected += [0x0e, 3] + Array("Msg".utf8)
        expected += [0x0f, 1, 0x10, 0, 0x0c, 3] + Array("msg".utf8)
        expected += [0x12, 19] + Array("com.apple.MobileSMS".utf8)
        XCTAssertEqual(p, expected)
        XCTAssertEqual(try SapCodec.decodeFrame(try SapCodec.encodeSingle(service: 7, message: p, transportMtu: 500)).serviceId, 7)
    }

    func testNotificationTruncatesUtf8Safely() {
        let title = String(repeating: "測", count: 30)      // 90 bytes -> 20 characters (60 bytes)
        let body = String(repeating: "試", count: 50)       // 150 bytes -> 33 characters (99 bytes)
        let p = NotificationCodec.newNotification(sequence: 1, title: title, text: body, appName: "A",
                                                  packageName: "p", when: Date(timeIntervalSince1970: 0), appId: 20)
        XCTAssertEqual(p[1], 10)
        let titleIndex = 2 + 2 + 5 + 4 + 9          // after type, seq, appId("20"), time
        XCTAssertEqual(p[titleIndex], 0x03)
        XCTAssertEqual(p[titleIndex + 1], 60)
        let bodyIndex = titleIndex + 2 + 60
        XCTAssertEqual(p[bodyIndex], 0x04)
        XCTAssertEqual(LE.readU16(p, bodyIndex + 1), 99)
        XCTAssertNotNil(String(bytes: p[(bodyIndex + 3)..<(bodyIndex + 3 + 99)], encoding: .utf8))
    }

    func testNotificationAck() {
        XCTAssertTrue(NotificationCodec.parseAck([0x40, 1, 42, 0, 0, 0, 11, 1])! == (42, true))
        XCTAssertNil(NotificationCodec.parseAck([0x40, 1, 42]))
        XCTAssertEqual(NotificationCodec.deleteFromMobile(sequence: 7), [0x01, 0x01, 7, 0, 0, 0])
        XCTAssertEqual(NotificationCodec.clearAllFromMobile, [0x08])
        XCTAssertTrue(NotificationCodec.isIconCapability([0x4d, 2, 5, 3, 6, 2, 52, 112]))
    }

    func testNotificationDeletedOrClearedOnBand() {
        XCTAssertEqual(NotificationCodec.parseBandCommand([0x02, 0x01, 7, 0, 0, 0]), .deleted(sequence: 7))
        // Variable format: the count after the header is not read as a parameter.
        XCTAssertEqual(NotificationCodec.parseBandCommand([0x82, 0x01, 0x01, 0x2c, 1, 0, 0]), .deleted(sequence: 300))
        XCTAssertEqual(NotificationCodec.parseBandCommand([0x09]), .clearedAll)
        XCTAssertNil(NotificationCodec.parseBandCommand([0x02, 0x01, 0, 0, 0, 0]))     // no positive sequence
        XCTAssertNil(NotificationCodec.parseBandCommand([0x49]))                       // a response, not a request
        XCTAssertNil(NotificationCodec.parseBandCommand([0x03, 0x01, 7, 0, 0, 0]))     // icon request
        XCTAssertNil(NotificationCodec.parseBandCommand([0x40, 1, 7, 0, 0, 0, 11, 1])) // acknowledgement
    }

    func testCallPackets() {
        let date = Date(timeIntervalSince1970: 1)
        XCTAssertEqual(CallCodec.enableNotification(), [0x08, 0x01])
        XCTAssertEqual(CallCodec.state(.ringing), [0x03, 0x01])
        XCTAssertEqual(CallCodec.state(.offhook), [0x03, 0x02])
        XCTAssertEqual(CallCodec.state(.idle), [0x03, 0x00])
        let agent = Array("com.samsung.android.providers.sacall.SACallHandlerService".utf8)
        var contact: [UInt8] = [0x82, 7, 0, 1, 7, 1, 0, 0, 0, 5, UInt8(agent.count)] + agent
        contact += [6] + LE.i64(1000)
        contact += [4, 4] + Array("Test".utf8) + [3, 0] + [9, 0]
        XCTAssertEqual(CallCodec.contactPacket(name: "Test", number: "", when: date), contact)
        var missed: [UInt8] = [0x86, 3, 4, 4] + Array("Test".utf8) + [3, 0]
        missed += [6] + LE.i64(1000)
        XCTAssertEqual(CallCodec.missedCallPacket(name: "Test", number: "", when: date), missed)
        XCTAssertEqual(CallCodec.parseBandAction([0x05]), .reject)
        XCTAssertEqual(CallCodec.parseBandAction([0x01]), .silence)
        XCTAssertNil(CallCodec.parseBandAction([0x45]))
    }
}
