import BlitzRecorderDomain
import Foundation

/// Finds the scraps between two cuts that hold no voice: a breath, a click, a lip smack, the clipped end of a word.
/// Left in, each one is a flash of picture and a blip of sound.
public enum CutLeftovers {
    public struct Request: Sendable {
        public let cuts: [TimelineCut]
        public let levels: SpeechLevels
        public let duration: Double
        /// Stretches the user asked to keep, whatever they sound like.
        public let kept: [SpeechLevels.Span]

        public init(cuts: [TimelineCut], levels: SpeechLevels, duration: Double, kept: [SpeechLevels.Span]) {
            self.cuts = cuts
            self.levels = levels
            self.duration = duration
            self.kept = kept
        }
    }

    private static let longest = 0.6

    public static func find(_ request: Request) -> [SpeechLevels.Span] {
        let cuts = request.cuts
            .filter { $0.isEnabled && $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        guard !cuts.isEmpty else { return [] }
        var found: [SpeechLevels.Span] = []
        var cursor = 0.0
        func check(_ span: SpeechLevels.Span) {
            guard span.duration > 0.001, span.duration <= longest, !request.levels.hasVoice(span),
                  !request.kept.contains(where: { $0.start < span.end && $0.end > span.start }) else { return }
            found.append(span)
        }
        for cut in cuts {
            if cut.start > cursor { check(.init(start: cursor, end: cut.start)) }
            cursor = max(cursor, cut.end)
        }
        if cursor < request.duration { check(.init(start: cursor, end: request.duration)) }
        return found
    }
}
