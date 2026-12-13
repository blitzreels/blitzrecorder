import BlitzRecorderCore
import Foundation

final class DesktopPhone: @unchecked Sendable {
    static let shared = DesktopPhone()
    let queue = DispatchQueue(label: "blitzrecorder.phone.control", qos: .userInitiated)
    var generation = UUID()
    private var scanning = false
    private var devices: [PhoneEndpoint] = []
    private var identity: PhoneIdentity?
    private var challenge: RemoteCameraPairingChallenge?
    private var proofSent = false
    private var capabilities: RemoteCameraCapabilities?
    private var telemetry: RemoteCameraTelemetry?
    private var settings = RemoteCameraSettings()
    private var actions: [String] = []
    private var timestamp: UInt64 = 0
    private(set) var bound = false
    var endpoint: PhoneEndpoint?
    var socket: PhoneSocket?
    var trust: RemoteCameraPairingTrust?
    var monitor: PhoneMonitor?
    var pending: [PhoneRecording] = []
    var take: UUID?
    var recording: PhoneRecording?
    var transfer = PhoneTransfer()
    var phase = "disconnected"
    var message = ""

    var idle: Bool { take == nil && !bound && phase != "processing" }
    static let unavailable = DesktopError.invalid("Connect to your iPhone and wait for its camera to be ready.")

    func handle(_ request: Fields) throws -> Fields {
        try queue.sync {
            let action = request["action"] as? String ?? "state"
            switch action {
            case "state": break
            case "discover": discover()
            case "connect":
                guard idle else { throw DesktopError.invalid("Finish the current iPhone recording first.") }
                if let id = request["id"] as? String {
                    guard let chosen = devices.first(where: { $0.id == id }) else {
                        throw DesktopError.invalid("Search for nearby iPhones again.")
                    }
                    connect(chosen)
                } else {
                    connect(try PhoneEndpoint.direct(request))
                }
            case "disconnect":
                guard idle || phase == "transferring" else {
                    throw DesktopError.invalid("Finish the current iPhone recording first.")
                }
                reset()
            case "pair":
                let code = RemoteCameraPairingCode.normalized(request["code"] as? String ?? "")
                guard phase == "code", RemoteCameraPairingCode.isValid(code) else {
                    throw DesktopError.invalid("Enter the six digits on your iPhone.")
                }
                try pair(code)
            case "pause":
                guard bound, let paused = request["paused"] as? Bool else { throw Self.unavailable }
                try recording?.setPaused(paused)
            case "stop":
                guard bound, let take else { throw Self.unavailable }
                bound = false
                if phase == "error" {
                    fail(message)
                } else if recording?.manifest != nil {
                    try beginTransfer()
                } else if phase != "stopped" {
                    phase = "stopping"
                    try command(.stop(.init(takeID: take, hostStopTime: DispatchTime.now().uptimeNanoseconds)))
                }
            case "cancel":
                guard !bound && phase != "processing" else { throw Self.unavailable }
                if take != nil && phase != "transferring" { try? command(.cancel) }
                if phase == "transferring" || trust == nil {
                    reset()
                } else {
                    clearTake()
                    phase = "ready"
                }
            case "retry":
                guard idle, let id = request["id"] as? String,
                      let clip = pending.first(where: { $0.id.uuidString == id && $0.phone == trust?.deviceID }),
                      !DesktopLibrary.hasRecordingLock(clip.directory) else {
                    throw DesktopError.invalid("Reopen the iPhone camera after finishing this recording.")
                }
                try clip.validate()
                take = clip.id
                recording = clip
                do { try beginTransfer() }
                catch { clearTake(); throw error }
            default:
                guard trust != nil, socket != nil else { throw Self.unavailable }
                try control(request)
            }
            return try snapshot(request)
        }
    }

    private func snapshot(_ request: Fields) throws -> Fields {
        var reply: Fields = ["phase": phase, "error": message, "scanning": scanning, "paired": trust != nil,
                             "name": trust?.deviceName ?? challenge?.deviceName ?? endpoint?.name ?? "iPhone",
                             "devices": devices.map(\.summary), "pending": pending.map(\.summary),
                             "received": transfer.count, "expected": recording?.expected ?? 0, "bound": bound]
        if let endpoint { reply["endpoint"] = endpoint.summary }
        if let take { reply["takeID"] = take.uuidString }
        if let monitor { reply["monitor"] = monitor.state(after: request["sequence"] as? Int ?? -1) }
        if let capabilities { reply["capabilities"] = try DesktopBridge.object(capabilities) }
        if let telemetry { reply["telemetry"] = try DesktopBridge.object(telemetry) }
        if trust != nil { reply["settings"] = try DesktopBridge.object(settings) }
        if request["consume"] as? Bool == true {
            reply["actions"] = actions
            actions.removeAll()
        }
        return reply
    }

    private func control(_ request: Fields) throws {
        switch request["action"] as? String {
        case "settings":
            guard idle else { throw DesktopError.invalid("Change iPhone camera settings between recordings.") }
            let proposed: RemoteCameraSettings = try DesktopBridge.decode(request["settings"])
            let next = RemoteCameraSettingsResolver.normalized(
                proposed, capabilities: capabilities, preferredFrameRate: proposed.frameRate)
            try command(.applySettings(next))
            settings = next
        case "hud":
            let hud: RemoteCameraStudioHUD = try DesktopBridge.decode(request["hud"])
            guard (hud.teleprompterText?.utf8.count ?? 0) <= 65536 else {
                throw DesktopError.invalid("Use a shorter teleprompter script.")
            }
            try command(.updateStudioHUD(hud))
        case "prepare":
            guard idle, monitor?.state(after: -1)["ready"] as? Bool == true else { throw Self.unavailable }
            let id = UUID()
            try command(.prepare(.init(takeID: id, hostStartTime: DispatchTime.now().uptimeNanoseconds)))
            clearTake()
            take = id
            phase = "preparing"
            message = ""
        case "start":
            guard phase == "prepared", let take else { throw Self.unavailable }
            timestamp = DispatchTime.now().uptimeNanoseconds
            try command(.start(.init(takeID: take, hostStartTime: timestamp, hostTimelineStartTime: timestamp)))
            phase = "starting"
        case "bind":
            guard phase == "recording", let trust, !bound, let take, let monitor,
                  monitor.id == request["camera"] as? String, let path = request["directory"] as? String,
                  let angle = request["angle"] as? Int, let fps = request["fps"] as? Int,
                  let elapsed = request["elapsed"] as? Double, elapsed >= 0 else { throw Self.unavailable }
            let offset = Double(DispatchTime.now().uptimeNanoseconds - timestamp) / 1e9 - elapsed
            let clip = PhoneRecording(id: take, phone: trust.deviceID, name: trust.deviceName, angle: angle, fps: fps,
                                      directory: URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL,
                                      started: timestamp, sections: [.init(start: max(0, offset))])
            try clip.register()
            recording = clip
            bound = true
        default: throw DesktopError.invalid("Unknown iPhone camera command.")
        }
    }

    private func discover() {
        guard !scanning else { return }
        scanning = true
        DispatchQueue.global(qos: .utility).async { [self] in
            let nearby = PhoneDiscovery.nearby()
            queue.async { [self] in
                devices = nearby
                scanning = false
            }
        }
    }

    func clearTake() {
        transfer.close()
        transfer = PhoneTransfer()
        take = nil
        recording = nil
        bound = false
        actions.removeAll()
        if let trust { pending = PhoneRecording.pending(trust.deviceID) }
    }

    private func reset() {
        generation = UUID()
        socket?.interrupt()
        socket = nil
        endpoint = nil
        identity = nil
        challenge = nil
        proofSent = false
        trust = nil
        pending = []
        capabilities = nil
        telemetry = nil
        settings = RemoteCameraSettings()
        monitor?.close()
        monitor = nil
        clearTake()
        phase = "disconnected"
        message = ""
    }

    func fail(_ reason: String) {
        if phase == "processing" { return }
        if bound {
            socket?.interrupt()
            socket = nil
            trust = nil
        } else {
            reset()
        }
        phase = "error"
        message = reason
    }

    private func connect(_ address: PhoneEndpoint) {
        reset()
        phase = "connecting"
        endpoint = address
        let attempt = generation
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let key = try PhoneIdentity.load(PhoneIdentity.folder)
                let peer = try PhoneSocket(address)
                let active = try queue.sync {
                    guard attempt == generation else { return false }
                    identity = key
                    socket = peer
                    phase = "approval"
                    try peer.command(.hello(protocolVersion: RemoteCameraConstants.protocolVersion,
                                            macIdentity: key.identity, macName: ProcessInfo.processInfo.hostName))
                    return true
                }
                guard active else { return }
                var framer = PhoneFramer()
                var lastPacket = Date()
                while true {
                    if let data = try peer.read(.init(count: 65536, timeout: 1000)) {
                        lastPacket = Date()
                        for event in try framer.receive(data) {
                            try queue.sync {
                                if generation == attempt && socket === peer { try receive(event) }
                            }
                        }
                    } else if lastPacket.timeIntervalSinceNow < -90 {
                        throw DesktopError.invalid("No response from your iPhone. Check the connection.")
                    }
                }
            } catch {
                queue.async { [self] in
                    guard attempt == generation else { return }
                    if phase == "processing" {
                        socket = nil
                        trust = nil
                    } else if phase != "error" {
                        fail(error.localizedDescription)
                    }
                }
            }
        }
    }

    func command(_ value: RemoteCameraCommand) throws {
        guard let socket else { throw Self.unavailable }
        try socket.command(value)
    }

    private func pair(_ code: String) throws {
        guard let challenge, let identity, trust == nil else { throw Self.unavailable }
        try command(.pair(shortCode: code, macIdentity: identity.identity, proof: try identity.proof(challenge)))
        proofSent = true
        phase = "approval"
        message = ""
    }

    private func receive(_ event: RemoteCameraEvent) throws {
        switch event {
        case .pairingChallenge(let value):
            guard trust == nil, value.challengeNonce.count == 32 else { throw Self.unavailable }
            challenge = value
            proofSent = false
            if value.requiresShortCode { phase = "code" } else { try pair("") }
        case .paired(let accepted):
            guard trust == nil, let challenge, proofSent, accepted.deviceID == challenge.deviceID,
                  accepted.publicKeyFingerprint == identity?.identity.publicKeyFingerprint else {
                throw DesktopError.invalid("The iPhone pairing confirmation did not match this computer.")
            }
            monitor = try PhoneMonitor(executable: PhoneMonitor.decoder)
            trust = accepted
            pending = PhoneRecording.pending(accepted.deviceID)
            phase = "ready"
            message = ""
            try command(.requestCapabilities)
        case .failed(let id, let reason):
            if let id, id != take { return }
            if trust == nil && challenge?.requiresShortCode == true {
                phase = "code"
                message = reason
            } else if idle && trust != nil {
                message = reason
            } else {
                throw DesktopError.invalid(reason)
            }
        case .goingToSleep:
            throw DesktopError.invalid("Reopen BlitzRecorder Camera on your iPhone to resume.")
        default:
            guard trust != nil else { return }
            try receivePaired(event)
        }
    }

    private func receivePaired(_ event: RemoteCameraEvent) throws {
        switch event {
        case .capabilities(let value):
            capabilities = value
            settings = RemoteCameraSettingsResolver.normalized(
                telemetry?.activeSettings ?? settings, capabilities: value, preferredFrameRate: settings.frameRate)
        case .telemetry(let value):
            telemetry = value
            settings = value.activeSettings
        case .monitorVideoFrame(let frame): monitor?.submit(frame)
        case .monitorFrame(let jpeg, _, _): monitor?.publish(jpeg)
        case .studioAction(let action):
            if bound && actions.count < 8 { actions.append(action.rawValue) }
        case .prepared(let id, _):
            if id == take && phase == "preparing" { phase = "prepared" }
        case .started(let id, _):
            if id == take && phase == "starting" {
                timestamp += (DispatchTime.now().uptimeNanoseconds - timestamp) / 2
                phase = "recording"
            }
        case .stopped(let id, _, _, let reason):
            guard id == take, ["stopping", "recording"].contains(phase) else { return }
            message = reason ?? ""
            phase = "stopped"
        default: try receiveTransfer(event)
        }
    }
}
