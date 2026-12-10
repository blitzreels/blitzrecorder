import BlitzRecorderDomain
import Foundation

/// Cross-platform silence detector operating on decibel RMS loudness frames (50ms default step).
/// Shared between Windows Studio and macOS, honoring transcript speech-protected ranges.
public enum PortableSilenceDetector: Sendable {
    public static func detect(
        rmsDb: [Double],
        frameDuration: Double,
        settings rawSettings: SilenceRemovalSettings = .standard,
        protectedRanges: [RecordingTranscript.SpeechRange] = []
    ) -> [TimelineCut] {
        guard !rmsDb.isEmpty, frameDuration > 0 else { return [] }
        let settings = rawSettings.sanitized
        let effectiveThreshold: Double
        if settings.automaticThreshold {
            let sorted = rmsDb.filter(\.isFinite).sorted()
            if sorted.isEmpty {
                effectiveThreshold = settings.threshold
            } else {
                let floorIdx = min(sorted.count - 1, max(0, Int(Double(sorted.count) * 0.15)))
                let speechIdx = min(sorted.count - 1, max(0, Int(Double(sorted.count) * 0.85)))
                let noiseFloor = sorted[floorIdx]
                let speechPeak = sorted[speechIdx]
                let adaptive = noiseFloor + max(6.0, (speechPeak - noiseFloor) * 0.25)
                effectiveThreshold = min(-18.0, max(-62.0, adaptive))
            }
        } else {
            effectiveThreshold = settings.threshold
        }

        // Identify raw silent runs.
        var silentRuns: [(start: Double, end: Double)] = []
        var runStart: Int? = nil
        for (idx, db) in rmsDb.enumerated() {
            let isSilent = !db.isFinite || db < effectiveThreshold
            if isSilent {
                if runStart == nil { runStart = idx }
            } else if let s = runStart {
                silentRuns.append((Double(s) * frameDuration, Double(idx) * frameDuration))
                runStart = nil
            }
        }
        if let s = runStart {
            silentRuns.append((Double(s) * frameDuration, Double(rmsDb.count) * frameDuration))
        }

        // Apply padding and subtract speech-protected ranges.
        var cuts: [TimelineCut] = []
        for run in silentRuns {
            let paddedStart = run.start + settings.paddingBefore
            let paddedEnd = run.end - settings.paddingAfter
            guard paddedEnd - paddedStart >= settings.minimumDuration else { continue }

            var pieces: [(Double, Double)] = [(paddedStart, paddedEnd)]
            for speech in protectedRanges where speech.endTime > speech.startTime {
                pieces = pieces.flatMap { piece -> [(Double, Double)] in
                    let (ps, pe) = piece
                    if speech.endTime <= ps || speech.startTime >= pe { return [piece] }
                    var out: [(Double, Double)] = []
                    if speech.startTime > ps { out.append((ps, speech.startTime)) }
                    if speech.endTime < pe { out.append((speech.endTime, pe)) }
                    return out
                }
            }
            for (s, e) in pieces where e - s >= settings.minimumDuration {
                cuts.append(TimelineCut(start: s, end: e, kind: .silence, source: .automatic, isEnabled: true))
            }
        }
        return cuts.sorted { $0.start < $1.start }
    }
}
