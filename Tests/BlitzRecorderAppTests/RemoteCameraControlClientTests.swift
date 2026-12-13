import BlitzRecorderTransport
import Network
@testable import BlitzRecorderApp
import XCTest

@MainActor
final class RemoteCameraControlClientTests: XCTestCase {
    func testConnectReusesExistingConnectionForSameServiceByDefault() {
        let client = RemoteCameraControlClient()
        let service = makeService()

        client.connect(to: service)
        client.connect(to: service)

        XCTAssertEqual(client.connectionAttemptCount, 1)
        client.cancel()
    }

    func testForcedReconnectStartsFreshConnectionForSameService() {
        let client = RemoteCameraControlClient()
        let service = makeService()

        client.connect(to: service)
        client.connect(to: service, forceReconnect: true)

        XCTAssertEqual(client.connectionAttemptCount, 2)
        client.cancel()
    }

    func testWiredSelectionUsesKnownPhoneOrAvoidsAnAmbiguousUSBConnection() throws {
        let first = USBMuxClient.Device(deviceID: 1, serialNumber: "first", connectionType: "USB")
        let second = USBMuxClient.Device(deviceID: 2, serialNumber: "second", connectionType: "USB")
        let known = try XCTUnwrap(RemoteCameraControlClient.usbFingerprint(second))
        XCTAssertNil(RemoteCameraControlClient.usbDevice(for: .init(devices: [first, second], knownDevice: nil)))
        XCTAssertNil(RemoteCameraControlClient.usbDevice(for: .init(devices: [first], knownDevice: known)))
        XCTAssertEqual(RemoteCameraControlClient.usbDevice(for: .init(devices: [first, second], knownDevice: known)), second)
        XCTAssertEqual(RemoteCameraControlClient.usbDevice(for: .init(devices: [first], knownDevice: nil)), first)
    }

    private func makeService() -> DiscoveredBonjourService {
        DiscoveredBonjourService(
            id: "Alice-iPhone._blitzrecorder-camera._tcp.local.",
            name: "Alice iPhone",
            endpointDescription: "_blitzrecorder-camera._tcp.local.",
            endpoint: .hostPort(host: "127.0.0.1", port: 9)
        )
    }
}
