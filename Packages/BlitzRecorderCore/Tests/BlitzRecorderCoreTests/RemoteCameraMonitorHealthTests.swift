import Foundation
import XCTest
@testable import BlitzRecorderCore

final class RemoteCameraMonitorHealthTests: XCTestCase {
    func testMissingVideoEscalatesInIdleAndResetsOnFreshFrame() {
        let start = ContinuousClock.now
        var monitor = RemoteCameraMonitorHealth(now: start)
        func tick(_ seconds: Int) -> RemoteCameraPreviewRecovery? {
            monitor.recovery(.init(now: start + .seconds(seconds), transferring: false, takingVideo: false))
        }
        XCTAssertNil(tick(3))
        XCTAssertEqual(tick(4), .resetEncoder)
        XCTAssertNil(tick(8))
        XCTAssertEqual(tick(10), .restartPreview)
        XCTAssertNil(tick(38))
        monitor.receivedFrame(at: start + .seconds(39))
        XCTAssertNil(tick(40))
        XCTAssertEqual(tick(43), .resetEncoder)
    }

    func testRecordingAndTransferNeverRestartCamera() {
        let start = ContinuousClock.now
        var monitor = RemoteCameraMonitorHealth(now: start)
        for seconds in stride(from: 4, through: 180, by: 2) {
            let action = monitor.recovery(.init(now: start + .seconds(seconds), transferring: false, takingVideo: true))
            XCTAssertNotEqual(action, .restartPreview)
        }
        XCTAssertNil(monitor.recovery(.init(now: start + .seconds(200), transferring: true, takingVideo: false)))
        XCTAssertNil(monitor.recovery(.init(now: start + .seconds(202), transferring: false, takingVideo: false)))
    }

    func testOnlyNegotiatedMacConnectionsExpire() throws {
        let start = ContinuousClock.now
        var heartbeat = RemoteCameraMacHeartbeat()
        XCTAssertFalse(heartbeat.expired(at: start + .seconds(90)))
        heartbeat.receive(at: start)
        XCTAssertFalse(heartbeat.expired(at: start + .seconds(11)))
        heartbeat.receive(at: start + .seconds(11))
        XCTAssertFalse(heartbeat.expired(at: start + .seconds(15)))
        XCTAssertTrue(heartbeat.expired(at: start + .seconds(23)))
        try assertCodableRoundTrip(RemoteCameraCommand.monitorHeartbeat(recovery: nil))
        try assertCodableRoundTrip(RemoteCameraCommand.monitorHeartbeat(recovery: .resetEncoder))
        try assertCodableRoundTrip(RemoteCameraCommand.monitorHeartbeat(recovery: .restartPreview))
        let oldTrust = RemoteCameraPairingTrust(deviceID: UUID(), deviceName: "Phone", publicKeyFingerprint: "key")
        let data = try JSONEncoder().encode(oldTrust)
        XCTAssertNil(try JSONDecoder().decode(RemoteCameraPairingTrust.self, from: data).supportsMonitorHeartbeat)
    }
}
