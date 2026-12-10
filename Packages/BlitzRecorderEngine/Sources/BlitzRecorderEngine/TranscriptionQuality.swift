import Foundation

public struct TranscriptionQuality: Codable, Equatable, Sendable {
    public struct Issue: Codable, Equatable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case uncertainSpeaker
            case unsupportedSpeech
            case languageMismatch
            case missingSpeech
            case speakerCountMismatch
            case similarVoices
            case unverifiedSpeech
            case unstableSpeaker
        }

        public let kind: Kind
        public let startTime: Double
        public let endTime: Double

        public init(kind: Kind, startTime: Double, endTime: Double) {
            self.kind = kind
            self.startTime = startTime
            self.endTime = endTime
        }

        public var id: String { "\(kind.rawValue)-\(startTime)-\(endTime)" }

        public var label: String {
            switch kind {
            case .uncertainSpeaker: "Speaker needs review"
            case .unsupportedSpeech: "Speech could not be confirmed"
            case .languageMismatch: "Language needs review"
            case .missingSpeech: "Speech was not transcribed"
            case .speakerCountMismatch: "Speaker count needs review"
            case .similarVoices: "Similar voices need speaker review"
            case .unverifiedSpeech: "Words need a fresh transcription"
            case .unstableSpeaker: "Speaker change needs review"
            }
        }
    }

    public let pipelineVersion: Int
    public let model: String
    public let languages: [String]
    public let issues: [Issue]

    public init(pipelineVersion: Int, model: String, languages: [String], issues: [Issue]) {
        self.pipelineVersion = pipelineVersion
        self.model = model
        self.languages = languages
        self.issues = issues
    }

    public var needsReview: Bool { !issues.isEmpty }

    public struct RecognitionReview: Sendable {
        public let issues: [Issue]
        public let words: [TranscriptWord]

        public init(issues: [Issue], words: [TranscriptWord]) {
            self.issues = issues
            self.words = words
        }
    }

    public static func confirmedRecognitionIssues(_ request: RecognitionReview) -> [Issue] {
        request.issues.filter { issue in
            let heard = request.words.filter { $0.startTime < issue.endTime + 0.3 && $0.endTime > issue.startTime - 0.3 }
            switch issue.kind {
            case .missingSpeech:
                return issue.endTime - issue.startTime >= 1.5 && heard.isEmpty
            case .unsupportedSpeech:
                guard issue.endTime - issue.startTime >= 1.5, heard.count >= 3 else { return false }
                return heard.reduce(Float(0)) { $0 + $1.confidence } / Float(heard.count) < 0.4
            default:
                return true
            }
        }
    }

    public struct SpeakerRequest: Sendable {
        public let transcript: RecordingTranscript
        public let expectedCount: Int?
        public let speechBySource: [TranscriptWord.Source: [RecordingTranscript.SpeechRange]]

        public init(
            transcript: RecordingTranscript,
            expectedCount: Int?,
            speechBySource: [TranscriptWord.Source: [RecordingTranscript.SpeechRange]]
        ) {
            self.transcript = transcript
            self.expectedCount = expectedCount
            self.speechBySource = speechBySource
        }
    }

    public static func speakerIssues(_ request: SpeakerRequest) -> [Issue] {
        let transcript = request.transcript
        var issues = transcript.segments.filter {
            $0.speakerID == RecordingTranscript.Speaker.unassignedID && $0.text.split(separator: " ").count >= 3
        }.map {
            Issue(kind: .uncertainSpeaker, startTime: $0.startTime, endTime: $0.endTime)
        }
        if let expected = request.expectedCount, transcript.speakerCount != expected,
           !(transcript.words ?? []).isEmpty {
            issues.append(.init(kind: .speakerCountMismatch, startTime: 0, endTime: transcript.duration))
        }
        var sources: [String: Set<TranscriptWord.Source>] = [:]
        for word in transcript.words ?? [] {
            if let id = word.speakerID, let source = word.source { sources[id, default: []].insert(source) }
        }
        for left in transcript.speakers.indices {
            for right in transcript.speakers.indices where right > left {
                let a = transcript.speakers[left]
                let b = transcript.speakers[right]
                guard let voiceA = a.voice, let voiceB = b.voice, voiceA.isUsable, voiceB.isUsable,
                      !(sources[a.id] ?? []).intersection(sources[b.id] ?? []).isEmpty,
                      RecordingTranscriptAssembler.cosineDistance(voiceA.embedding, voiceB.embedding) < 0.15 else { continue }
                let affected = transcript.segments.filter { $0.speakerID == a.id || $0.speakerID == b.id }
                if let start = affected.map(\.startTime).min(), let end = affected.map(\.endTime).max() {
                    issues.append(.init(kind: .similarVoices, startTime: start, endTime: end))
                }
            }
        }
        for (source, ranges) in request.speechBySource {
            var continuous: [RecordingTranscript.SpeechRange] = []
            for range in ranges.sorted(by: { $0.startTime < $1.startTime }) {
                if let previous = continuous.last, range.startTime - previous.endTime <= 0.75,
                   range.endTime - previous.startTime <= 25 {
                    continuous[continuous.count - 1] = .init(startTime: previous.startTime,
                                                             endTime: max(previous.endTime, range.endTime))
                } else { continuous.append(range) }
            }
            for range in continuous {
                let voices = Dictionary(grouping: (transcript.words ?? []).filter {
                    $0.source == source && $0.startTime < range.endTime && $0.endTime >= range.startTime
                }.compactMap(\.speakerID), by: { $0 })
                let identities = voices.filter { $0.key != RecordingTranscript.Speaker.unassignedID && $0.value.count >= 3 }
                if identities.count > 1 {
                    issues.append(.init(kind: .unstableSpeaker, startTime: range.startTime, endTime: range.endTime))
                }
            }
        }
        return issues
    }
}
