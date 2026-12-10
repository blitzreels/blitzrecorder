import BlitzRecorderDomain
import Foundation

public enum CaptionStyle: String, Codable, CaseIterable, Sendable {
    case outline
    case background

    public var title: String { self == .outline ? "Outline" : "Dark background" }
}

public enum CaptionSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large

    public var title: String { rawValue.capitalized }
    public var fraction: Double {
        switch self {
        case .small: 0.04
        case .medium: 0.05
        case .large: 0.065
        }
    }
}

public enum CaptionPosition: String, Codable, CaseIterable, Sendable {
    case bottom, top
    public var title: String { rawValue.capitalized }
}

public struct CaptionCue: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var start: Double
    public var end: Double
    public var text: String
    public var words: [TranscriptWord]

    public init(id: UUID = UUID(), start: Double, end: Double, text: String, words: [TranscriptWord] = []) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.words = words
    }
}

public struct CaptionTrack: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var style: CaptionStyle
    public var size: CaptionSize
    public var position: CaptionPosition
    public var shadow: Bool
    /// Normalized caption bounding box stored in a platform-independent `DomainRect`.
    /// Encodes/decodes identically to macOS `CGRect` JSON (`[[x, y], [width, height]]`) and also accepts object form.
    public var portableFrame: DomainRect?
    public var cues: [CaptionCue]

    public static let empty = CaptionTrack()

    public init(
        isEnabled: Bool = false,
        style: CaptionStyle = .outline,
        size: CaptionSize = .medium,
        position: CaptionPosition = .bottom,
        shadow: Bool = true,
        portableFrame: DomainRect? = nil,
        cues: [CaptionCue] = []
    ) {
        self.isEnabled = isEnabled
        self.style = style
        self.size = size
        self.position = position
        self.shadow = shadow
        self.portableFrame = portableFrame
        self.cues = cues
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, style, size, position, shadow, frame, cues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.style = try c.decodeIfPresent(CaptionStyle.self, forKey: .style) ?? .outline
        self.size = try c.decodeIfPresent(CaptionSize.self, forKey: .size) ?? .medium
        self.position = try c.decodeIfPresent(CaptionPosition.self, forKey: .position) ?? .bottom
        self.shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? true
        self.cues = try c.decodeIfPresent([CaptionCue].self, forKey: .cues) ?? []
        if let rect = try? c.decodeIfPresent(DomainRect.self, forKey: .frame) {
            self.portableFrame = rect
        } else if let pairs = try? c.decodeIfPresent([[Double]].self, forKey: .frame),
                  pairs.count == 2, pairs[0].count == 2, pairs[1].count == 2 {
            self.portableFrame = DomainRect(
                x: pairs[0][0],
                y: pairs[0][1],
                width: pairs[1][0],
                height: pairs[1][1]
            )
        } else {
            self.portableFrame = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(style, forKey: .style)
        try c.encode(size, forKey: .size)
        try c.encode(position, forKey: .position)
        try c.encode(shadow, forKey: .shadow)
        if let rect = portableFrame {
            try c.encode([[rect.x, rect.y], [rect.width, rect.height]], forKey: .frame)
        }
        try c.encode(cues, forKey: .cues)
    }
}

public enum CaptionGenerator {
    public static func cues(_ transcript: RecordingTranscript) -> [CaptionCue] {
        let words = (transcript.words ?? []).filter {
            $0.startTime.isFinite && $0.endTime.isFinite && $0.endTime > max(0, $0.startTime)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted { $0.startTime < $1.startTime }
        if !words.isEmpty { return group(words) }
        return transcript.segments.sorted { $0.startTime < $1.startTime }.flatMap { segment in
            guard segment.startTime.isFinite, segment.endTime.isFinite,
                  segment.endTime > max(0, segment.startTime) else { return [CaptionCue]() }
            let parts = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
            let count = parts.reduce(0) { $0 + $1.count + 1 }
            guard count > 0 else { return [] }
            let start = max(0, segment.startTime)
            let duration = segment.endTime - start
            var offset = 0
            let approximated = parts.map { text in
                let wordStart = start + duration * Double(offset) / Double(count)
                offset += text.count + 1
                return TranscriptWord(
                    text: text,
                    startTime: wordStart,
                    endTime: start + duration * Double(offset) / Double(count),
                    confidence: segment.confidence,
                    speakerID: segment.speakerID
                )
            }
            return group(approximated)
        }
    }

    public static func text(_ words: [TranscriptWord]) -> String {
        words.reduce("") { result, word in
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !result.isEmpty else { return text }
            let attached = text.first.map { ".,!?;:…，。！？、".contains($0) } ?? false
            return result + (attached ? "" : " ") + text
        }
    }

    private static func group(_ words: [TranscriptWord]) -> [CaptionCue] {
        var result: [CaptionCue] = []
        var pending: [TranscriptWord] = []
        func flush() {
            guard let first = pending.first, let end = pending.map(\.endTime).max() else { return }
            result.append(.init(
                id: UUID(),
                start: max(0, first.startTime),
                end: end,
                text: text(pending),
                words: pending
            ))
            pending = []
        }
        for word in words {
            if let first = pending.first, let last = pending.last,
               word.startTime - last.endTime > 0.55 || word.endTime - first.startTime > 4
                || text(pending + [word]).count > 42 || pending.count >= 8
                || (last.speakerID != nil && word.speakerID != nil && last.speakerID != word.speakerID) {
                flush()
            }
            pending.append(word)
            if word.text.last.map({ ".!?…。！？".contains($0) }) == true { flush() }
        }
        flush()
        return result
    }
}

public struct CaptionTimeline: Equatable, Sendable {
    public struct Request: Sendable {
        public let track: CaptionTrack
        public let cuts: [TimelineCut]

        public init(track: CaptionTrack, cuts: [TimelineCut]) {
            self.track = track
            self.cuts = cuts
        }
    }

    public let cues: [CaptionCue]
    public static let empty = CaptionTimeline(.init(track: .empty, cuts: []))

    public init(_ request: Request) {
        guard request.track.isEnabled else { cues = []; return }
        let source = request.track.cues.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > max(0, $0.start)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted { $0.start < $1.start }
        let map = TimelineTimeMap(takeDuration: .init(seconds: source.map(\.end).max() ?? 0), cuts: request.cuts)
        var result: [CaptionCue] = []
        var firstRange = 0
        for cue in source {
            while firstRange < map.keptRanges.count, map.keptRanges[firstRange].takeEnd.seconds <= cue.start {
                firstRange += 1
            }
            for range in map.keptRanges.dropFirst(firstRange) {
                if range.takeStart.seconds >= cue.end { break }
                let start = max(cue.start, range.takeStart.seconds)
                let end = min(cue.end, range.takeEnd.seconds)
                let words = cue.words.filter { $0.endTime > start && $0.startTime < end }
                let text = cue.words.isEmpty ? cue.text : CaptionGenerator.text(words)
                guard end > start, !text.isEmpty else { continue }
                result.append(.init(id: cue.id, start: start, end: end, text: text, words: []))
            }
        }
        cues = Self.resolvingOverlaps(result)
    }

    private static func resolvingOverlaps(_ source: [CaptionCue]) -> [CaptionCue] {
        let sorted = source.sorted { $0.start < $1.start }
        let boundaries = Array(Set(sorted.flatMap { [$0.start, $0.end] })).sorted()
        var active: [Int] = []
        var next = 0
        var result: [CaptionCue] = []
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            while next < sorted.count, sorted[next].start <= start {
                active.append(next)
                next += 1
            }
            while let index = active.last, sorted[index].end <= start { active.removeLast() }
            guard let index = active.last else { continue }
            let cue = sorted[index]
            if let last = result.last, last.id == cue.id, last.text == cue.text, last.end == start {
                result[result.count - 1].end = end
            } else {
                result.append(.init(id: cue.id, start: start, end: end, text: cue.text, words: []))
            }
        }
        return result
    }

    public func cue(at time: Double) -> CaptionCue? {
        guard time.isFinite else { return nil }
        var lower = 0
        var upper = cues.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if cues[middle].start <= time { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0, time < cues[lower - 1].end else { return nil }
        return cues[lower - 1]
    }
}

public enum CaptionTextEditing {
    public struct Request: Sendable {
        public let track: CaptionTrack
        public let id: UUID
        public let text: String

        public init(track: CaptionTrack, id: UUID, text: String) {
            self.track = track
            self.id = id
            self.text = text
        }
    }

    public static func applying(_ request: Request) -> CaptionTrack? {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let index = request.track.cues.firstIndex(where: { $0.id == request.id }),
              request.track.cues[index].text != text else { return nil }
        var track = request.track
        track.cues[index].text = text
        track.cues[index].words = []
        return track
    }
}

/// Formats edited captions (honoring non-destructive timeline cuts) as SubRip (`.srt`) or WebVTT (`.vtt`).
public enum CaptionSubtitleExporter {
    public static func srt(track: CaptionTrack, cuts: [TimelineCut], takeDuration: Double) -> String {
        let cues = editedOutputCues(track: track, cuts: cuts, takeDuration: takeDuration)
        return cues.enumerated().map { idx, cue in
            "\(idx + 1)\n\(formatSRT(cue.start)) --> \(formatSRT(cue.end))\n\(cue.text)"
        }.joined(separator: "\n\n") + (cues.isEmpty ? "" : "\n")
    }

    public static func vtt(track: CaptionTrack, cuts: [TimelineCut], takeDuration: Double) -> String {
        let cues = editedOutputCues(track: track, cuts: cuts, takeDuration: takeDuration)
        let body = cues.map { cue in
            "\(formatVTT(cue.start)) --> \(formatVTT(cue.end))\n\(cue.text)"
        }.joined(separator: "\n\n")
        return "WEBVTT\n\n" + body + (body.isEmpty ? "" : "\n")
    }

    public static func editedOutputCues(
        track: CaptionTrack,
        cuts: [TimelineCut],
        takeDuration: Double
    ) -> [CaptionCue] {
        var enabledTrack = track
        enabledTrack.isEnabled = true
        let activeCues = CaptionTimeline(.init(track: enabledTrack, cuts: cuts)).cues
        let maxEnd = max(takeDuration, activeCues.map(\.end).max() ?? 0)
        let map = TimelineTimeMap(takeDuration: MediaTime(seconds: max(0, maxEnd)), cuts: cuts)
        var mapped: [CaptionCue] = []
        for cue in activeCues {
            for range in map.keptRanges {
                let rs = range.takeStart.seconds
                let re = range.takeEnd.seconds
                if cue.end <= rs || cue.start >= re { continue }
                let clippedStart = max(cue.start, rs)
                let clippedEnd = min(cue.end, re)
                guard clippedEnd > clippedStart else { continue }
                let outStart = range.outputStart.seconds + (clippedStart - rs)
                let outEnd = range.outputStart.seconds + (clippedEnd - rs)
                mapped.append(CaptionCue(id: cue.id, start: outStart, end: outEnd, text: cue.text, words: []))
            }
        }
        return mapped.sorted { $0.start < $1.start }
    }

    private static func formatSRT(_ seconds: Double) -> String {
        let msTotal = max(0, Int((seconds * 1000.0).rounded()))
        let hours = msTotal / 3_600_000
        let mins = (msTotal % 3_600_000) / 60_000
        let secs = (msTotal % 60_000) / 1000
        let ms = msTotal % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, mins, secs, ms)
    }

    private static func formatVTT(_ seconds: Double) -> String {
        formatSRT(seconds).replacingOccurrences(of: ",", with: ".")
    }
}
