@testable import BlitzRecorderApp
@testable import BlitzRecorderCameraExtension
import CoreMediaIO
import XCTest

final class VirtualDevicePublicationTests: XCTestCase {
    @MainActor
    func testCamerasFollowLiveAndExpireWhenPublisherDisappears() async throws {
        let devices = ["16:9", "9:16"].map {
            CameraDeviceConfiguration(
                deviceName: "Test camera (\($0))", deviceID: UUID(), sourceStreamID: UUID(), sinkStreamID: UUID(),
                frameSizes: [$0 == "16:9" ? CameraFrameSize.horizontal : CameraFrameSize.vertical]
            )
        }
        let source = CameraProviderSource(configuration: .init(devices: devices))
        let identity = VirtualCameraIdentity(
            extensionBundleIdentifier: "test.camera", deviceID: devices[0].deviceID, verticalDeviceID: devices[1].deviceID
        )
        func expectDevices(_ ids: Set<UUID>) async throws {
            for _ in 0..<50 {
                if Set(source.provider.devices.map(\.deviceID)) == ids { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(Set(source.provider.devices.map(\.deviceID)), ids)
        }
        let both = Set(devices.map(\.deviceID))
        XCTAssertTrue(source.provider.devices.isEmpty)
        let session = LiveOutputSession(identity: identity)
        let settings = RecordingSettings()
        let library = SceneLibrary.defaultLibrary()
        session.followSettings { (settings, library) }
        defer { session.stopFollowingSettings() }
        try await expectDevices(both)
        try await Task.sleep(for: .milliseconds(4300))
        XCTAssertEqual(source.provider.devices.count, 2)
        session.stopFollowingSettings()
        try await expectDevices([])
        identity.signalLive(true)
        try await expectDevices(both)
        try await Task.sleep(for: .seconds(4))
        try await expectDevices([])
    }
}
