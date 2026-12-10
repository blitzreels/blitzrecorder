import Foundation

public struct RecordingTranscript: Codable, Equatable, Identifiable, Sendable {
    public struct Speaker: Codable, Equatable, Identifiable, Sendable {
        public static let unassignedID = "unassigned"
        public let id: String
        public var name: String
        public var context: String
        public var voice: SpeakerVoice? = nil
        public var identitySuggestion: SpeakerIdentitySuggestion? = nil
        public var savedVoiceID: UUID? = nil

        public init(
            id: String,
            name: String,
            context: String,
            voice: SpeakerVoice? = nil,
            identitySuggestion: SpeakerIdentitySuggestion? = nil,
            savedVoiceID: UUID? = nil
        ) {
            self.id = id
            self.name = name
            self.context = context
            self.voice = voice
            self.identitySuggestion = identitySuggestion
            self.savedVoiceID = savedVoiceID
        }

        public var displayName: String {
            if id == Self.unassignedID { return "Unassigned speaker" }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? id : trimmed
        }
    }

    public struct Segment: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let speakerID: String
        public let startTime: TimeInterval
        public let endTime: TimeInterval
        public let text: String
        public let confidence: Float

        public init(
            id: UUID,
            speakerID: String,
            startTime: TimeInterval,
            endTime: TimeInterval,
            text: String,
            confidence: Float
        ) {
            self.id = id
            self.speakerID = speakerID
            self.startTime = startTime
            self.endTime = endTime
            self.text = text
            self.confidence = confidence
        }
    }

    public let version: Int
    public let id: UUID
    public let mediaPath: String
    public let generatedAt: Date
    public let duration: TimeInterval
    public let confidence: Float
    public let text: String
    public let suggestedTitle: String?
    public var speakers: [Speaker]
    public let segments: [Segment]
    public var words: [TranscriptWord]? = nil
    public var speechRanges: [SpeechRange]? = nil
    public var quality: TranscriptionQuality? = nil

    public init(
        version: Int,
        id: UUID,
        mediaPath: String,
        generatedAt: Date,
        duration: TimeInterval,
        confidence: Float,
        text: String,
        suggestedTitle: String?,
        speakers: [Speaker],
        segments: [Segment],
        words: [TranscriptWord]? = nil,
        speechRanges: [SpeechRange]? = nil,
        quality: TranscriptionQuality? = nil
    ) {
        self.version = version
        self.id = id
        self.mediaPath = mediaPath
        self.generatedAt = generatedAt
        self.duration = duration
        self.confidence = confidence
        self.text = text
        self.suggestedTitle = suggestedTitle
        self.speakers = speakers
        self.segments = segments
        self.words = words
        self.speechRanges = speechRanges
        self.quality = quality
    }

    public struct SpeechRange: Codable, Equatable, Sendable {
        public let startTime: Double
        public let endTime: Double

        public init(startTime: Double, endTime: Double) {
            self.startTime = startTime
            self.endTime = endTime
        }
    }

    public var wordCount: Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    public var silenceProtectedRanges: [SpeechRange] {
        let spoken: [SpeechRange]
        if let words, !words.isEmpty {
            spoken = words.map { .init(startTime: $0.startTime, endTime: $0.endTime) }
        } else {
            spoken = segments.map { .init(startTime: $0.startTime, endTime: $0.endTime) }
        }
        return spoken + (speechRanges ?? [])
    }

    public var segmentCount: Int {
        segments.count
    }

    public var speakerCount: Int {
        speakers.count
    }

    public var wordsPerMinute: Int {
        guard duration > 0 else { return 0 }
        return Int((Double(wordCount) / (duration / 60)).rounded())
    }

    public func speakerName(for id: String) -> String {
        if id == Speaker.unassignedID { return "Unassigned speaker" }
        return speakers.first(where: { $0.id == id })?.displayName ?? id
    }

    public func wordCount(for speakerID: String) -> Int {
        segments
            .filter { $0.speakerID == speakerID }
            .reduce(into: 0) { count, segment in
                count += segment.text.split(whereSeparator: \.isWhitespace).count
            }
    }

    public func speakingDuration(for speakerID: String) -> TimeInterval {
        segments
            .filter { $0.speakerID == speakerID }
            .reduce(into: 0) { duration, segment in
                duration += max(0, segment.endTime - segment.startTime)
            }
    }

    public func mergingSpeaker(
        _ request: TranscriptSpeakerMergeRequest
    ) -> RecordingTranscript {
        guard request.sourceSpeakerID != request.targetSpeakerID,
              speakers.contains(where: { $0.id == request.sourceSpeakerID }),
              speakers.contains(where: { $0.id == request.targetSpeakerID }) else {
            return self
        }

        let relabeledSegments = segments.map { segment in
            guard segment.speakerID == request.sourceSpeakerID else {
                return segment
            }
            return Segment(
                id: segment.id,
                speakerID: request.targetSpeakerID,
                startTime: segment.startTime,
                endTime: segment.endTime,
                text: segment.text,
                confidence: segment.confidence
            )
        }

        return RecordingTranscript(
            version: version,
            id: id,
            mediaPath: mediaPath,
            generatedAt: generatedAt,
            duration: duration,
            confidence: confidence,
            text: text,
            suggestedTitle: suggestedTitle,
            speakers: speakers.filter { $0.id != request.sourceSpeakerID },
            segments: TranscriptSegmentBuilder.coalesced(relabeledSegments),
            words: words?.map { original in
                var word = original
                if word.speakerID == request.sourceSpeakerID { word.speakerID = request.targetSpeakerID }
                return word
            },
            speechRanges: speechRanges,
            quality: quality
        )
    }

    public var formattedText: String {
        let body = segments.isEmpty ? text : segments.map { segment in
            let timestamp = Self.timestamp(segment.startTime)
            return "[\(timestamp)] \(speakerName(for: segment.speakerID)): \(segment.text)"
        }
        .joined(separator: "\n\n")
        return [reviewNotes, body].compactMap { $0 }.joined(separator: "\n\n")
    }

    public var markdownText: String {
        markdownText(title: defaultMarkdownTitle)
    }

    public func markdownText(title rawTitle: String) -> String {
        let resolvedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = Self.markdownEscaped(
            resolvedTitle.isEmpty ? defaultMarkdownTitle : resolvedTitle
        )
        var sections = ["# \(title)"]
        if let reviewNotes { sections.append("## Review\n\n\(reviewNotes)") }

        let contextualSpeakers = speakers.filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !$0.context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !contextualSpeakers.isEmpty {
            let speakerLines = contextualSpeakers.map { speaker in
                let name = Self.markdownEscaped(speaker.displayName)
                let context = speaker.context.trimmingCharacters(in: .whitespacesAndNewlines)
                return context.isEmpty
                    ? "- **\(name)**"
                    : "- **\(name)** — \(context)"
            }
            sections.append("## Speakers\n\n\(speakerLines.joined(separator: "\n"))")
        }

        let transcriptBody: String
        if segments.isEmpty {
            transcriptBody = text
        } else {
            transcriptBody = segments.map { segment in
                let timestamp = Self.timestamp(segment.startTime)
                let speaker = Self.markdownEscaped(speakerName(for: segment.speakerID))
                return "**[\(timestamp)] \(speaker):** \(segment.text)"
            }
            .joined(separator: "\n\n")
        }
        sections.append("## Transcript\n\n\(transcriptBody)")
        return sections.joined(separator: "\n\n")
    }

    private var reviewNotes: String? {
        guard let quality, quality.needsReview else { return nil }
        let moments = quality.issues.sorted { $0.startTime < $1.startTime }.map {
            "[\(Self.timestamp($0.startTime))] \($0.label)"
        }
        return (["Transcript needs review: \(moments.count) moments"] + moments).joined(separator: "\n")
    }

    private var defaultMarkdownTitle: String {
        let rawTitle = suggestedTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawTitle, !rawTitle.isEmpty {
            return rawTitle
        }
        let mediaURL = URL(fileURLWithPath: mediaPath)
        if mediaURL.pathExtension == "blitzrecorder" {
            return "Recording transcript"
        }
        let mediaTitle = mediaURL.deletingPathExtension().lastPathComponent
        return mediaTitle.isEmpty ? "Transcript" : mediaTitle
    }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(seconds.rounded(.down)))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let remainingSeconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }

    private static func markdownEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }
}

public struct TranscriptSpeakerRenameRequest: Sendable {
    public let speakerID: String
    public let name: String
    public var voiceMemory: VoiceMemoryAction = .unchanged
    public var profileID: UUID? = nil

    public init(
        speakerID: String,
        name: String,
        voiceMemory: VoiceMemoryAction = .unchanged,
        profileID: UUID? = nil
    ) {
        self.speakerID = speakerID
        self.name = name
        self.voiceMemory = voiceMemory
        self.profileID = profileID
    }

    public enum VoiceMemoryAction: Sendable {
        case unchanged
        case remember
        case forget
    }
}

public extension RecordingTranscript {
    func renamingSpeaker(_ request: TranscriptSpeakerRenameRequest) -> RecordingTranscript {
        guard speakers.contains(where: { $0.id == request.speakerID }) else { return self }
        var transcript = self
        transcript.speakers = speakers.map { speaker in
            guard speaker.id == request.speakerID else { return speaker }
            var renamed = speaker
            renamed.name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
            renamed.identitySuggestion = nil
            return renamed
        }
        return transcript
    }
}

public struct TranscriptSpeakerMergeRequest: Sendable {
    public let sourceSpeakerID: String
    public let targetSpeakerID: String

    public init(sourceSpeakerID: String, targetSpeakerID: String) {
        self.sourceSpeakerID = sourceSpeakerID
        self.targetSpeakerID = targetSpeakerID
    }
}

public struct TranscriptWord: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Hashable, Sendable {
        case microphone
        case systemAudio
        case mixed
    }

    public let text: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let confidence: Float
    public var speakerID: String? = nil
    public var source: Source? = nil

    public init(
        text: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        confidence: Float,
        speakerID: String? = nil,
        source: Source? = nil
    ) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
        self.speakerID = speakerID
        self.source = source
    }
}

public struct DiarizedInterval: Equatable, Sendable {
    public let speakerID: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let embedding: [Float]

    public init(
        speakerID: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        embedding: [Float] = []
    ) {
        self.speakerID = speakerID
        self.startTime = startTime
        self.endTime = endTime
        self.embedding = embedding
    }
}
