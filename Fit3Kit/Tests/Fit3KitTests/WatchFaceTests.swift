// SPDX-License-Identifier: GPL-3.0-only
// Vectors from Fit3SapCodecTest.kt in yuriyurin/Fit3-App (the "Actual RX" entry is a real band reply).
import XCTest
@testable import Fit3Kit

private func h(_ s: String) -> [UInt8] { [UInt8](hex: s)! }

final class WatchFaceTests: XCTestCase {
    private let realEntry = "18080450050130060e77665f6e616d652d303030383000080209000a020b010c00"

    func testRealInstalledListUsesFullIdFromName() throws {
        let faces = try XCTUnwrap(WatchFaceCodec.parseInstalledFaces(h("c10301" + realEntry)))
        XCTAssertEqual(faces, [WatchFaceCodec.Face(faceId: 80, sampler: 2, name: "wf_name-00080", current: true)])
        XCTAssertTrue(faces[0].selectable)
    }

    func testRealAllFacesInfo() {
        let info = WatchFaceCodec.parseAllFacesInfo(h("c00050010a02010301" + realEntry))
        XCTAssertEqual(info?.maximum, 10)
        XCTAssertEqual(info?.currentId, 80)
        XCTAssertEqual(info?.faces.count, 1)
    }

    func testSimpleListAndNameBytesThatLookLikeFields() {
        XCTAssertEqual(WatchFaceCodec.parseInstalledFaces(h("410301180204161d03")),
                       [WatchFaceCodec.Face(faceId: 22, sampler: 3, name: nil, current: false)])
        XCTAssertEqual(WatchFaceCodec.parseInstalledFaces(h("c10301180304160603041d180803")),
                       [WatchFaceCodec.Face(faceId: 22, sampler: 3, name: "\u{4}\u{1d}\u{18}", current: false)])
        XCTAssertEqual(WatchFaceCodec.parseInstalledFaces(h("c10300")), [])
    }

    func testMalformedListsAreRejected() {
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(h("41030118020416ff03")))     // unknown field
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(h("c10302180204160800")))     // missing second entry
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(h("c1030118020416080000")))   // trailing data
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(h("c103011803041608001d01"))) // conflicting sampler
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(h("c1030118020416060901")))   // truncated name
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(h("c10300ff")))
        XCTAssertNil(WatchFaceCodec.parseAllFacesInfo(h("c00016010a02020300")))       // counts differ
        XCTAssertNil(WatchFaceCodec.parseAllFacesInfo(h("c00016010002000300")))       // no maximum
        // The same face twice.
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(h("c10302180204161d03180204161d03")))
    }

    func testNameIdMustMatchWireId() {
        // wf_name-00336: low byte 0x50 (80) — accepted as full id 336, but not selectable remotely.
        let name = Array("wf_name-00336".utf8)
        let good: [UInt8] = [0xc1, 0x03, 0x01, 0x18, 0x03, 0x04, 0x50, 0x06, UInt8(name.count)] + name + [0x08, 0x01]
        let face = WatchFaceCodec.parseInstalledFaces(good)?.first
        XCTAssertEqual(face?.faceId, 336)
        XCTAssertEqual(face?.wireId, 80)
        XCTAssertEqual(face?.selectable, false)
        XCTAssertNil(face.flatMap(WatchFaceCodec.setCurrentFaceRequest))

        var bad = good
        bad[6] = 0x51   // wire id disagrees with the name
        XCTAssertNil(WatchFaceCodec.parseInstalledFaces(bad))
    }

    func testSelection() {
        let face = WatchFaceCodec.Face(faceId: 22, sampler: 3, name: nil, current: false)
        XCTAssertEqual(WatchFaceCodec.setCurrentFaceRequest(face), h("0304161d03"))
        XCTAssertEqual(WatchFaceCodec.parseSetCurrentFaceResponse(h("4304161d03")),
                       WatchFaceCodec.Selection(wireId: 22, sampler: 3))
        XCTAssertNil(WatchFaceCodec.parseSetCurrentFaceResponse(h("4304161c03")))
        XCTAssertEqual(WatchFaceCodec.parseCurrentFace(h("4204161d03")),
                       WatchFaceCodec.Selection(wireId: 22, sampler: 3))
        XCTAssertNil(WatchFaceCodec.parseCurrentFace(h("420516")))
        XCTAssertNil(WatchFaceCodec.parseCurrentFace(h("4304161d03")))   // a select reply is not a current reply
    }
}
