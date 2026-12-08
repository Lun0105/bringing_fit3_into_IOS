// SPDX-License-Identifier: GPL-3.0-only
// Vectors from Fit3NotificationCodecTest.kt and Fit3NotificationIconSenderTest.kt in yuriyurin/Fit3-App.
import XCTest
@testable import Fit3Kit

final class NotificationIconTests: XCTestCase {
    // MARK: Codec

    func testNotificationCarriesIconUrl() {
        let packet = NotificationCodec.newNotification(sequence: 1, title: "Title", text: "Body", appName: "Nekogram",
                                                       packageName: "tw.nekomimi.nekogram", when: Date(timeIntervalSince1970: 1.234),
                                                       appId: 28, iconUrl: "APP_ICON_28", iconNewlyAdded: true)
        XCTAssertEqual(packet[1], 12)
        let url = Array("APP_ICON_28".utf8)
        XCTAssertNotNil((0...(packet.count - url.count)).first { Array(packet[$0..<($0 + url.count)]) == url })
        // ... then "newly added", then the package name last.
        let package = Array("tw.nekomimi.nekogram".utf8)
        XCTAssertEqual(Array(packet.suffix(package.count + 2 + 2)), [19, 1, 18, UInt8(package.count)] + package)
    }

    func testNotificationWithoutIconIsUnchanged() {
        let packet = NotificationCodec.newNotification(sequence: 42, title: "Тест", text: "Привет", appName: "Fit3",
                                                       packageName: "io.test", when: Date(timeIntervalSince1970: 1.234), appId: 20)
        XCTAssertEqual(packet[0], 0x80)
        XCTAssertEqual(packet[1], 10)
        XCTAssertFalse(String(decoding: packet, as: UTF8.self).contains("APP_ICON_"))
    }

    func testIconAlreadySentIsNotMarkedNew() {
        let packet = NotificationCodec.newNotification(sequence: 1, title: "T", text: "B", appName: "A",
                                                       packageName: "p", when: Date(), appId: 28,
                                                       iconUrl: "APP_ICON_28", iconNewlyAdded: false)
        XCTAssertEqual(packet[1], 11)
        XCTAssertEqual(Array(packet.suffix(3)), [18, 1, 0x70])
        XCTAssertFalse(packet.suffix(5).starts(with: [19, 1]))
    }

    func testInlineMonochromeIcon() {
        let packet = NotificationCodec.newNotification(sequence: 1, title: "T", text: "B", appName: "A",
                                                       packageName: "p", when: Date(), appId: 28, iconBinary: [0xAA, 0x55])
        XCTAssertEqual(packet[1], 11)
        XCTAssertEqual(Array(packet.suffix(10)), [7, 2, 0, 0, 0, 0xAA, 0x55, 18, 1, 0x70])
    }

    func testParsesIconRequestAndCapability() {
        let request: [UInt8] = [3, 9, 11] + Array("APP_ICON_28".utf8) + [35, 35]
        let parsed = NotificationIconCodec.parseRequest(request)
        XCTAssertEqual(parsed?.url, "APP_ICON_28")
        XCTAssertEqual(parsed?.size, 35)
        let capability: [UInt8] = [13, 2, 5, 5, 6, 1, 35]
        XCTAssertEqual(NotificationIconCodec.parseCapability(capability), .init(format: 5, sizes: [35]))

        let response = NotificationIconCodec.response(url: "APP_ICON_28", image: [1, 2, 3], size: 35)
        XCTAssertEqual(response[0], 0x43)
        let imageParam = response.firstIndex(of: 7)!
        XCTAssertEqual(Array(response[(imageParam + 1)...(imageParam + 7)]), [3, 0, 0, 0, 1, 2, 3])
        XCTAssertEqual(Array(response.suffix(5)), [35, 35, 0, 0, 0])
    }

    func testFit3CapabilityAndLargeIconRequest() {
        let request: [UInt8] = [3, 9, 11] + Array("APP_ICON_28".utf8) + [35, 112]
        XCTAssertEqual(NotificationIconCodec.parseRequest(request)?.size, 112)
        let capability: [UInt8] = [0x4d, 8, 0, 1, 1, 1, 2, 1, 3, 1, 4, 1, 5, 3, 7, 1, 6, 2, 52, 112]
        XCTAssertEqual(NotificationIconCodec.parseCapability(capability), .init(format: 3, sizes: [52, 112]))
        XCTAssertNil(NotificationIconCodec.parseRequest(Array(request.dropLast()) + [127]))
        XCTAssertNil(NotificationIconCodec.parseRequest([3, 9, 5] + Array("OTHER".utf8) + [35, 52]))
        XCTAssertNil(NotificationIconCodec.parseRequest([0x43, 9, 11] + Array("APP_ICON_28".utf8) + [35, 52]))
    }

    // MARK: Pixel formats

    /// 2×2: opaque red, half-transparent green, transparent blue, opaque white.
    private let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 100, 0, 0, 255, 0, 255, 255, 255, 255]

    func testEncodesRGBAWithInvertedAlpha() {
        XCTAssertEqual(NotificationIconCodec.encode(rgba: pixels, size: 2, format: 3),
                       [255, 0, 0, 0, 0, 255, 0, 155, 0, 0, 255, 255, 255, 255, 255, 0])
    }

    func testEncodesRGB565() {
        XCTAssertEqual(NotificationIconCodec.encode(rgba: pixels, size: 2, format: 2),
                       [0x00, 0xF8, 0xE0, 0x07, 0x1F, 0x00, 0xFF, 0xFF])
    }

    func testEncodesTransparencyPlusRGB565() {
        XCTAssertEqual(NotificationIconCodec.encode(rgba: pixels, size: 2, format: 5),
                       [0x00, 0xF8, 0x00, 0xFF, 0x07, 0xE0, 0xFF, 0x00, 0x1F, 0x00, 0xFF, 0xFF])
    }

    func testEncodesOneBit() {
        XCTAssertEqual(NotificationIconCodec.encode(rgba: pixels, size: 2, format: 1), [0b1000_0000, 0b0100_0000])
        XCTAssertNil(NotificationIconCodec.encode(rgba: pixels, size: 2, format: 4))
        XCTAssertNil(NotificationIconCodec.encode(rgba: pixels, size: 3, format: 3))
    }

    // MARK: Chunked sending

    private func ack(_ version: Int, _ success: Bool) -> [UInt8] {
        [62, UInt8((version << 3) | (success ? 1 : 0)), 12, 0, 0, 0]
    }

    func testRGBA52FitsChunksAndReassembles() throws {
        let bytes = (0..<(52 * 52 * 4 + 22)).map { UInt8($0 % 251) }
        let sender = NotificationIconSender()
        let batch = try XCTUnwrap(sender.enqueue(key: "icon", payload: bytes).batch)
        XCTAssertEqual(batch.packets.count, 12)
        for (index, packet) in batch.packets.enumerated() {
            XCTAssertLessThanOrEqual(packet.count, 980)
            XCTAssertEqual(packet[0], 63)
            XCTAssertEqual(LE.readU32(packet, 2), UInt32(index))
            XCTAssertEqual(Int(packet[1]) >> 3, batch.version)
            XCTAssertEqual(Int(packet[1]) & 3, index == 0 ? 0 : (index == 11 ? 2 : 1))
            XCTAssertNoThrow(try SapCodec.encodeMessage(service: 7, message: packet, transportMtu: 500))
        }
        XCTAssertEqual(batch.packets.flatMap { $0.dropFirst(6) }, bytes)
        XCTAssertEqual(sender.acknowledge(ack(batch.version, true)).acceptedKey, "icon")
    }

    func testRGBA112KeepsAllPixelsAndResetStopsOldTransfer() throws {
        let bytes = (0..<(112 * 112 * 4 + 22)).map { UInt8($0 % 251) }
        let sender = NotificationIconSender()
        let batch = try XCTUnwrap(sender.enqueue(key: "large", payload: bytes).batch)
        XCTAssertEqual(batch.packets.count, 52)
        XCTAssertTrue(sender.isCurrent(batch.version))
        XCTAssertEqual(batch.packets.flatMap { $0.dropFirst(6) }, bytes)
        XCTAssertEqual(sender.acknowledge(ack(batch.version, true)).acceptedKey, "large")
        XCTAssertFalse(sender.isCurrent(batch.version))
        let next = try XCTUnwrap(sender.enqueue(key: "next", payload: bytes).batch)
        sender.reset()
        XCTAssertFalse(sender.isCurrent(next.version))
    }

    func testFailureRetriesThreeTimesAndIgnoresStaleAck() throws {
        let sender = NotificationIconSender()
        let first = try XCTUnwrap(sender.enqueue(key: "icon", payload: [UInt8](repeating: 0, count: 5000)).batch)
        XCTAssertNil(sender.acknowledge(ack((first.version + 1) % 32, true)).acceptedKey)
        let second = try XCTUnwrap(sender.timeout(first.version).batch)
        XCTAssertNil(sender.acknowledge(ack(first.version, true)).acceptedKey)
        let third = try XCTUnwrap(sender.acknowledge(ack(second.version, false)).batch)
        XCTAssertEqual(sender.timeout(third.version).failedKey, "icon")
        XCTAssertNil(sender.timeout(third.version).batch)
    }

    func testQueuedIconStartsOnlyAfterAckAndResetDropsPending() throws {
        let sender = NotificationIconSender()
        let payload = [UInt8](repeating: 0, count: 5000)
        let first = try XCTUnwrap(sender.enqueue(key: "a", payload: payload).batch)
        XCTAssertNil(sender.enqueue(key: "b", payload: payload).batch)
        XCTAssertNil(sender.enqueue(key: "b", payload: payload).batch)
        let second = sender.acknowledge(ack(first.version, true))
        XCTAssertEqual(second.acceptedKey, "a")
        let batch = try XCTUnwrap(second.batch)
        sender.reset()
        XCTAssertNil(sender.timeout(batch.version).batch)
    }
}
