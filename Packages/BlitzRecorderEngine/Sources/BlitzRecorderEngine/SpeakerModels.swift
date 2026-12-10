import Foundation

public struct SavedSpeakerPreview: Codable, Equatable, Sendable {
    public let fileName: String
    public let sourceTitle: String
    public let sourceProjectID: UUID
    public let duration: Double
    public let text: String

    public init(
        fileName: String,
        sourceTitle: String,
        sourceProjectID: UUID,
        duration: Double,
        text: String
    ) {
        self.fileName = fileName
        self.sourceTitle = sourceTitle
        self.sourceProjectID = sourceProjectID
        self.duration = duration
        self.text = text
    }
}

public struct SpeakerVoice: Codable, Equatable, Sendable {
    public let embedding: [Float]
    public let duration: TimeInterval
    public var model: String

    public init(
        embedding: [Float],
        duration: TimeInterval,
        model: String = "pyannote-community-1-256-v1"
    ) {
        self.embedding = embedding
        self.duration = duration
        self.model = model
    }

    public var isUsable: Bool {
        duration.isFinite && duration >= 3 && embedding.count == 256
            && embedding.allSatisfy(\.isFinite)
            && embedding.reduce(Float.zero) { $0 + $1 * $1 } > 0
    }
}

public struct SpeakerIdentitySuggestion: Codable, Equatable, Sendable {
    public let name: String
    public let evidence: String
    public let voiceSimilarity: Float?
    public let profileID: UUID?

    public init(
        name: String,
        evidence: String,
        voiceSimilarity: Float?,
        profileID: UUID?
    ) {
        self.name = name
        self.evidence = evidence
        self.voiceSimilarity = voiceSimilarity
        self.profileID = profileID
    }

    public var label: String {
        if let voiceSimilarity, voiceSimilarity.isFinite {
            return "\(Int((min(1, max(0, voiceSimilarity)) * 100).rounded()))% voice match"
        }
        return "Name mentioned in speech"
    }
}

public struct SavedSpeakerVoice: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var samples: [SpeakerVoice]
    public var preview: SavedSpeakerPreview?

    public init(
        id: UUID,
        name: String,
        samples: [SpeakerVoice],
        preview: SavedSpeakerPreview? = nil
    ) {
        self.id = id
        self.name = name
        self.samples = samples
        self.preview = preview
    }
}

public enum SpeakerIdentity {
    public struct PreservationRequest: Sendable {
        public let transcript: RecordingTranscript
        public let previous: RecordingTranscript

        public init(transcript: RecordingTranscript, previous: RecordingTranscript) {
            self.transcript = transcript
            self.previous = previous
        }
    }

    public static func preservingNames(_ request: PreservationRequest) -> RecordingTranscript {
        var transcript = request.transcript
        let previousSegments = request.previous.segments.sorted { $0.startTime < $1.startTime }
        var overlaps: [String: [String: Double]] = [:]
        var cursor = 0
        for segment in transcript.segments.sorted(by: { $0.startTime < $1.startTime }) {
            while cursor < previousSegments.count && previousSegments[cursor].endTime <= segment.startTime {
                cursor += 1
            }
            for previous in previousSegments.dropFirst(cursor) {
                if previous.startTime >= segment.endTime { break }
                let overlap = max(0, min(segment.endTime, previous.endTime) - max(segment.startTime, previous.startTime))
                overlaps[segment.speakerID, default: [:]][previous.speakerID, default: 0] += overlap
            }
        }
        var used = Set<String>()
        for index in transcript.speakers.indices {
            let speaker = transcript.speakers[index]
            guard let candidate = overlaps[speaker.id]?.max(by: { $0.value < $1.value }),
                  candidate.value >= transcript.speakingDuration(for: speaker.id) * 0.65,
                  candidate.value >= request.previous.speakingDuration(for: candidate.key) * 0.65,
                  let previous = request.previous.speakers.first(where: { $0.id == candidate.key }),
                  !previous.name.isEmpty, previous.name != "You", used.insert(previous.id).inserted else { continue }
            transcript.speakers[index].name = previous.name
            transcript.speakers[index].context = previous.context
            transcript.speakers[index].savedVoiceID = previous.savedVoiceID
            transcript.speakers[index].identitySuggestion = nil
        }
        return transcript
    }

    public struct SuggestionRequest: Sendable {
        public let transcript: RecordingTranscript
        public let profiles: [SavedSpeakerVoice]

        public init(transcript: RecordingTranscript, profiles: [SavedSpeakerVoice]) {
            self.transcript = transcript
            self.profiles = profiles
        }
    }

    public static func suggestingNames(_ request: SuggestionRequest) -> RecordingTranscript {
        var transcript = request.transcript
        transcript.speakers = transcript.speakers.map { speaker in
            guard speaker.name.isEmpty || speaker.name == "You" else { return speaker }
            var updated = speaker
            updated.identitySuggestion = speaker.voice.flatMap {
                match(.init(voice: $0, profiles: request.profiles))
            } ?? introduction(.init(speakerID: speaker.id, segments: transcript.segments))
            return updated
        }
        let suggestedIDs = transcript.speakers.compactMap { $0.identitySuggestion?.profileID }
        let duplicated = Set(suggestedIDs.filter { id in suggestedIDs.filter { $0 == id }.count > 1 })
        for index in transcript.speakers.indices {
            if let id = transcript.speakers[index].identitySuggestion?.profileID, duplicated.contains(id) {
                transcript.speakers[index].identitySuggestion = nil
            }
        }
        return transcript
    }

    public struct MatchRequest: Sendable {
        public let voice: SpeakerVoice
        public let profiles: [SavedSpeakerVoice]

        public init(voice: SpeakerVoice, profiles: [SavedSpeakerVoice]) {
            self.voice = voice
            self.profiles = profiles
        }
    }

    public static func match(_ request: MatchRequest) -> SpeakerIdentitySuggestion? {
        guard request.voice.isUsable else { return nil }
        let ranked = request.profiles.compactMap { profile -> (SavedSpeakerVoice, Float)? in
            let similarities = profile.samples.filter {
                $0.isUsable && $0.model == request.voice.model
            }.map {
                1 - RecordingTranscriptAssembler.cosineDistance(request.voice.embedding, $0.embedding)
            }.filter(\.isFinite)
            guard let best = similarities.max() else { return nil }
            return (profile, best)
        }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 >= 0.8,
              ranked.count == 1 || best.1 - ranked[1].1 >= 0.08 else { return nil }
        return SpeakerIdentitySuggestion(
            name: best.0.name,
            evidence: "Similar to a voice you saved on this device. Similarity is not a probability of correct identity.",
            voiceSimilarity: best.1,
            profileID: best.0.id
        )
    }

    public struct IntroductionRequest: Sendable {
        public let speakerID: String
        public let segments: [RecordingTranscript.Segment]

        public init(speakerID: String, segments: [RecordingTranscript.Segment]) {
            self.speakerID = speakerID
            self.segments = segments
        }
    }

    public static func introduction(_ request: IntroductionRequest) -> SpeakerIdentitySuggestion? {
        let pattern = #"(?:^|[.!?]\s+)(?:(?i:hi|hello|bonjour|salut)[,!.]?\s+)?(?i:my name is|je m['’]appelle|moi c['’]est)\s+([\p{Lu}][\p{L}'’-]{1,30})(?=[\s,.!?]|$)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        var names: [String: String] = [:]
        for segment in request.segments where segment.speakerID == request.speakerID && segment.confidence >= 0.75 {
            let text = segment.text
            for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                names[String(text[range])] = text
            }
        }
        guard names.count == 1, let candidate = names.first else { return nil }
        return .init(name: candidate.key, evidence: candidate.value, voiceSimilarity: nil, profileID: nil)
    }
}
