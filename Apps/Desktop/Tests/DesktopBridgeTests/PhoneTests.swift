import BlitzRecorderCore
import Foundation
import XCTest
@testable import DesktopBridge

final class PhoneTests: XCTestCase {
    func testLocalAddressesOnly() throws {
        for value in ["127.0.0.1", "192.168.10.15", "10.0.0.6", "172.20.8.12", "169.254.1.1"] {
            let item = try PhoneEndpoint.direct(["host": value])
            XCTAssertEqual(item.port, RemoteCameraConstants.defaultControlPort)
            XCTAssertEqual(item.route, .network(value))
        }
        for value in ["255.255.255.255", "10.0.0.256", "0.0.0.0", "127.0.0.01", "172.32.0.1", "example.com", "8.8.8.8"] {
            XCTAssertThrowsError(try PhoneEndpoint.direct(["host": value]))
        }
        XCTAssertThrowsError(try PhoneEndpoint.direct(["host": "10.0.0.1", "port": 80]))
    }

    func testDiscoveryReadsCompressedServiceReplyAndRejectsBadPointers() throws {
        var packet = PhoneDiscovery.query
        packet[2] = 132
        packet[7] = 2
        packet += [192, 12, 0, 12, 0, 1, 0, 0, 0, 120, 0, 9]
        let pointer = UInt8(packet.count)
        packet += [6] + Array("Camera".utf8) + [192, 12]
        packet += [192, pointer, 0, 33, 128, 1, 0, 0, 0, 120, 0, 7, 0, 0, 0, 0, 195, 80, 0]
        let devices = try PhoneDiscovery.decode(.init(bytes: packet, address: "192.168.1.3"))
        XCTAssertEqual(devices, [.init(route: .network("192.168.1.3"), port: 50_000, name: "Camera")])
        XCTAssertTrue(try PhoneDiscovery.decode(.init(bytes: packet, address: "203.0.113.1")).isEmpty)
        packet[Int(pointer) + 8] = pointer
        XCTAssertThrowsError(try PhoneDiscovery.decode(.init(bytes: packet, address: "10.0.0.1")))
    }

    func testBinaryMonitorPacketsBetweenSplitControlMessages() throws {
        var stream = PhoneFramer()
        let frame = RemoteCameraMonitorVideoFrame(codec: .h264, data: Data([0, 0, 0, 2, 101, 10]),
            width: 320, height: 180, presentationTimeSeconds: 2, isKeyFrame: true, sequenceNumber: 55,
            h264SPS: Data([103]), h264PPS: Data([104]))
        let payload = RemoteCameraMonitorVideoFrameBinaryCodec.encode(frame)
        let event = RemoteCameraEvent.studioAction(.markMoment)
        let control = try JSONEncoder().encode(event) + Data([10])
        let packet = control + Data([2, 0, 0, 0, UInt8(payload.count)]) + payload + control
        var decoded = [RemoteCameraEvent]()
        for byte in packet { decoded += try stream.receive(Data([byte])) }
        XCTAssertEqual(decoded, [event, .monitorVideoFrame(frame), event])
        XCTAssertEqual(try PhoneMonitor.annexB(frame), Data([0, 0, 0, 1, 103, 0, 0, 0, 1, 104, 0, 0, 0, 1, 101, 10]))
        var broken = frame
        broken.data = Data([0, 0, 0, 5, 6])
        XCTAssertThrowsError(try PhoneMonitor.annexB(broken))
        XCTAssertThrowsError(try stream.receive(Data([2, 255, 255, 255, 255])))
    }

    func testUnpairedCannotControlCameraOrImportFile() throws {
        let session = DesktopPhone()
        for action in ["settings", "hud", "prepare", "start", "bind", "stop", "retry", "pause", "pair"] {
            XCTAssertThrowsError(try session.handle(["action": action]))
        }
        let state = try session.handle(["action": "state"])
        XCTAssertNil(state["settings"])
        XCTAssertNil(state["monitor"])
        XCTAssertEqual(state["phase"] as? String, "disconnected")
    }
}
