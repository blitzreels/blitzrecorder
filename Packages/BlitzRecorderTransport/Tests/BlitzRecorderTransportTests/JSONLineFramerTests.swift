import Foundation
import Network
import XCTest
@testable import BlitzRecorderTransport

final class JSONLineFramerTests: XCTestCase {
    func testSplitsCompleteFramesAcrossChunks() throws {
        var framer = JSONLineFramer()

        XCTAssertEqual(try framer.append(Data(#"{"a":1}"#.utf8)), [])
        let frames = try framer.append(Data("\n{\"b\":2}\n".utf8))

        XCTAssertEqual(frames.map { String(decoding: $0, as: UTF8.self) }, [
            #"{"a":1}"#,
            #"{"b":2}"#
        ])
    }

    func testThrowsWhenBufferedFrameIsTooLarge() {
        var framer = JSONLineFramer(maximumFrameLength: 4)

        XCTAssertThrowsError(try framer.append(Data("12345".utf8))) { error in
            XCTAssertEqual(error as? JSONFrameConnectionError, .frameTooLarge(5))
        }
    }

    func testSplitsMixedBinaryAndJSONFramesAcrossChunks() throws {
        var framer = JSONLineFramer()
        let payload = Data([0x01, 0x0A, 0xFF, 0x00, 0x7B, 0x0A])
        let wire = JSONLineFramer.encodeBinary(payload) + Data("{\"ok\":true}\n".utf8)

        let split = wire.index(wire.startIndex, offsetBy: 4)
        XCTAssertEqual(try framer.append(Data(wire[..<split])), [])
        let frames = try framer.append(Data(wire[split...]))

        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].first, JSONLineFramer.binaryMagic)
        XCTAssertEqual(Data(frames[0].dropFirst()), payload)
        XCTAssertEqual(String(decoding: frames[1], as: UTF8.self), #"{"ok":true}"#)
    }

    func testDirectTCPServiceBuildsHostPortEndpoint() {
        let service = DiscoveredBonjourService.directTCP(host: "192.168.1.10", port: 49152)

        XCTAssertEqual(service.id, "direct:192.168.1.10:49152")
        XCTAssertEqual(service.endpointDescription, "192.168.1.10:49152")
        guard case .hostPort(let host, let port) = service.endpoint else {
            return XCTFail("Expected hostPort endpoint")
        }
        XCTAssertEqual("\(host)", "192.168.1.10")
        XCTAssertEqual(port.rawValue, 49152)
    }
}
