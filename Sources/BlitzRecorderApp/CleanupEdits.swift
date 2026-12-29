import Foundation

extension SpeechLevels {
    /// The silence scan already measured the audio. Gaps between its windows count as quiet.
    init?(windows: [SilenceWindow]) {
        let step = 0.02
        guard let first = windows.first, let last = windows.last, first.start.isFinite, last.end.isFinite else {
            return nil
        }
        let count = Int(((last.end - first.start) / step).rounded())
        guard count > 0, count <= 4_000_000 else { return nil }
        var decibels = [Double](repeating: -120, count: count)
        for window in windows where window.start.isFinite && window.end.isFinite {
            let lower = max(0, Int(((window.start - first.start) / step).rounded()))
            let upper = min(count, Int(((window.end - first.start) / step).rounded()))
            guard lower < upper else { continue }
            for index in lower..<upper { decibels[index] = max(decibels[index], window.decibels) }
        }
        self.init(.init(start: first.start, step: step, decibels: decibels))
    }
}

/// Cuts made together, without the scraps they would leave behind.
enum CleanupEdits {
    struct Leftovers {
        let edits: TimelineEdits
        let levels: SpeechLevels
        let duration: Double
    }

    static func leftovers(_ request: Leftovers) -> [SpeechLevels.Span] {
        let overrides = request.edits.silenceOverrides.filter { $0.classification == .sound }
            .map { SpeechLevels.Span(start: $0.start, end: $0.end) }
        let restored = request.edits.cuts.filter { !$0.isEnabled }
            .map { SpeechLevels.Span(start: $0.start, end: $0.end) }
        return CutLeftovers.find(.init(
            cuts: request.edits.cuts, levels: request.levels, duration: request.duration, kept: overrides + restored
        ))
    }

    struct PauseRequest {
        let edits: TimelineEdits
        /// Nil while the audio is not read, or when several people talk.
        let levels: SpeechLevels?
        let duration: Double
    }

    /// The pauses with the breaths and clicks between them cut too, as one pause each.
    static func closingPauses(_ request: PauseRequest) -> [TimelineCut] {
        let cuts = request.edits.cuts
        guard let levels = request.levels else { return cuts }
        let scraps = leftovers(.init(edits: request.edits, levels: levels, duration: request.duration))
        guard !scraps.isEmpty else { return cuts }
        let isPause = { (cut: TimelineCut) in cut.kind == .silence && cut.source == .automatic && cut.isEnabled }
        let pieces = (cuts.filter(isPause) + scraps.map {
            TimelineCut(start: $0.start, end: $0.end, kind: .silence, source: .automatic)
        }).sorted { $0.start < $1.start }
        var closed: [TimelineCut] = []
        for piece in pieces {
            if let last = closed.last, piece.start <= last.end + 0.001 {
                closed[closed.count - 1].end = max(last.end, piece.end)
            } else {
                closed.append(piece)
            }
        }
        return (cuts.filter { !isPause($0) } + closed).sorted { $0.start < $1.start }
    }

    struct MistakeRequest {
        let mistakes: [Mistake]
        let edits: TimelineEdits
        /// Nil while the audio is not read.
        let levels: SpeechLevels?
        let duration: Double
    }

    /// Cuts the mistakes. Nil when that changes nothing or leaves nothing.
    static func removing(_ request: MistakeRequest) -> TimelineEdits? {
        cutting(.init(ranges: ranges(request), request: request))
    }

    /// Where each mistake is cut: over the mistake and the scraps next to it.
    static func ranges(_ request: MistakeRequest) -> [EditorTimeRange] {
        let ranges = request.mistakes.map { EditorTimeRange(start: $0.start, end: $0.end) }
        guard let levels = request.levels, let edits = cutting(.init(ranges: ranges, request: request)) else {
            return ranges
        }
        let scraps = leftovers(.init(edits: edits, levels: levels, duration: request.duration))
        return ranges.map { range in
            let before = scraps.first { abs($0.end - range.start) <= 0.002 }
            let after = scraps.first { abs($0.start - range.end) <= 0.002 }
            return .init(start: before?.start ?? range.start, end: after?.end ?? range.end)
        }
    }

    private struct Cutting {
        let ranges: [EditorTimeRange]
        let request: MistakeRequest
    }

    private static func cutting(_ cutting: Cutting) -> TimelineEdits? {
        EditorTimeRange.removingTogether(.init(
            ranges: cutting.ranges, kind: .manual, edits: cutting.request.edits, takeDuration: cutting.request.duration
        ))
    }
}
