import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation
import os

let cameraLog = Logger(subsystem: "dev.blitzreels.blitzrecorder.camera-extension", category: "camera")

/// Identity of one virtual camera device published by the extension.
struct CameraDeviceConfiguration {
    let deviceName: String
    let deviceID: UUID
    let sourceStreamID: UUID
    let sinkStreamID: UUID
    let frameSizes: [CMVideoDimensions]
}

/// Identity of the camera devices, read from the extension's Info.plist. BlitzRecorder reads the same keys from the
/// copy it embeds, so both sides find each other without sharing code.
struct CameraExtensionConfiguration {
    let devices: [CameraDeviceConfiguration]

    static func fromBundle() -> CameraExtensionConfiguration {
        let info = Bundle.main.infoDictionary ?? [:]
        func identifier(_ key: String) -> UUID {
            guard let text = info[key] as? String, let identifier = UUID(uuidString: text) else {
                fatalError("BlitzRecorder Camera is missing \(key) in its Info.plist")
            }
            return identifier
        }
        func optionalIdentifier(_ key: String) -> UUID? {
            (info[key] as? String).flatMap(UUID.init(uuidString:))
        }

        let verticalIDs: (device: UUID, source: UUID, sink: UUID)? = {
            guard let device = optionalIdentifier("BlitzRecorderVerticalCameraDeviceID"),
                  let source = optionalIdentifier("BlitzRecorderVerticalCameraSourceStreamID"),
                  let sink = optionalIdentifier("BlitzRecorderVerticalCameraSinkStreamID") else { return nil }
            return (device, source, sink)
        }()

        let primary = CameraDeviceConfiguration(
            deviceName: info["BlitzRecorderCameraName"] as? String
                ?? (verticalIDs == nil ? "BlitzRecorder Camera" : "BlitzRecorder Camera (16:9)"),
            deviceID: identifier("BlitzRecorderCameraDeviceID"),
            sourceStreamID: identifier("BlitzRecorderCameraSourceStreamID"),
            sinkStreamID: identifier("BlitzRecorderCameraSinkStreamID"),
            frameSizes: verticalIDs == nil ? CameraFrameSize.all : [CameraFrameSize.horizontal]
        )

        var devices = [primary]
        if let verticalIDs {
            devices.append(CameraDeviceConfiguration(
                deviceName: info["BlitzRecorderVerticalCameraName"] as? String ?? "BlitzRecorder Camera (9:16)",
                deviceID: verticalIDs.device,
                sourceStreamID: verticalIDs.source,
                sinkStreamID: verticalIDs.sink,
                frameSizes: [CameraFrameSize.vertical]
            ))
        }
        return CameraExtensionConfiguration(devices: devices)
    }
}

final class CameraProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private let configuration: CameraExtensionConfiguration
    private var deviceSources: [UUID: CameraDeviceSource] = [:]
    private var expiry: DispatchSourceTimer?
    private var pulseName: String { "dev.blitzreels.camera.\(configuration.devices[0].deviceID).live" }

    init(configuration: CameraExtensionConfiguration) {
        self.configuration = configuration
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: nil)
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(center, observer, { _, observer, _, _, _ in
            guard let observer else { return }
            Unmanaged<CameraProviderSource>.fromOpaque(observer).takeUnretainedValue().publish()
        }, pulseName as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, observer, { _, observer, _, _, _ in
            guard let observer else { return }
            Unmanaged<CameraProviderSource>.fromOpaque(observer).takeUnretainedValue().withdraw()
        }, (pulseName + ".stop") as CFString, nil, .deliverImmediately)
    }

    deinit {
        expiry?.cancel()
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque()
        )
    }

    private func publish() {
        for item in configuration.devices where deviceSources[item.deviceID] == nil {
            let source = CameraDeviceSource(configuration: item)
            do {
                try provider.addDevice(source.device)
                deviceSources[item.deviceID] = source
            } catch {
                cameraLog.error("Could not publish camera: \(error.localizedDescription)")
            }
        }
        if expiry == nil {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.setEventHandler { [weak self] in self?.withdraw() }
            expiry = timer
            timer.resume()
        }
        expiry?.schedule(deadline: .now() + .seconds(4))
    }

    private func withdraw() {
        for (id, source) in deviceSources {
            do {
                try provider.removeDevice(source.device)
                deviceSources[id] = nil
            } catch {
                cameraLog.error("Could not remove camera: \(error.localizedDescription)")
            }
        }
        if deviceSources.isEmpty {
            expiry?.cancel()
            expiry = nil
        } else {
            expiry?.schedule(deadline: .now() + .seconds(1))
        }
    }

    func connect(to client: CMIOExtensionClient) throws {}

    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> {
        [.providerManufacturer, .providerName]
    }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws
        -> CMIOExtensionProviderProperties {
        let providerProperties = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { providerProperties.manufacturer = "BlitzReels" }
        if properties.contains(.providerName) { providerProperties.name = "BlitzRecorder" }
        return providerProperties
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}

/// One camera with two streams: the picture other apps read, and a sink BlitzRecorder writes its program into.
final class CameraDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var sourceStream: CameraStreamSource!
    private var sinkStream: CameraStreamSource!
    private let deviceName: String
    private let frameSizes: [CMVideoDimensions]
    private let queue: DispatchQueue
    private let program = ProgramFrames()
    private var outputTimer: DispatchSourceTimer?
    private var sinkTimer: DispatchSourceTimer?
    private var sinkClient: CMIOExtensionClient?
    private var isConsuming = false
    private var formatDescriptions: [CMVideoDimensions: CMVideoFormatDescription] = [:]

    init(configuration: CameraDeviceConfiguration) {
        deviceName = configuration.deviceName
        frameSizes = configuration.frameSizes
        queue = DispatchQueue(
            label: "dev.blitzreels.blitzrecorder.camera-extension.frames.\(configuration.deviceID.uuidString)",
            qos: .userInteractive
        )
        super.init()
        device = CMIOExtensionDevice(
            localizedName: configuration.deviceName,
            deviceID: configuration.deviceID,
            legacyDeviceID: nil,
            source: self
        )
        let formats = frameSizes.compactMap { size -> CMIOExtensionStreamFormat? in
            var description: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                codecType: kCVPixelFormatType_32BGRA,
                width: size.width,
                height: size.height,
                extensions: nil,
                formatDescriptionOut: &description
            )
            guard let description else { return nil }
            formatDescriptions[size] = description
            return CMIOExtensionStreamFormat(
                formatDescription: description,
                maxFrameDuration: CameraFrameSize.frameDuration,
                minFrameDuration: CameraFrameSize.frameDuration,
                validFrameDurations: nil
            )
        }
        sourceStream = CameraStreamSource(.init(
            name: "\(configuration.deviceName) Output",
            streamID: configuration.sourceStreamID,
            direction: .source,
            formats: formats,
            device: self
        ))
        sinkStream = CameraStreamSource(.init(
            name: "\(configuration.deviceName) Program",
            streamID: configuration.sinkStreamID,
            direction: .sink,
            formats: formats,
            device: self
        ))
        do {
            try device.addStream(sourceStream.stream)
            try device.addStream(sinkStream.stream)
        } catch {
            fatalError("BlitzRecorder Camera could not add its streams: \(error.localizedDescription)")
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.deviceTransportType, .deviceModel]
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let deviceProperties = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            deviceProperties.transportType = CameraFrameSize.virtualTransportType
        }
        if properties.contains(.deviceModel) {
            deviceProperties.model = deviceName
        }
        return deviceProperties
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    func streamStarted(_ stream: CameraStreamSource, client: CMIOExtensionClient?) {
        queue.async { [self] in
            if stream === sourceStream {
                startOutput()
            } else if let client {
                startSink(client)
            }
        }
    }

    func streamStopped(_ stream: CameraStreamSource) {
        queue.async { [self] in
            if stream === sourceStream {
                outputTimer?.cancel()
                outputTimer = nil
            } else {
                sinkTimer?.cancel()
                sinkTimer = nil
                sinkClient = nil
                program.clear()
            }
        }
    }

    private func startOutput() {
        guard outputTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: CameraFrameSize.frameDuration.seconds, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.sendFrame() }
        outputTimer = timer
        timer.resume()
    }

    private func sendFrame() {
        let size = frameSizes[min(sourceStream.activeFormatIndex, frameSizes.count - 1)]
        guard let description = formatDescriptions[size],
              let pixelBuffer = program.frame(size: size) else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(
            duration: CameraFrameSize.frameDuration,
            presentationTimeStamp: now,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: description,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard let sampleBuffer else { return }
        sourceStream.stream.send(
            sampleBuffer,
            discontinuity: [],
            hostTimeInNanoseconds: UInt64(max(0, now.seconds) * Double(NSEC_PER_SEC))
        )
    }

    private func startSink(_ client: CMIOExtensionClient) {
        sinkClient = client
        guard sinkTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.consumeProgramFrame() }
        sinkTimer = timer
        timer.resume()
    }

    private func consumeProgramFrame() {
        guard let sinkClient, !isConsuming else { return }
        isConsuming = true
        sinkStream.stream.consumeSampleBuffer(from: sinkClient) { [weak self] sampleBuffer, sequenceNumber, _, _, _ in
            guard let self else { return }
            self.queue.async {
                self.isConsuming = false
                guard let sampleBuffer, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                self.program.receive(pixelBuffer)
                let hostTime = CMClockGetTime(CMClockGetHostTimeClock()).seconds
                self.sinkStream.stream.notifyScheduledOutputChanged(CMIOExtensionScheduledOutput(
                    sequenceNumber: sequenceNumber,
                    hostTimeInNanoseconds: UInt64(max(0, hostTime) * Double(NSEC_PER_SEC))
                ))
            }
        }
    }
}

final class CameraStreamSource: NSObject, CMIOExtensionStreamSource {
    struct Request {
        let name: String
        let streamID: UUID
        let direction: CMIOExtensionStream.Direction
        let formats: [CMIOExtensionStreamFormat]
        let device: CameraDeviceSource
    }

    private(set) var stream: CMIOExtensionStream!
    let formats: [CMIOExtensionStreamFormat]
    private weak var device: CameraDeviceSource?
    private let direction: CMIOExtensionStream.Direction
    private let lock = NSLock()
    private var activeIndex = 0
    private var client: CMIOExtensionClient?

    init(_ request: Request) {
        formats = request.formats
        device = request.device
        direction = request.direction
        super.init()
        stream = CMIOExtensionStream(
            localizedName: request.name,
            streamID: request.streamID,
            direction: request.direction,
            clockType: .hostTime,
            source: self
        )
    }

    var activeFormatIndex: Int {
        lock.withLock { activeIndex }
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        var properties: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
        if direction == .sink {
            properties.formUnion([
                .streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup,
                .streamSinkBufferUnderrunCount, .streamSinkEndOfData
            ])
        }
        return properties
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let streamProperties = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { streamProperties.activeFormatIndex = activeFormatIndex }
        if properties.contains(.streamFrameDuration) { streamProperties.frameDuration = CameraFrameSize.frameDuration }
        if properties.contains(.streamSinkBufferQueueSize) { streamProperties.sinkBufferQueueSize = 2 }
        if properties.contains(.streamSinkBuffersRequiredForStartup) { streamProperties.sinkBuffersRequiredForStartup = 1 }
        if properties.contains(.streamSinkBufferUnderrunCount) { streamProperties.sinkBufferUnderrunCount = 0 }
        if properties.contains(.streamSinkEndOfData) { streamProperties.sinkEndOfData = 0 }
        return streamProperties
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        guard let index = streamProperties.activeFormatIndex, formats.indices.contains(index) else { return }
        lock.withLock { activeIndex = index }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        lock.withLock { self.client = client }
        return true
    }

    func startStream() throws {
        device?.streamStarted(self, client: lock.withLock { client })
    }

    func stopStream() throws {
        device?.streamStopped(self)
    }
}

enum CameraFrameSize {
    static let vertical = CMVideoDimensions(width: 1080, height: 1920)
    static let horizontal = CMVideoDimensions(width: 1920, height: 1080)
    static let all = [vertical, horizontal]
    static let frameDuration = CMTime(value: 1, timescale: 30)
    /// `kIOAudioDeviceTransportTypeVirtual` ('virt'), the transport type virtual cameras report.
    static let virtualTransportType = 0x7669_7274
}

extension CMVideoDimensions: @retroactive Hashable {
    public static func == (lhs: CMVideoDimensions, rhs: CMVideoDimensions) -> Bool {
        lhs.width == rhs.width && lhs.height == rhs.height
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(width)
        hasher.combine(height)
    }
}
