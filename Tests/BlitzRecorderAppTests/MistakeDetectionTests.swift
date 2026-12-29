import Foundation
import XCTest
@testable import BlitzRecorderApp

final class MistakeDetectionTests: XCTestCase {
    private func makeTranscript(words: [(String, Double, Double)]) -> RecordingTranscript {
        let transcriptWords = words.map { text, start, end in
            TranscriptWord(text: text, startTime: start, endTime: end, confidence: 0.95, speakerID: "speaker-1", source: .microphone)
        }
        let fullText = words.map(\.0).joined(separator: " ")
        let duration = words.map(\.2).max() ?? 0
        return RecordingTranscript(
            version: 1,
            id: UUID(),
            mediaPath: "/tmp/audio.m4a",
            generatedAt: Date(),
            duration: duration,
            confidence: 0.95,
            text: fullText,
            suggestedTitle: nil,
            speakers: [.init(id: "speaker-1", name: "Speaker", context: "")],
            segments: [.init(id: UUID(), speakerID: "speaker-1", startTime: 0, endTime: duration, text: fullText, confidence: 0.95)],
            words: transcriptWords,
            speechRanges: nil,
            quality: nil
        )
    }

    func testDetectsMidSentenceTailToHeadRestartAndPreservesCleanPrefix() {
        // Phrase 1: "Alors aujourd'hui on parle de ça et ils peuvent vraiment" (0.0 .. 4.0)
        // Pause: 0.6s
        // Phrase 2: "et ils peuvent vraiment bénéficier de BlitzReels" (4.6 .. 7.5)
        let transcript = makeTranscript(words: [
            ("Alors", 0.0, 0.4),
            ("aujourd'hui", 0.45, 1.0),
            ("on", 1.05, 1.2),
            ("parle", 1.25, 1.6),
            ("de", 1.65, 1.8),
            ("ça", 1.85, 2.1),
            ("et", 2.2, 2.4),
            ("ils", 2.45, 2.7),
            ("peuvent", 2.75, 3.2),
            ("vraiment", 3.25, 4.0),
            // 0.6s pause -> new phrase
            ("et", 4.6, 4.8),
            ("ils", 4.85, 5.1),
            ("peuvent", 5.15, 5.6),
            ("vraiment", 5.65, 6.2),
            ("bénéficier", 6.25, 6.9),
            ("de", 6.95, 7.1),
            ("BlitzReels", 7.15, 7.6),
        ])

        let result = MistakeDetection.find(.init(transcript: transcript, levels: nil))
        let retakes = result.mistakes.filter { $0.kind == .retake }
        XCTAssertEqual(retakes.count, 1)
        // Must start cutting at "et" (2.2s), NOT at "Alors" (0.0s), so the clean opening stays intact!
        XCTAssertEqual(retakes[0].start, 2.2, accuracy: 0.01)
        XCTAssertEqual(retakes[0].end, 4.5, accuracy: 0.01)
    }

    func testDetectsInlineRestartWithinSinglePhraseWithoutLongPause() {
        // Pause between "vraiment" (1.6) and second "et" (1.85) is only 0.25s (< 0.4s phrase split).
        let transcript = makeTranscript(words: [
            ("et", 0.2, 0.4),
            ("ils", 0.45, 0.7),
            ("peuvent", 0.75, 1.1),
            ("vraiment", 1.15, 1.6),
            ("euh", 1.65, 1.8),
            ("et", 1.9, 2.1),
            ("ils", 2.15, 2.4),
            ("peuvent", 2.45, 2.8),
            ("vraiment", 2.85, 3.3),
            ("bénéficier", 3.35, 4.0),
        ])

        let result = MistakeDetection.find(.init(transcript: transcript, levels: nil))
        let retakes = result.mistakes.filter { $0.kind == .retake }
        XCTAssertEqual(retakes.count, 1)
        XCTAssertEqual(retakes[0].start, 0.2, accuracy: 0.01)
        XCTAssertEqual(retakes[0].end, 1.8, accuracy: 0.01)
    }

    func testDetectsSubstantialTwoWordRestartIgnoringLeadingFiller() {
        let transcript = makeTranscript(words: [
            ("euh", 0.1, 0.3),
            ("maintenant", 0.35, 0.9),
            ("regardez", 0.95, 1.4),
            // 0.6s pause
            ("maintenant", 2.0, 2.5),
            ("regardez", 2.55, 3.0),
            ("comment", 3.05, 3.5),
            ("ça", 3.55, 3.7),
            ("marche", 3.75, 4.2),
        ])

        let result = MistakeDetection.find(.init(transcript: transcript, levels: nil))
        let retakes = result.mistakes.filter { $0.kind == .retake }
        XCTAssertEqual(retakes.count, 1)
        XCTAssertEqual(retakes[0].start, 0.1, accuracy: 0.01)
        XCTAssertEqual(retakes[0].end, 1.9, accuracy: 0.01)
    }

    func testDoesNotFlagDistinctSentencesOrRhetoricalSingleWordEmphasis() {
        let transcript = makeTranscript(words: [
            ("You", 0.0, 0.2),
            ("can", 0.25, 0.45),
            ("test.", 0.5, 0.9),
            ("You", 1.5, 1.7),
            ("can", 1.75, 1.95),
            ("post.", 2.0, 2.4),
            ("C'est", 3.0, 3.3),
            ("très", 3.35, 3.6),
            ("très", 3.65, 3.9),
            ("bien.", 3.95, 4.3),
        ])

        let result = MistakeDetection.find(.init(transcript: transcript, levels: nil))
        XCTAssertTrue(result.mistakes.filter { $0.kind == .retake }.isEmpty)
    }
}
