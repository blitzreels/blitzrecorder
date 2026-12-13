import Foundation

public enum RemoteCameraPreviewRecovery: String, Codable, Equatable, Sendable {
    case resetEncoder
    case restartPreview
}

public struct RemoteCameraMonitorHealth {
    public struct Tick {
        public let now: ContinuousClock.Instant
        public let transferring: Bool
        public let takingVideo: Bool

        public init(now: ContinuousClock.Instant, transferring: Bool, takingVideo: Bool) {
            self.now = now
            self.transferring = transferring
            self.takingVideo = takingVideo
        }
    }

    private var nextRecovery: ContinuousClock.Instant
    private var didResetEncoder = false

    public init(now: ContinuousClock.Instant) {
        nextRecovery = now + .seconds(4)
    }

    public mutating func receivedFrame(at now: ContinuousClock.Instant) {
        nextRecovery = now + .seconds(4)
        didResetEncoder = false
    }

    public mutating func recovery(_ tick: Tick) -> RemoteCameraPreviewRecovery? {
        if tick.transferring {
            receivedFrame(at: tick.now)
            return nil
        }
        guard tick.now >= nextRecovery else { return nil }
        if !didResetEncoder || tick.takingVideo {
            didResetEncoder = true
            nextRecovery = tick.now + .seconds(6)
            return .resetEncoder
        }
        nextRecovery = tick.now + .seconds(30)
        return .restartPreview
    }
}

public struct RemoteCameraMacHeartbeat {
    private var lastContact: ContinuousClock.Instant?

    public init() {}

    public mutating func receive(at now: ContinuousClock.Instant) {
        lastContact = now
    }

    public func expired(at now: ContinuousClock.Instant) -> Bool {
        guard let lastContact else { return false }
        return now - lastContact >= .seconds(12)
    }
}
