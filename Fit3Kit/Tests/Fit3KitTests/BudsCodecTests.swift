// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Fit3Kit

final class BudsCodecTests: XCTestCase {
    func testNoiseControlFrameMatchesKnownBytes() {
        // "ANC on" as documented by Pinna (captured on Galaxy Buds3 Pro).
        XCTAssertEqual(BudsCommand.noiseMode(.anc).frame, [0xFD, 0x04, 0x00, 0x78, 0x01, 0xD1, 0x91, 0xDD])
    }

    func testFrameRoundTripAndBadCrc() {
        let frame = BudsCommand.findEarbuds(true).frame
        XCTAssertEqual(frame, [0xFD, 0x03, 0x00, 0xA0, 0xEA, 0xB5, 0xDD])
        let decoded = BudsFrame.decode(frame)
        XCTAssertEqual(decoded?.id, 0xA0)
        XCTAssertEqual(decoded?.payload, [])
        XCTAssertEqual(decoded?.isResponse, false)
        var broken = frame
        broken[4] ^= 0x01
        XCTAssertNil(BudsFrame.decode(broken))
    }

    func testCustomEqualizerUsesSignedBytesAndClamps() {
        let command = BudsCommand.customEqualizer([-10, -5, 0, 3, 10, 12, 0, 0, -1])
        XCTAssertEqual(command.id, 0x89)
        XCTAssertEqual(command.payload, [9, 0xF6, 0xFB, 0x00, 0x03, 0x0A, 0x0A, 0x00, 0x00, 0xFF])
        XCTAssertEqual(command.frame, [0xFD, 0x0D, 0x00, 0x89, 0x09, 0xF6, 0xFB, 0x00, 0x03, 0x0A, 0x0A, 0x00, 0x00,
                                       0xFF, 0xB5, 0xFD, 0xDD])
        // Missing bands are 0.
        XCTAssertEqual(BudsCommand.customEqualizer([1]).payload, [9, 1, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    func testValuesStayInRange() {
        XCTAssertEqual(BudsCommand.ambientLevel(9).payload, [4])
        XCTAssertEqual(BudsCommand.ambientLevel(-1).payload, [0])
        XCTAssertEqual(BudsCommand.balance(40).payload, [32])
        XCTAssertEqual(BudsCommand.equalizer(preset: 8).payload, [6])
    }

    func testSeamlessSwitchingIsInverted() {
        XCTAssertEqual(BudsCommand.seamlessSwitching(true).frame, [0xFD, 0x04, 0x00, 0xAF, 0x00, 0x40, 0x0D, 0xDD])
        XCTAssertEqual(BudsCommand.seamlessSwitching(false).payload, [1])
        XCTAssertEqual(BudsCommand.gameMode(true).payload, [1])
    }

    func testBatteryPartsAndLevels() {
        // 2904: format, exponent, unit (2), namespace, description (2 bytes LE).
        XCTAssertEqual(BudsGATT.batteryPart(presentationFormat: [0x04, 0x00, 0xAD, 0x27, 0x01, 0x0D, 0x01]), .left)
        XCTAssertEqual(BudsGATT.batteryPart(presentationFormat: [0x04, 0x00, 0xAD, 0x27, 0x01, 0x0E, 0x01]), .right)
        XCTAssertEqual(BudsGATT.batteryPart(presentationFormat: [0x04, 0x00, 0xAD, 0x27, 0x01, 0x10, 0x01]), .chargingCase)
        XCTAssertNil(BudsGATT.batteryPart(presentationFormat: [0x04, 0x00, 0xAD, 0x27, 0x01, 0x00, 0x00]))
        XCTAssertNil(BudsGATT.batteryPart(presentationFormat: [0x04]))
        XCTAssertEqual(BudsGATT.batteryPercent([87]), 87)
        XCTAssertNil(BudsGATT.batteryPercent([255]))
        XCTAssertNil(BudsGATT.batteryPercent([]))
    }

    func testVolumeStateAndControl() {
        let state = BudsGATT.volumeState([128, 0, 7])
        XCTAssertEqual(state?.volume, 128)
        XCTAssertEqual(state?.muted, false)
        XCTAssertEqual(state?.counter, 7)
        XCTAssertNil(BudsGATT.volumeState([1, 0]))
        XCTAssertEqual(BudsGATT.setVolume(300, counter: 7), [0x04, 7, 255])
    }
}
