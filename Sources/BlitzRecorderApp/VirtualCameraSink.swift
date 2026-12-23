import CoreMedia
import CoreMediaIO
import Foundation
import os

private let virtualCameraLog = Logger(subsystem: "dev.blitzreels.blitzrecorder", category: "virtual-camera")

/// Writes program frames into BlitzRecorder Camera's sink stream, the way OBS feeds its virtual camera.
/// Not thread safe: `LiveProgramOutput` calls it from its render queue only.
final class VirtualCameraSink {
    enum State: Equatable {
        case searching
        case connected
    }

    private let deviceUID: String
    private var deviceID: CMIOObjectID?
    private var streamID: CMIOStreamID?
    private var queue: CMSimpleQueue?
    private var lastSearch = -Double.infinity
    private static let searchInterval = 2.0
    private(set) var state = State.searching

    init(deviceID: UUID) {
        deviceUID = deviceID.uuidString
    }

    convenience init(identity: VirtualCameraIdentity) {
        self.init(deviceID: identity.deviceID)
    }

    /// Sends one frame. Returns false while the camera is not installed or not approved yet.
    @discardableResult
    func send(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let queue = connectedQueue() else { return false }
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return true }
        let status = CMSimpleQueueEnqueue(queue, element: Unmanaged.passRetained(sampleBuffer).toOpaque())
        if status != noErr {
            Unmanaged.passUnretained(sampleBuffer).release()
        }
        return status == noErr
    }

    func disconnect() {
        if let deviceID, let streamID {
            CMIODeviceStopStream(deviceID, streamID)
        }
        deviceID = nil
        streamID = nil
        queue = nil
        state = .searching
    }

    private func connectedQueue() -> CMSimpleQueue? {
        if let queue, let deviceID, Self.deviceIsAlive(deviceID) { return queue }
        if queue != nil { disconnect() }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastSearch >= Self.searchInterval else { return nil }
        lastSearch = now
        guard let device = Self.devices().first(where: { Self.uid(of: $0) == deviceUID }),
              let stream = Self.sinkStream(of: device) else { return nil }
        var unmanagedQueue: Unmanaged<CMSimpleQueue>?
        let copyStatus = CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &unmanagedQueue)
        guard copyStatus == noErr, let queue = unmanagedQueue?.takeRetainedValue() else {
            virtualCameraLog.error("sink queue unavailable status=\(copyStatus)")
            CaptureLog.noteOnce("Virtual camera: its frame queue is unavailable (status \(copyStatus))")
            return nil
        }
        let startStatus = CMIODeviceStartStream(device, stream)
        guard startStatus == noErr else {
            virtualCameraLog.error("sink start failed status=\(startStatus)")
            CaptureLog.noteOnce("Virtual camera: it could not start (status \(startStatus))")
            return nil
        }
        deviceID = device
        streamID = stream
        self.queue = queue
        state = .connected
        virtualCameraLog.notice("connected to \(self.deviceUID, privacy: .public) stream=\(stream)")
        return queue
    }

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func objectIDs(_ request: (object: CMIOObjectID, selector: Int)) -> [CMIOObjectID] {
        var address = address(request.selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(request.object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(request.object, &address, 0, nil, size, &used, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func devices() -> [CMIOObjectID] {
        objectIDs((CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices))
    }

    private static func deviceIsAlive(_ device: CMIOObjectID) -> Bool {
        devices().contains(device)
    }

    private static func uid(of device: CMIOObjectID) -> String? {
        var address = address(kCMIODevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var used: UInt32 = 0
        let status = withUnsafeMutablePointer(to: &uid) { pointer in
            CMIOObjectGetPropertyData(device, &address, 0, nil,
                                      UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, pointer)
        }
        guard status == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    /// The sink is the stream that plays out (direction 0); the camera picture other apps read is the input.
    private static func sinkStream(of device: CMIOObjectID) -> CMIOStreamID? {
        let streams = objectIDs((device, kCMIODevicePropertyStreams))
        let sink = streams.first { direction(of: $0) == 0 }
        virtualCameraLog.notice("streams=\(streams.map { "\($0):\(direction(of: $0))" }.joined(separator: ","), privacy: .public)")
        return sink ?? (streams.count > 1 ? streams.last : nil)
    }

    private static func direction(of stream: CMIOStreamID) -> UInt32 {
        var address = address(kCMIOStreamPropertyDirection)
        var direction: UInt32 = 0
        var used: UInt32 = 0
        CMIOObjectGetPropertyData(stream, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &direction)
        return direction
    }
}
