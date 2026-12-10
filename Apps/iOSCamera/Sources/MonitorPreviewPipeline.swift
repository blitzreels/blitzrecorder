import BlitzRecorderCore
import Foundation

@MainActor
final class MonitorPreviewPipeline {
    typealias EventSender = @MainActor (RemoteCameraEvent, @escaping @Sendable (Error?) -> Void) -> Bool
    typealias Clock = @MainActor () -> Date

    private struct FrameSample {
        var recordedAt: Date
        var wasDropped: Bool
    }

    private static let healthWindowSeconds: TimeInterval = 5
    private static let sendTimeoutSeconds: TimeInterval = 1
    private static let maxInFlightSends = 2

    private var recentFrameSamples: [FrameSample] = []
    private var inFlightSendIDs: Set<UInt64> = []
    private var nextSendID: UInt64 = 0
    private var lastFrameSentAt: Date?
    private var isTransferActive = false
    private var lastCanPublish = true
    private let now: Clock

    var onHealthChanged: ((RemoteCameraPreviewHealth) -> Void)?
    var onPublishAvailabilityChanged: ((Bool) -> Void)?
    var onVideoFrameDropped: (() -> Void)?

    init(now: @escaping Clock = Date.init) {
        self.now = now
    }

    var health: RemoteCameraPreviewHealth {
        makeHealth(at: now())
    }

    func refreshHealth() {
        let now = now()
        pruneRecentFrameSamples(now: now)
        onHealthChanged?(makeHealth(at: now))
    }

    private func makeHealth(at now: Date) -> RemoteCameraPreviewHealth {
        let recentSamples = recentFrameSamples(in: now)
        return RemoteCameraPreviewHealth(
            framesSent: Int64(recentSamples.filter { !$0.wasDropped }.count),
            framesDropped: Int64(recentSamples.filter(\.wasDropped).count),
            lastFrameAgeSeconds: lastFrameSentAt.map { now.timeIntervalSince($0) },
            isTransferActive: isTransferActive
        )
    }

    func setTransferActive(_ active: Bool) {
        guard isTransferActive != active else { return }
        isTransferActive = active
        recentFrameSamples.removeAll()
        if active {
            lastFrameSentAt = nil
        }
        publishAvailabilityIfNeeded()
        refreshHealth()
    }

    /// Clears stale timestamps and in-flight slots across disconnects/reconnects so a fresh connection
    /// never starts throttled to minimal quality or blocked by an old connection's send timeout.
    func reset() {
        recentFrameSamples.removeAll()
        inFlightSendIDs.removeAll()
        lastFrameSentAt = nil
        publishAvailabilityIfNeeded()
        onHealthChanged?(makeHealth(at: now()))
    }

    func sendJPEGFrame(
        data: Data,
        width: Int,
        height: Int,
        using send: EventSender
    ) {
        publish(
            .monitorFrame(jpegData: data, width: width, height: height),
            isVideoFrame: false,
            using: send
        )
    }

    func sendVideoFrame(
        _ frame: RemoteCameraMonitorVideoFrame,
        using send: EventSender
    ) {
        publish(.monitorVideoFrame(frame), isVideoFrame: true, using: send)
    }

    func recordCaptureDroppedFrame() {
        recordFrameDropped()
    }

    /// Live view keeps running while a clip transfers; the capture side drops to its lightest profile meanwhile.
    /// Pipelining up to `maxInFlightSends` frames keeps TCP saturated instead of stop-and-wait stalling per frame,
    /// and dropping an H.264 frame immediately asks the encoder for an IDR keyframe so the Mac decoder never stalls.
    private func publish(_ event: RemoteCameraEvent, isVideoFrame: Bool, using send: EventSender) {
        guard inFlightSendIDs.count < Self.maxInFlightSends else {
            recordFrameDropped()
            if isVideoFrame { onVideoFrameDropped?() }
            return
        }

        nextSendID &+= 1
        let sendID = nextSendID
        inFlightSendIDs.insert(sendID)
        publishAvailabilityIfNeeded()
        guard send(event, { [weak self] error in
            Task { @MainActor in
                self?.finishSend(id: sendID, didSend: error == nil, isVideoFrame: isVideoFrame)
            }
        }) else {
            finishSend(id: sendID, didSend: false, isVideoFrame: isVideoFrame)
            return
        }

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.sendTimeoutSeconds))
            self?.finishSend(id: sendID, didSend: false, isVideoFrame: isVideoFrame)
        }
    }

    private func finishSend(id: UInt64, didSend: Bool, isVideoFrame: Bool) {
        guard inFlightSendIDs.remove(id) != nil else { return }
        publishAvailabilityIfNeeded()
        if didSend {
            recordFrameSent()
        } else {
            recordFrameDropped()
            if isVideoFrame { onVideoFrameDropped?() }
        }
    }

    private func recordFrameSent() {
        let now = now()
        lastFrameSentAt = now
        appendFrameSample(wasDropped: false, recordedAt: now)
        onHealthChanged?(makeHealth(at: now))
    }

    private func recordFrameDropped() {
        let now = now()
        appendFrameSample(wasDropped: true, recordedAt: now)
        onHealthChanged?(makeHealth(at: now))
    }

    private func appendFrameSample(wasDropped: Bool, recordedAt: Date) {
        recentFrameSamples.append(FrameSample(recordedAt: recordedAt, wasDropped: wasDropped))
        pruneRecentFrameSamples(now: recordedAt)
    }

    private func recentFrameSamples(in now: Date) -> [FrameSample] {
        let cutoff = now.addingTimeInterval(-Self.healthWindowSeconds)
        return recentFrameSamples.filter { $0.recordedAt >= cutoff }
    }

    private func pruneRecentFrameSamples(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.healthWindowSeconds)
        recentFrameSamples.removeAll { $0.recordedAt < cutoff }
    }

    private func publishAvailabilityIfNeeded() {
        let canPublish = inFlightSendIDs.count < Self.maxInFlightSends
        guard canPublish != lastCanPublish else { return }
        lastCanPublish = canPublish
        onPublishAvailabilityChanged?(canPublish)
    }
}
