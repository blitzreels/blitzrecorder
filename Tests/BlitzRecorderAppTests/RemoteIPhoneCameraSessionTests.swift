import BlitzRecorderCore
import BlitzRecorderTransport
import Network
@testable import BlitzRecorderApp
import XCTest

@MainActor
final class RemoteIPhoneCameraSessionTests: XCTestCase {
    func testDirectConnectionValidatesHostAndPortBeforeSavingSelection() {
        var settings = RecordingSettings()
        var messages: [String] = []
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control
        )
        session.onMessage = { messages.append($0) }

        session.connectDirect(host: "  ", portString: "abc")

        XCTAssertNil(settings.selectedCameraID)
        XCTAssertTrue(control.connections.isEmpty)
        XCTAssertEqual(messages, ["Enter the iPhone IP address and the port shown in the companion app."])
    }

    func testDirectConnectionSavesRemoteSelectionAndConnects() {
        var settings = RecordingSettings()
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control
        )

        session.connectDirect(host: " 127.0.0.1 ", portString: " 49152 ")

        XCTAssertEqual(control.connections.count, 1)
        XCTAssertEqual(control.connections.first?.service.name, "Direct iPhone 127.0.0.1:49152")
        XCTAssertFalse(control.connections.first?.forceReconnect ?? true)
        XCTAssertEqual(
            RemoteCameraProviderID.serviceID(from: settings.selectedCameraID),
            control.connections.first?.service.id
        )
    }

    func testDiscoveryChurnKeepsLiveCameraAndSavedSettings() async {
        let phone = makeService(id: "Alice._blitzrecorder-camera._tcp.local.", name: "Alice")
        let other = makeService(id: "Bob._blitzrecorder-camera._tcp.local.", name: "Bob")
        var settings = RecordingSettings()
        let selected = RemoteCameraProviderID.make(for: phone.id)
        settings.selectedCameraID = selected
        settings.remoteCameraSettingsByServiceID[phone.id] = RemoteCameraSettings(lens: .telephoto)
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(settings: { settings }, saveSettings: { settings = $0 },
                                  browser: browser, control: control)
        session.startDiscoveryIfNeeded()
        browser.publish(services: [phone])
        await Task.yield()
        control.isConnected = true
        control.onStateChanged?(.connected)
        await Task.yield()
        browser.publish(services: [])
        await Task.yield()
        XCTAssertEqual(session.cameraOptions().map(\.id), [selected])
        browser.publish(services: [phone])
        await Task.yield()
        session.selectCamera(id: selected)
        XCTAssertEqual(control.connections.count, 1)
        browser.publish(services: [other])
        await Task.yield()
        XCTAssertEqual(settings.selectedCameraID, selected)
        XCTAssertEqual(session.selectedConnectionState(), .connected)
        XCTAssertEqual(session.selectedRemoteServiceID().flatMap { settings.remoteCameraSettingsByServiceID[$0]?.lens }, .telephoto)
        session.shutdown()
    }

    func testRediscoveredSelectedServiceForcesReconnect() async {
        let service = makeService(id: "Alice-iPhone._blitzrecorder-camera._tcp.local.", name: "Alice iPhone")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: service.id)
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control
        )

        session.startDiscoveryIfNeeded()
        browser.publish(services: [service])
        await Task.yield()

        XCTAssertTrue(browser.didStart)
        XCTAssertEqual(control.connections.count, 1)
        XCTAssertEqual(control.connections.first?.service.id, service.id)
        XCTAssertTrue(control.connections.first?.forceReconnect ?? false)
    }

    func testRotationChangeWhileConnectingPreservesSavedLensAndFormat() {
        var settings = RecordingSettings()
        let serviceID = "Alice._blitzrecorder-camera._tcp.local."
        settings.selectedCameraID = RemoteCameraProviderID.make(for: serviceID)
        var saved = RemoteCameraSettings(lens: .telephoto, formatID: "3840x2160")
        saved.captureProfileID = .highEfficiency
        settings.remoteCameraSettingsByServiceID[serviceID] = saved
        let session = makeSession(settings: { settings }, saveSettings: { settings = $0 },
                                  browser: FakeRemoteIPhoneCameraBrowser(), control: FakeRemoteIPhoneCameraControl())
        session.applySettingsIntent(.rotationDegrees(270))
        saved.usesAutomaticRotation = false
        saved.rotationDegrees = 270
        XCTAssertEqual(settings.remoteCameraSettingsByServiceID[serviceID], saved)
        XCTAssertNil(session.sessionState.telemetry(for: serviceID))
        session.shutdown()
    }

    func testRemoteSettingsSendIsDebouncedToLatestSettings() async throws {
        var settings = RecordingSettings()
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control,
            settingsSendDelay: .milliseconds(10)
        )

        session.connectDirect(host: "127.0.0.1", portString: "49152")
        session.applySettingsIntent(.rotationDegrees(90))
        session.applySettingsIntent(.rotationDegrees(270))
        try await waitForRemoteSettingsCommand(in: control)

        let applySettingsCommands = control.commands.compactMap { command -> RemoteCameraSettings? in
            if case .applySettings(let settings) = command {
                return settings
            }
            return nil
        }
        XCTAssertEqual(applySettingsCommands.map(\.rotationDegrees), [270])
    }

    func testAutomaticRotationTelemetryUpdatesSavedRemoteRotation() async {
        let service = makeService(id: "Alice-iPhone._blitzrecorder-camera._tcp.local.", name: "Alice iPhone")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: service.id)
        settings.remoteCameraSettingsByServiceID[service.id] = RemoteCameraSettings(
            usesAutomaticRotation: true,
            rotationDegrees: 180
        )
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control
        )

        session.startDiscoveryIfNeeded()
        browser.publish(services: [service])
        await Task.yield()
        control.publish(.telemetry(makeTelemetry(rotationDegrees: 90)))
        await Task.yield()

        XCTAssertEqual(settings.remoteCameraSettingsByServiceID[service.id]?.rotationDegrees, 90)
    }

    func testFreshAutomaticRotationTelemetryCreatesSavedRemoteRotation() async {
        let service = makeService(id: "Alice-iPhone._blitzrecorder-camera._tcp.local.", name: "Alice iPhone")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: service.id)
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control
        )

        session.startDiscoveryIfNeeded()
        browser.publish(services: [service])
        await Task.yield()
        control.publish(.telemetry(makeTelemetry(rotationDegrees: 90)))
        await Task.yield()

        let savedSettings = settings.remoteCameraSettingsByServiceID[service.id]
        XCTAssertEqual(savedSettings?.rotationDegrees, 90)
        XCTAssertTrue(savedSettings?.usesAutomaticRotation ?? false)
    }

    func testManualRotationIgnoresAutomaticRotationTelemetry() async {
        let service = makeService(id: "Alice-iPhone._blitzrecorder-camera._tcp.local.", name: "Alice iPhone")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: service.id)
        settings.remoteCameraSettingsByServiceID[service.id] = RemoteCameraSettings(
            usesAutomaticRotation: false,
            rotationDegrees: 180
        )
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control
        )

        session.startDiscoveryIfNeeded()
        browser.publish(services: [service])
        await Task.yield()
        control.publish(.telemetry(makeTelemetry(rotationDegrees: 90)))
        await Task.yield()

        XCTAssertEqual(settings.remoteCameraSettingsByServiceID[service.id]?.rotationDegrees, 180)
    }

    func testRecordingRotationTelemetryDoesNotRewriteSavedRemoteRotation() async {
        let service = makeService(id: "Alice-iPhone._blitzrecorder-camera._tcp.local.", name: "Alice iPhone")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: service.id)
        settings.remoteCameraSettingsByServiceID[service.id] = RemoteCameraSettings(
            usesAutomaticRotation: true,
            rotationDegrees: 180
        )
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(
            settings: { settings },
            saveSettings: { settings = $0 },
            browser: browser,
            control: control
        )

        session.startDiscoveryIfNeeded()
        browser.publish(services: [service])
        await Task.yield()
        control.publish(.telemetry(makeTelemetry(phase: .recording, rotationDegrees: 90)))
        await Task.yield()

        XCTAssertEqual(settings.remoteCameraSettingsByServiceID[service.id]?.rotationDegrees, 180)
    }

    func testAutomaticRotationDoesNotHideLensMismatchDuringRestore() async {
        let phone = makeService(id: "alice", name: "Alice")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: phone.id)
        settings.remoteCameraSettingsByServiceID[phone.id] = .init(
            lens: .telephoto, usesAutomaticRotation: true, rotationDegrees: 180
        )
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(settings: { settings }, saveSettings: { settings = $0 }, browser: browser, control: control)
        session.startDiscoveryIfNeeded()
        defer { session.shutdown() }
        browser.publish(services: [phone])
        await Task.yield()
        control.isConnected = true
        control.publish(.capabilities(.init(
            deviceName: "Alice", supportedLenses: [.wide, .telephoto], supportedFormats: [], supportsTorch: false,
            supportsManualFocus: false, supportsFocusLock: false, supportsManualExposure: false,
            supportsExposureLock: false, supportsWhiteBalanceLock: false, supportsManualWhiteBalance: false,
            supportedStabilizationModes: [], minimumExposureBias: 0, maximumExposureBias: 0
        )))
        control.publish(.telemetry(makeTelemetry(rotationDegrees: 90)))
        guard case .applySettings(let desired) = control.commands.last else { return XCTFail("Missing lens restore") }
        XCTAssertEqual(desired.lens, .telephoto)
        XCTAssertEqual(desired.rotationDegrees, 90)
        XCTAssertEqual(session.sessionState.telemetry(for: phone.id)?.activeSettings.lens, .wide)
        control.isConnected = false
        control.onStateChanged?(.disconnected)
        XCTAssertEqual(session.deviceSummaries().first?.status, "Disconnected")
        XCTAssertFalse(session.deviceSummaries().first?.isReady ?? true)
    }

    func testLiveTelemetryWithoutUsableVideoRequestsEncoderRecovery() async {
        let phone = makeService(id: "alice", name: "Alice")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: phone.id)
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(settings: { settings }, saveSettings: { settings = $0 }, browser: browser, control: control)
        session.startDiscoveryIfNeeded()
        browser.publish(services: [phone])
        await Task.yield()
        control.isConnected = true
        control.publish(.paired(.init(deviceID: UUID(), deviceName: "Alice", publicKeyFingerprint: "key",
                                      supportsMonitorHeartbeat: true)))
        control.publish(.telemetry(makeTelemetry(phase: .recording, rotationDegrees: 90)))
        session.checkConnection(at: .now + .seconds(5))
        XCTAssertEqual(control.commands.last, .monitorHeartbeat(recovery: .resetEncoder))
        XCTAssertEqual(control.connections.count, 1)
        session.checkConnection(at: .now + .seconds(10))
        XCTAssertEqual(control.connections.count, 2)
        XCTAssertTrue(control.connections.last?.forceReconnect == true)
        session.shutdown()
    }

    func testTrustedPhoneThatNeverAnswersHelloRetriesPairing() async {
        let phone = makeService(id: "alice", name: "Alice")
        var settings = RecordingSettings()
        settings.selectedCameraID = RemoteCameraProviderID.make(for: phone.id)
        settings.trustedRemoteCameraServiceIDs.insert(phone.id)
        let browser = FakeRemoteIPhoneCameraBrowser()
        let control = FakeRemoteIPhoneCameraControl()
        let session = makeSession(settings: { settings }, saveSettings: { settings = $0 }, browser: browser, control: control)
        session.startDiscoveryIfNeeded()
        browser.publish(services: [phone])
        await Task.yield()
        session.checkConnection(at: .now + .seconds(4))
        XCTAssertEqual(control.connections.count, 1)
        session.checkConnection(at: .now + .seconds(13))
        XCTAssertEqual(control.connections.count, 2)
        session.shutdown()
    }

    private func waitForRemoteSettingsCommand(
        in control: FakeRemoteIPhoneCameraControl,
        timeout: Duration = .seconds(1)
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if control.commands.contains(where: {
                if case .applySettings = $0 { return true }
                return false
            }) {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeSession(
        settings: @escaping () -> RecordingSettings,
        saveSettings: @escaping (RecordingSettings) -> Void,
        browser: FakeRemoteIPhoneCameraBrowser,
        control: FakeRemoteIPhoneCameraControl,
        settingsSendDelay: Duration = .milliseconds(1)
    ) -> RemoteIPhoneCameraSession {
        RemoteIPhoneCameraSession(
            readSettings: settings,
            saveSettings: saveSettings,
            screenAspectRatio: { SceneLayout.defaultScreenAspectRatio },
            canAttemptPendingImports: { true },
            browser: browser,
            controlClient: control,
            reconnectDelay: .milliseconds(1),
            settingsSendDelay: settingsSendDelay
        )
    }

    private func makeService(id: String, name: String) -> DiscoveredBonjourService {
        DiscoveredBonjourService(
            id: id,
            name: name,
            endpointDescription: "_blitzrecorder-camera._tcp.local.",
            endpoint: .hostPort(host: "127.0.0.1", port: 9)
        )
    }

    private func makeTelemetry(
        phase: RemoteCameraRecordingPhase = .idle,
        rotationDegrees: Int
    ) -> RemoteCameraTelemetry {
        RemoteCameraTelemetry(
            phase: phase,
            elapsedSeconds: 0,
            batteryLevel: nil,
            thermalState: "Normal",
            storageFreeBytes: nil,
            activeSettings: RemoteCameraSettings(
                usesAutomaticRotation: true,
                rotationDegrees: rotationDegrees
            )
        )
    }
}

@MainActor
final class FakeRemoteIPhoneCameraBrowser: RemoteIPhoneCameraBrowsing {
    var onStateChanged: (@Sendable (BonjourServiceState) -> Void)?
    var onServicesChanged: (@Sendable ([DiscoveredBonjourService]) -> Void)?
    private(set) var didStart = false

    func start() {
        didStart = true
    }

    func publish(services: [DiscoveredBonjourService]) {
        onServicesChanged?(services)
    }
}

@MainActor
private final class FakeRemoteIPhoneCameraControl: RemoteIPhoneCameraControlling {
    struct Connection {
        var service: DiscoveredBonjourService
        var forceReconnect: Bool
    }

    var connectedServiceID: String?
    var isConnected = false
    var onMessage: ((String) -> Void)?
    var onStateChanged: ((RemoteCameraConnectionState) -> Void)?
    var onEvent: ((RemoteCameraEvent) -> Void)?
    private(set) var connections: [Connection] = []
    private(set) var commands: [RemoteCameraCommand] = []
    private(set) var pairingRequests: [(shortCode: String, challenge: RemoteCameraPairingChallenge)] = []

    func connect(to service: DiscoveredBonjourService, forceReconnect: Bool) {
        connectedServiceID = service.id
        connections.append(Connection(service: service, forceReconnect: forceReconnect))
    }

    func send(_ command: RemoteCameraCommand) {
        commands.append(command)
    }

    func publish(_ event: RemoteCameraEvent) {
        onEvent?(event)
    }

    func pair(shortCode: String, challenge: RemoteCameraPairingChallenge) {
        pairingRequests.append((shortCode, challenge))
    }

    func disconnect() {
        connectedServiceID = nil
        isConnected = false
    }
}
