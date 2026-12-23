import AVFoundation
import Foundation

/// After a take, compares every track's length with the time actually recorded: wall clock from the take's start
/// to its stop, minus the pauses, minus the time before the track's first sample. A track that lost or gained time
/// shows here even when its own timestamps look regular.
enum TakeLengthCheck {
    static let toleratedSeconds = 0.25

    struct Track {
        let url: URL
        let mediaType: AVMediaType
        let expectedSeconds: Double
    }

    struct Request {
        let recordedSeconds: Double
        let pausedSeconds: Double
        let tracks: [Track]
    }

    static func run(_ request: Request) async {
        var parts: [String] = []
        var mismatched: [String] = []
        for track in request.tracks {
            let name = track.url.lastPathComponent
            guard let seconds = await MediaFileDuration.playable(.init(url: track.url, mediaType: track.mediaType)) else {
                parts.append("\(name) unreadable")
                mismatched.append(name)
                continue
            }
            let measurement = Measurement(seconds: seconds, expectedSeconds: track.expectedSeconds)
            let difference = measurement.difference
            record(.init(url: track.url, measurement: measurement))
            parts.append(String(format: "%@ %.2f s (%+.2f)", name, seconds, difference))
            if abs(difference) > toleratedSeconds { mismatched.append(name) }
        }
        guard !parts.isEmpty else { return }
        CaptureLog.note(String(
            format: "Take length check: %.2f s recorded (%.2f s paused); ", request.recordedSeconds, request.pausedSeconds
        ) + parts.joined(separator: ", ")
            + (mismatched.isEmpty ? "; all tracks match" : "; off by more than 0.25 s: " + mismatched.joined(separator: ", ")))
    }

    /// Measures again every track whose file was replaced after its last check, such as an iPhone clip sent a
    /// second time, so the report describes the file the recording has now. A track reported as off is always
    /// measured again: other events can reach the journal after the file was replaced.
    static func recheckReplacedTracks(in takeDirectory: URL) async {
        await TakeSyncJournal.flush()
        guard let checkedAt = modificationDate(takeDirectory.appendingPathComponent(TakeSyncJournal.fileName)) else { return }
        let lengths = TakeSyncJournal.events(in: takeDirectory).filter { $0.kind == .trackLength }
        for (name, last) in Dictionary(lengths.map { ($0.track, $0) }, uniquingKeysWith: { $1 }) {
            let url = takeDirectory.appendingPathComponent(name)
            guard let previous = Measurement(last), let changedAt = modificationDate(url),
                  changedAt > checkedAt || abs(previous.difference) > toleratedSeconds,
                  let seconds = await MediaFileDuration.playable(.init(
                      url: url, mediaType: url.pathExtension == "mov" ? .video : .audio
                  )), abs(seconds - previous.seconds) > 0.01 else { continue }
            let measurement = Measurement(seconds: seconds, expectedSeconds: previous.expectedSeconds)
            record(.init(url: url, measurement: measurement))
            CaptureLog.note("\(name) was replaced after its length check; now \(measurement.detail)")
        }
        await TakeSyncJournal.flush()
    }

    private struct Measurement {
        let seconds: Double
        let expectedSeconds: Double

        var difference: Double { seconds - expectedSeconds }
        var detail: String { String(format: "%.2f s of %.2f s", seconds, expectedSeconds) }

        init(seconds: Double, expectedSeconds: Double) {
            self.seconds = seconds
            self.expectedSeconds = expectedSeconds
        }

        /// Reads back what `detail` wrote in the journal.
        init?(_ event: TakeSyncJournal.Event) {
            let numbers = (event.detail ?? "").split(separator: " ").compactMap { Double($0) }
            guard numbers.count == 2 else { return nil }
            self.init(seconds: numbers[0], expectedSeconds: numbers[1])
        }
    }

    private struct Record {
        let url: URL
        let measurement: Measurement
    }

    private static func record(_ record: Record) {
        TakeSyncJournal.record(.init(
            trackURL: record.url, kind: .trackLength, at: nil,
            seconds: record.measurement.difference, detail: record.measurement.detail
        ))
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
