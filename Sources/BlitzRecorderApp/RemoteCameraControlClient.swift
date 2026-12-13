import BlitzRecorderCore
import BlitzRecorderTransport
import CryptoKit
import Foundation
import Network
import OSLog
import Security
import SystemConfiguration

/// iPhone preview frames decoded but not yet shown. When the main thread falls more than half a second behind,
/// frames are skipped up to the next keyframe, so the preview stays current and decodes cleanly.
final class RemoteCameraPreviewBacklog: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = 0
    private var skipsUntilKeyFrame = false
    private static let limit = 12

    func admit(isKeyFrame: Bool) -> Bool {
        lock.withLock {
            if skipsUntilKeyFrame {
                guard isKeyFrame else { return false }
                skipsUntilKeyFrame = false
            }
            if waiting >= Self.limit, !isKeyFrame {
                skipsUntilKeyFrame = true
                return false
            }
            waiting += 1
            return true
        }
    }

    func handled() {
        lock.withLock { waiting = max(0, waiting - 1) }
    }
}

@MainActor
final class RemoteCameraControlClient {
    /// iPhone messages carry preview frames and file chunks as JSON; they are decoded here, in arrival order,
    /// instead of on the main thread.
    private nonisolated static let decodeQueue = DispatchQueue(
        label: "blitzrecorder.remote-camera-decode", qos: .userInteractive
    )
    private let previewBacklog = RemoteCameraPreviewBacklog()
    private var connection: JSONFrameConnection?
    private var connectTask: Task<Void, Never>?
    private var connectGeneration = 0
    private(set) var connectedServiceID: String?
    private(set) var capabilities: RemoteCameraCapabilities?
    private(set) var telemetry: RemoteCameraTelemetry?
    private(set) var isConnected = false
    private(set) var connectionAttemptCount = 0
    private let macCredential = RemoteCameraMacIdentityStore.load()
    private var activeService: DiscoveredBonjourService?
    private var pendingDeviceID: UUID?
    private var pairedDeviceID: UUID?
    private var usbDevice: USBMuxClient.Device?
    private var preferNetworkOnce = false
    #if DEBUG
    func simulateCableRemoval() {
        preferNetworkOnce = true
    }
    #endif
    var usbDeviceID: Int? { usbDevice?.deviceID }

    struct USBSelection {
        let devices: [USBMuxClient.Device]
        let knownDevice: String?
    }

    nonisolated static func usbDevice(for selection: USBSelection) -> USBMuxClient.Device? {
        if let known = selection.knownDevice {
            return selection.devices.first { usbFingerprint($0) == known }
        }
        return selection.devices.count == 1 ? selection.devices.first : nil
    }

    nonisolated static func usbFingerprint(_ device: USBMuxClient.Device) -> String? {
        guard let serial = device.serialNumber, !serial.isEmpty else { return nil }
        return SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func rejectOtherPhone() {
        let service = activeService
        let wasWired = usbDevice != nil
        cancel()
        report("That iPhone does not match the selected camera.")
        if let service, wasWired, !service.isUSBDiscovered {
            preferNetworkOnce = true
            connect(to: service, forceReconnect: true)
            return
        }
        onStateChanged?(.disconnected)
    }

    private func accepts(_ event: RemoteCameraEvent) -> Bool {
        guard let service = activeService else { return false }
        let defaults = UserDefaults.standard
        let key = "remoteCamera.pairedDevice." + service.id
        switch event {
        case .pairingChallenge(let challenge):
            let knownID = defaults.string(forKey: key)
            if let knownID, knownID != challenge.deviceID.uuidString {
                rejectOtherPhone()
                return false
            }
            if knownID == nil, usbDevice != nil, !service.isUSBDiscovered, challenge.deviceName != service.name {
                rejectOtherPhone()
                return false
            }
            pendingDeviceID = challenge.deviceID
        case .paired(let trust):
            guard pendingDeviceID == trust.deviceID,
                  trust.publicKeyFingerprint == macCredential.identity.publicKeyFingerprint else {
                rejectOtherPhone()
                return false
            }
            pairedDeviceID = trust.deviceID
            defaults.set(trust.deviceID.uuidString, forKey: key)
            if let usbDevice, let fingerprint = Self.usbFingerprint(usbDevice) {
                defaults.set(fingerprint, forKey: "remoteCamera.usbDevice." + service.id)
            }
        case .failed(let takeID, _):
            return takeID == nil || pairedDeviceID != nil
        default:
            return pairedDeviceID != nil
        }
        return true
    }

    /// The name the iPhone shows for this Mac, as set in System Settings > General > Sharing.
    private static let computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?

    /// Every connection change and iPhone message, so a dropped iPhone can be explained from the Mac's log:
    /// `log show --predicate 'subsystem == "dev.blitzreels.blitzrecorder" && category == "RemoteCamera"'`.
    private static let logger = Logger(subsystem: "dev.blitzreels.blitzrecorder", category: "RemoteCamera")

    var onChanged: (() -> Void)?
    var onMessage: ((String) -> Void)?
    var onStateChanged: ((RemoteCameraConnectionState) -> Void)?
    var onEvent: ((RemoteCameraEvent) -> Void)?

    func connect(to service: DiscoveredBonjourService, forceReconnect: Bool = false) {
        if !forceReconnect, connectedServiceID == service.id, (connection != nil || connectTask != nil) {
            return
        }

        let bypassUSB = preferNetworkOnce || (forceReconnect && connectedServiceID == service.id && usbDevice != nil)
        preferNetworkOnce = false
        cancel()
        activeService = service
        connectedServiceID = service.id
        capabilities = nil
        telemetry = nil
        isConnected = false
        connectGeneration += 1
        let generation = connectGeneration
        connectionAttemptCount += 1
        report("Connecting to \(service.name) Remote iPhone Camera...")
        onStateChanged?(.pairing)
        onChanged?()

        // Prefer a wired USB-C usbmuxd tunnel for Bonjour- and USB-discovered iPhones so live preview and
        // commands run with sub-millisecond wired latency instead of competing with Wi-Fi/AWDL.
        let shouldProbeUSB: Bool = {
            if service.isUSBDiscovered { return true }
            if case .service = service.endpoint { return !bypassUSB }
            return false
        }()
        if shouldProbeUSB {
            connectTask = Task { [weak self] in
                let known = UserDefaults.standard.string(forKey: "remoteCamera.usbDevice." + service.id)
                let (device, usbFD) = await Task.detached(priority: .userInitiated) {
                    let device = Self.usbDevice(for: .init(devices: USBMuxClient.attachedUSBDevices(), knownDevice: known))
                    let socket = device.flatMap {
                        USBMuxClient.connect(deviceID: $0.deviceID, port: RemoteCameraConstants.defaultControlPort, timeoutSeconds: 1)
                    }
                    return (device, socket)
                }.value
                await MainActor.run { [weak self] in
                    guard let self, self.connectGeneration == generation else {
                        if let usbFD { Darwin.close(usbFD) }
                        return
                    }
                    self.connectTask = nil
                    if let usbFD {
                        self.usbDevice = device
                        self.attachAndStart(JSONFrameConnection(usbFileDescriptor: usbFD), service: service)
                    } else if service.isUSBDiscovered {
                        self.isConnected = false
                        self.onStateChanged?(.disconnected)
                        self.onChanged?()
                    } else {
                        self.attachAndStart(JSONFrameConnection(endpoint: service.endpoint), service: service)
                    }
                }
            }
            return
        }

        if service.isUSBDiscovered {
            onStateChanged?(.disconnected)
            return
        }
        attachAndStart(JSONFrameConnection(endpoint: service.endpoint), service: service)
    }

    private func attachAndStart(_ connection: JSONFrameConnection, service: DiscoveredBonjourService) {
        connection.onStateChanged = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection, self.connection === connection else { return }
                self.handleState(state, service: service)
            }
        }
        let backlog = previewBacklog
        connection.onFrameReceived = { [weak self, weak connection] data in
            Self.decodeQueue.async {
                let decoded: Result<RemoteCameraEvent, Error>
                if data.first == JSONLineFramer.binaryMagic {
                    if let frame = RemoteCameraMonitorVideoFrameBinaryCodec.decode(data.dropFirst()) {
                        decoded = .success(.monitorVideoFrame(frame))
                    } else {
                        decoded = .failure(NSError(
                            domain: "BlitzRecorder.RemoteCamera",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "Malformed binary preview frame."]
                        ))
                    }
                } else {
                    decoded = Result { try JSONMessageCodec.decode(RemoteCameraEvent.self, from: data) }
                }
                var isPreviewFrame = false
                if case .success(.monitorVideoFrame(let frame)) = decoded {
                    guard backlog.admit(isKeyFrame: frame.isKeyFrame) else { return }
                    isPreviewFrame = true
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        defer { if isPreviewFrame { backlog.handled() } }
                        guard let self, let connection, self.connection === connection else { return }
                        self.handleDecoded(decoded)
                    }
                }
            }
        }
        connection.onFailed = { [weak self, weak connection] message in
            Task { @MainActor in
                guard let self, let connection, self.connection === connection else { return }
                self.preferNetworkOnce = connection.isUSBWired
                self.isConnected = false
                self.connection = nil
                self.onStateChanged?(.disconnected)
                self.report("Remote iPhone command channel failed: \(message)")
                self.onChanged?()
            }
        }
        self.connection = connection
        connection.start()
    }

    var remoteHost: NWEndpoint.Host? {
        connection?.remoteHost
    }

    func send(_ command: RemoteCameraCommand) {
        switch command {
        case .hello, .pair: break
        default: guard pairedDeviceID != nil else { return }
        }
        connection?.send(command) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.report("Remote iPhone command failed: \(error.localizedDescription)")
            }
        }
    }

    func pair(shortCode: String, challenge: RemoteCameraPairingChallenge) {
        do {
            let proof = try macCredential.proof(for: challenge)
            send(.pair(shortCode: shortCode, macIdentity: macCredential.identity, proof: proof))
        } catch {
            report("Remote iPhone pairing proof failed: \(error.localizedDescription)")
        }
    }

    func cancel() {
        connectGeneration += 1
        connectTask?.cancel()
        connectTask = nil
        connection?.cancel()
        connection = nil
        connectedServiceID = nil
        activeService = nil
        pendingDeviceID = nil
        pairedDeviceID = nil
        usbDevice = nil
        capabilities = nil
        telemetry = nil
        isConnected = false
        onChanged?()
    }

    func disconnect() {
        cancel()
    }

    private func report(_ message: String) {
        Self.logger.notice("\(message, privacy: .public)")
        onMessage?(message)
    }

    private func handleState(_ state: NWConnection.State, service: DiscoveredBonjourService) {
        if case .cancelled = state {
            Self.logger.notice("Connection to \(service.name, privacy: .public) closed")
        }
        switch state {
        case .ready:
            isConnected = true
            let via = connection?.isUSBWired == true ? " over USB-C" : ""
            report("Connected to \(service.name)\(via). If it asks, tap Connect on the iPhone.")
            onStateChanged?(.pairing)
            send(.hello(
                protocolVersion: RemoteCameraConstants.protocolVersion,
                macIdentity: macCredential.identity,
                macName: Self.computerName
            ))
        case .waiting(let error):
            isConnected = false
            onStateChanged?(.degraded)
            report("Remote iPhone connection waiting: \(error.localizedDescription)")
        case .failed(let error):
            isConnected = false
            connection = nil
            onStateChanged?(.disconnected)
            report("Remote iPhone connection failed: \(error.localizedDescription)")
        case .cancelled:
            preferNetworkOnce = connection?.isUSBWired == true
            isConnected = false
            connection = nil
            onStateChanged?(.disconnected)
        default:
            break
        }
        onChanged?()
    }

    private func handleDecoded(_ decoded: Result<RemoteCameraEvent, Error>) {
        switch decoded {
        case .success(let event):
            if accepts(event) { handle(event) }
        case .failure(let error):
            report("Invalid Remote iPhone event: \(error.localizedDescription)")
        }
    }

    private func handle(_ event: RemoteCameraEvent) {
        onEvent?(event)
        switch event {
        case .pairingChallenge:
            report("Enter the pairing code shown on the iPhone.")
        case .paired(let trust):
            onStateChanged?(.connected)
            report("Remote iPhone paired: \(trust.deviceName).")
        case .capabilities(let capabilities):
            self.capabilities = capabilities
            report("Remote iPhone ready: \(capabilities.deviceName).")
        case .telemetry(let telemetry):
            if let warning = telemetry.captureWarning, warning != self.telemetry?.captureWarning {
                Self.logger.warning("iPhone warning: \(warning, privacy: .public)")
            }
            self.telemetry = telemetry
        case .prepared:
            report("Remote iPhone prepared.")
        case .started:
            report("Remote iPhone recording started.")
        case .stopped:
            report("Remote iPhone recording stopped.")
        case .monitorFrame:
            break
        case .monitorVideoFrame:
            break
        case .transferReady(_, let fileName, let byteCount, _):
            let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
            report("Remote iPhone transfer ready: \(fileName) (\(size)).")
        case .transferChunk, .transferChannel:
            break
        case .transferComplete(_, let byteCount, _):
            let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
            report("Remote iPhone transfer complete (\(size)).")
        case .failed(_, let reason):
            report("Remote iPhone failed: \(reason)")
        case .goingToSleep:
            report("Remote iPhone is going to sleep.")
        case .studioAction:
            break
        }
        onChanged?()
    }
}

private struct RemoteCameraMacCredential {
    var identity: RemoteCameraMacIdentity
    private var privateKey: Curve25519.Signing.PrivateKey

    init(privateKey: Curve25519.Signing.PrivateKey) {
        self.privateKey = privateKey
        let publicKeyData = privateKey.publicKey.rawRepresentation
        identity = RemoteCameraMacIdentity(
            publicKeyData: publicKeyData,
            publicKeyFingerprint: Self.sha256HexDigest(for: publicKeyData)
        )
    }

    func proof(for challenge: RemoteCameraPairingChallenge) throws -> RemoteCameraPairingProof {
        let payload = RemoteCameraPairingProofPayload.data(
            protocolVersion: RemoteCameraConstants.protocolVersion,
            deviceID: challenge.deviceID,
            challengeNonce: challenge.challengeNonce,
            publicKeyFingerprint: identity.publicKeyFingerprint
        )
        return RemoteCameraPairingProof(
            challengeNonce: challenge.challengeNonce,
            signatureData: try privateKey.signature(for: payload)
        )
    }

    private static func sha256HexDigest(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

private enum RemoteCameraMacIdentityStore {
    private static let keychainService = "dev.blitzreels.blitzrecorder.remote-camera"
    private static let keychainAccount = "mac-signing-private-key"
    private static let defaultsFallbackKey = "remoteCamera.macSigningPrivateKey"

    static func load(defaults: UserDefaults = .standard) -> RemoteCameraMacCredential {
        let keychainData = usesKeychainStore ? loadPrivateKeyDataFromKeychain() : nil
        if let data = keychainData ?? defaults.data(forKey: defaultsFallbackKey),
           let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) {
            return RemoteCameraMacCredential(privateKey: privateKey)
        }

        let privateKey = Curve25519.Signing.PrivateKey()
        let rawRepresentation = privateKey.rawRepresentation
        if !usesKeychainStore || !savePrivateKeyDataToKeychain(rawRepresentation) {
            defaults.set(rawRepresentation, forKey: defaultsFallbackKey)
        }
        return RemoteCameraMacCredential(privateKey: privateKey)
    }

    private static var usesKeychainStore: Bool {
#if DEBUG
        ProcessInfo.processInfo.environment["BLITZRECORDER_DEV_USE_KEYCHAIN"] == "1"
#else
        true
#endif
    }

    private static func loadPrivateKeyDataFromKeychain() -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: keychainAccount,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else {
            return nil
        }
        return item as? Data
    }

    private static func savePrivateKeyDataToKeychain(_ data: Data) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: keychainService,
            kSecAttrAccount: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)

        var item = query
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
