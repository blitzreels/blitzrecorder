import Foundation

/// Watches the disk a take is written to, so a long recording warns while there is still time to act and closes
/// its files properly instead of losing the end when the disk fills.
struct RecordingDiskSpace {
    /// Room kept free to close the tracks and rebuild the audio once a take stops.
    static let stopReserveBytes: Int64 = 512 * 1024 * 1024
    /// Below this no take starts: it would stop itself within a couple of minutes.
    static let minimumToStartBytes: Int64 = 1024 * 1024 * 1024
    /// Below this Settings and a running take say so, whatever the measured speed.
    static let lowBytes: Int64 = 3 * 1024 * 1024 * 1024
    static let warningMinutes = 10.0
    static let urgentMinutes = 3.0
    /// Long enough to even out the bursts video is written in.
    static let measuredSeconds = 60.0

    struct Sample: Equatable {
        let time: TimeInterval
        let availableBytes: Int64
    }

    enum Status: Equatable {
        case enough
        /// `minutes` is nil until the writing speed is known.
        case low(minutes: Double?)
        case urgent(minutes: Double)
        case full

        var notice: Notice? {
            switch self {
            case .enough, .full: nil
            case .low(let minutes): Notice(isUrgent: false, text: Copy.low(minutes))
            case .urgent(let minutes): Notice(isUrgent: true, text: Copy.low(minutes))
            }
        }
    }

    /// What the recording controls say while the disk is running out.
    struct Notice: Equatable {
        /// Shown even over hidden controls, and cannot be dismissed.
        let isUrgent: Bool
        let text: String
    }

    private var samples: [Sample] = []

    mutating func add(_ sample: Sample) -> Status {
        samples.append(sample)
        while samples.count > 2, sample.time - samples[1].time >= Self.measuredSeconds { samples.removeFirst() }
        guard sample.availableBytes > Self.stopReserveBytes else { return .full }
        let minutes = minutesLeft
        if let minutes, minutes <= Self.urgentMinutes { return .urgent(minutes: minutes) }
        if let minutes, minutes <= Self.warningMinutes { return .low(minutes: minutes) }
        return sample.availableBytes < Self.lowBytes ? .low(minutes: minutes) : .enough
    }

    /// Minutes until the reserve is reached at the speed the disk is filling, whatever is filling it.
    private var minutesLeft: Double? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= Self.measuredSeconds / 2 else {
            return nil
        }
        let bytesPerSecond = Double(first.availableBytes - last.availableBytes) / (last.time - first.time)
        guard bytesPerSecond > 0 else { return nil }
        return Double(last.availableBytes - Self.stopReserveBytes) / bytesPerSecond / 60
    }

    /// Bytes free on the disk holding `url`, or nil when the disk does not say.
    static func availableBytes(at url: URL) throws -> Int64? {
        let values = try URL(fileURLWithPath: url.path)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path)
        return TakeFileStore.availableCapacityForRecording(
            importantUsageCapacity: values.volumeAvailableCapacityForImportantUsage,
            fallbackCapacity: values.volumeAvailableCapacity.map(Int64.init),
            fileSystemCapacity: (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        )
    }

    enum Copy {
        static func low(_ minutes: Double?) -> String {
            guard let minutes, minutes <= warningMinutes else { return "The recording disk is almost full." }
            let whole = max(1, Int(minutes.rounded(.down)))
            return "The recording disk is almost full: about \(whole) minute\(whole == 1 ? "" : "s") left."
        }

        static let stopped = "The recording stopped because the disk is full. Everything recorded until then is saved."
    }
}

/// Checks the disk for as long as a take records.
@MainActor
final class RecordingDiskSpaceMonitor {
    static let checkSeconds = 5.0

    struct Request {
        let directory: URL
        let onStatus: @MainActor (RecordingDiskSpace.Status) -> Void
    }

    private var task: Task<Void, Never>?

    func start(_ request: Request) {
        stop()
        task = Task {
            var space = RecordingDiskSpace()
            while !Task.isCancelled {
                let directory = request.directory
                // Asking a sleeping or network disk can take a while, so never on the main thread.
                let available = await Task.detached(priority: .utility) {
                    try? RecordingDiskSpace.availableBytes(at: directory)
                }.value
                guard !Task.isCancelled else { return }
                if let available {
                    request.onStatus(space.add(.init(time: ProcessInfo.processInfo.systemUptime, availableBytes: available)))
                }
                try? await Task.sleep(for: .seconds(Self.checkSeconds))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
