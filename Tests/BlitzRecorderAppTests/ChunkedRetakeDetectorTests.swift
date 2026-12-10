import XCTest
@testable import BlitzRecorderApp

final class ChunkedRetakeDetectorTests: XCTestCase {
    func testSpeechPiecesSplitsOnPausesAndSkipsSilence() {
        let sr = Int(ChunkedRetakeDetector.defaultSampleRate)
        // 0.6s quiet noise floor + 1.2s loud speech + 0.3s quiet pause + 1.4s loud speech + 0.6s quiet tail
        var samples = [Float](repeating: 0.0005, count: Int(Double(sr) * 4.1))
        func fillSpeech(from startSec: Double, to endSec: Double) {
            let s0 = Int(startSec * Double(sr))
            let s1 = Int(endSec * Double(sr))
            for i in s0..<s1 {
                samples[i] = 0.25 * sinf(Float(i) * 0.15)
            }
        }
        fillSpeech(from: 0.6, to: 1.8)
        fillSpeech(from: 2.1, to: 3.5)

        let pieces = ChunkedRetakeDetector.speechPieces(samples: samples)
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(pieces[0].start, 0.55, accuracy: 0.15)
        XCTAssertEqual(pieces[0].end, 1.95, accuracy: 0.15)
        XCTAssertEqual(pieces[1].start, 1.95, accuracy: 0.15)
        XCTAssertEqual(pieces[1].end, 3.55, accuracy: 0.25)
    }

    func testIsRestartedCatchesWhisperCollapsedFrenchRetakeAndIgnoresDistinctLines() {
        XCTAssertTrue(ChunkedRetakeDetector.isRestarted(
            previous: "et ils peuvent vraiment",
            current: "et ils peuvent vraiment bénéficier de BlitzReels"
        ))
        // Fuzzy diacritic/punctuation tolerance + leading connector skip
        XCTAssertTrue(ChunkedRetakeDetector.isRestarted(
            previous: "aujourd'hui on va voir comment",
            current: "alors aujourd'hui on va voir comment éditer plus vite"
        ))
        // Distinct short sentences must NOT be falsely merged
        XCTAssertFalse(ChunkedRetakeDetector.isRestarted(
            previous: "You can test.",
            current: "You can post right away."
        ))
        XCTAssertFalse(ChunkedRetakeDetector.isRestarted(
            previous: "First step is simple",
            current: "Second step is even faster"
        ))
    }

    func testDetectChainsMultiTryRestartsAndFiltersHallucinations() {
        let pieces: [ChunkedRetakeDetector.TranscribedPiece] = [
            .init(start: 0.5, end: 1.8, text: "et ils peuvent vraiment"),
            .init(start: 2.0, end: 3.1, text: "Sous-titrage Société Radio-Canada"),
            .init(start: 3.2, end: 4.5, text: "et ils peuvent vraiment"),
            .init(start: 4.8, end: 7.4, text: "et ils peuvent vraiment bénéficier de l'outil"),
            .init(start: 7.8, end: 10.0, text: "Maintenant passons à la suite"),
        ]

        let retakes = ChunkedRetakeDetector.detect(pieces: pieces)
        XCTAssertEqual(retakes.count, 1)
        XCTAssertEqual(retakes[0].kind, .retake)
        XCTAssertEqual(retakes[0].start, 0.5, accuracy: 0.01)
        XCTAssertEqual(retakes[0].end, 4.7, accuracy: 0.01)
        XCTAssertEqual(retakes[0].text, "et ils peuvent vraiment bénéficier de l'outil")
    }

    func testMergeDeduplicatesOverlapsAndDropsContainedFillers() {
        let transcriptMistakes: [Mistake] = [
            .init(kind: .retake, start: 1.0, end: 2.5, text: "Already caught"),
            .init(kind: .filler, start: 6.2, end: 6.5, text: "euh"),
            .init(kind: .filler, start: 12.0, end: 12.3, text: "um"),
        ]
        let chunked: [Mistake] = [
            .init(kind: .retake, start: 1.1, end: 2.6, text: "Duplicate overlap"),
            .init(kind: .retake, start: 5.5, end: 8.0, text: "Collapsed restart"),
        ]

        let merged = ChunkedRetakeDetector.merge(
            transcriptMistakes: transcriptMistakes,
            chunkedRetakes: chunked
        )
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[0].start, 1.0, accuracy: 0.01)
        XCTAssertEqual(merged[1].start, 5.5, accuracy: 0.01)
        XCTAssertEqual(merged[2].start, 12.0, accuracy: 0.01)
    }
}
