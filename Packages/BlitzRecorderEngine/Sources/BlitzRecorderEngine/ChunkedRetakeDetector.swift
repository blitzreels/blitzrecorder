import Foundation

/// Native Swift port of isolated-chunk retake detection (`repeats.py`).
/// Continuous Whisper decoding often smooths away repeated restarts ("et ils peuvent vraiment ... et ils peuvent
/// vraiment bénéficier") into a single clean sentence. Splitting audio into pause-bounded speech pieces and decoding
/// each piece independently with zero cross-chunk context exposes those collapsed retakes reliably.
public enum ChunkedRetakeDetector {
    public struct SpeechPiece: Equatable, Sendable {
        public let start: Double
        public let end: Double

        public init(start: Double, end: Double) {
            self.start = start
            self.end = end
        }

        public var duration: Double { max(0, end - start) }
    }

    public struct TranscribedPiece: Equatable, Sendable {
        public let start: Double
        public let end: Double
        public let text: String

        public init(start: Double, end: Double, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }
    }

    public static let defaultSampleRate: Double = 16_000
    public static let hopSamples = 160 // 10 ms at 16 kHz
    public static let pauseSeconds = 0.10
    public static let minimumPieceSeconds = 1.0
    public static let minimumKeepDurationSeconds = 0.20
    public static let minimumSpeechFraction = 0.30
    public static let similarityThreshold = 0.75
    public static let maximumRestartGapSeconds = 20.0
    public static let leadInSeconds = 0.10

    private static let hallucinationMarkers: [String] = [
        "sous-titrage",
        "sous-titres",
        "merci d'avoir regardé",
        "merci davoir regarde",
        "amara.org",
        "thank you for watching",
        "[music]",
        "[applause]",
    ]

    /// Splits 16 kHz mono audio samples into pause-bounded speech pieces matching `repeats.py`.
    public static func speechPieces(
        samples: [Float],
        sampleRate: Double = defaultSampleRate
    ) -> [SpeechPiece] {
        guard sampleRate > 0 else { return [] }
        let frameCount = samples.count / hopSamples
        guard frameCount > 0 else { return [] }

        var frameDB = [Double](repeating: -180, count: frameCount)
        for frame in 0..<frameCount {
            let base = frame * hopSamples
            var sumSquares = 0.0
            for offset in 0..<hopSamples {
                let sample = Double(samples[base + offset])
                sumSquares += sample * sample
            }
            let rms = sqrt(sumSquares / Double(hopSamples))
            frameDB[frame] = 20.0 * log10(rms + 1e-9)
        }

        let floorDB = percentile(frameDB, fraction: 0.20)
        let thresholdDB = floorDB + 10.0
        let speechFlags = frameDB.map { $0 > thresholdDB }
        let pauseFrames = max(1, Int((pauseSeconds * sampleRate / Double(hopSamples)).rounded()))

        var bounds = [0]
        var silentRun = 0
        for (index, isSpeech) in speechFlags.enumerated() {
            if isSpeech {
                silentRun = 0
            } else {
                silentRun += 1
                if silentRun == pauseFrames {
                    bounds.append(max(0, index - silentRun / 2))
                }
            }
        }
        bounds.append(frameCount)

        var merged: [(start: Int, end: Int)] = []
        for idx in 0..<(bounds.count - 1) {
            let a = bounds[idx]
            let b = bounds[idx + 1]
            guard b > a else { continue }
            if let last = merged.last,
               Double(b - last.start) * Double(hopSamples) / sampleRate < minimumPieceSeconds {
                merged[merged.count - 1].end = b
            } else {
                merged.append((a, b))
            }
        }

        var pieces: [SpeechPiece] = []
        let padFrames = max(1, Int((0.05 * sampleRate / Double(hopSamples)).rounded()))
        for span in merged {
            var speechCount = 0
            var firstSpeech: Int?
            var lastSpeech: Int?
            for idx in span.start..<span.end where speechFlags[idx] {
                speechCount += 1
                if firstSpeech == nil { firstSpeech = idx }
                lastSpeech = idx
            }
            guard let first = firstSpeech, let last = lastSpeech else { continue }
            let trimmedStart = max(span.start, first - padFrames)
            let trimmedEnd = min(span.end, last + 1 + padFrames)
            let duration = Double(trimmedEnd - trimmedStart) * Double(hopSamples) / sampleRate
            guard duration >= minimumKeepDurationSeconds else { continue }
            let ratio = Double(speechCount) / Double(max(1, trimmedEnd - trimmedStart))
            guard ratio >= minimumSpeechFraction else { continue }
            let startSeconds = Double(trimmedStart) * Double(hopSamples) / sampleRate
            let endSeconds = Double(trimmedEnd) * Double(hopSamples) / sampleRate
            pieces.append(.init(start: startSeconds, end: endSeconds))
        }
        return pieces
    }

    public static func normalize(_ text: String) -> String {
        let folded = text.lowercased().decomposedStringWithCanonicalMapping
        var result = String()
        result.reserveCapacity(folded.count)
        for scalar in folded.unicodeScalars {
            if scalar.properties.isDiacritic { continue }
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == " " {
                result.unicodeScalars.append(scalar)
            } else if scalar == "-" || scalar == "\u{2019}" {
                result.append(scalar == "\u{2019}" ? "'" : " ")
            }
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func isHallucination(_ text: String) -> Bool {
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return true }
        return hallucinationMarkers.contains { lowered.contains($0) }
    }

    /// Returns true when `current` restarts the tail (or full phrase) of `previous`.
    public static func isRestarted(previous: String, current: String) -> Bool {
        let a = normalize(previous).split(separator: " ").map(String.init)
        let b = normalize(current).split(separator: " ").map(String.init)
        guard a.count >= 2, b.count >= a.count else { return false }

        let maxSize = min(a.count, 6)
        for size in stride(from: maxSize, through: 2, by: -1) {
            let tailWords = Array(a[(a.count - size)...])
            let tail = tailWords.joined(separator: " ")
            guard tail.count >= 8 else { continue }
            let maxSkip = min(2, b.count - size)
            guard maxSkip >= 0 else { continue }
            for skip in 0...maxSkip {
                let headWords = Array(b[skip..<(skip + size)])
                let head = headWords.joined(separator: " ")
                guard sequenceSimilarity(tail, head) >= similarityThreshold,
                      (size == a.count || size >= 3) else { continue }
                if wordsMatchRestart(tail: tailWords, head: headWords) {
                    return true
                }
            }
        }
        return false
    }

    private static func wordsMatchRestart(tail: [String], head: [String]) -> Bool {
        guard tail.count == head.count, !tail.isEmpty else { return false }
        var matched = 0
        for (index, (lhs, rhs)) in zip(tail, head).enumerated() {
            let isLast = index == tail.count - 1
            let cutShort = isLast && lhs.count >= 3 && rhs.hasPrefix(lhs)
            if lhs == rhs || cutShort || sequenceSimilarity(lhs, rhs) >= 0.72 {
                matched += 1
            }
        }
        if tail.count <= 3 {
            return matched == tail.count
        }
        return matched >= tail.count - 1
    }

    /// Detects retake cut ranges across independently transcribed speech pieces, chaining multi-try restarts.
    public static func detect(pieces: [TranscribedPiece]) -> [Mistake] {
        let valid = pieces.filter { !isHallucination($0.text) }
        guard valid.count >= 2 else { return [] }

        var retakes: [Mistake] = []
        var index = 0
        while index < valid.count - 1 {
            let first = valid[index]
            let second = valid[index + 1]
            guard second.start - first.end <= maximumRestartGapSeconds,
                  isRestarted(previous: first.text, current: second.text) else {
                index += 1
                continue
            }
            var keptIndex = index + 1
            while keptIndex < valid.count - 1 {
                let current = valid[keptIndex]
                let next = valid[keptIndex + 1]
                guard next.start - current.end <= maximumRestartGapSeconds,
                      isRestarted(previous: current.text, current: next.text) else {
                    break
                }
                keptIndex += 1
            }
            let kept = valid[keptIndex]
            let cutStart = first.start
            let cutEnd = kept.start - leadInSeconds
            if cutEnd - cutStart > 0.2 {
                retakes.append(.init(
                    kind: .retake,
                    start: cutStart,
                    end: cutEnd,
                    text: kept.text.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
            }
            index = keptIndex
        }
        return retakes
    }

    /// Merges chunked-audio retakes with transcript-based mistakes without duplicating overlapping retakes.
    public static func merge(transcriptMistakes: [Mistake], chunkedRetakes: [Mistake]) -> [Mistake] {
        guard !chunkedRetakes.isEmpty else { return transcriptMistakes }
        let existingRetakes = transcriptMistakes.filter { $0.kind == .retake }
        let added = chunkedRetakes.filter { candidate in
            !existingRetakes.contains { existing in
                let overlapStart = max(existing.start, candidate.start)
                let overlapEnd = min(existing.end, candidate.end)
                return overlapEnd - overlapStart >= 0.2
            }
        }
        guard !added.isEmpty else { return transcriptMistakes }
        let allRetakes = existingRetakes + added
        let others = transcriptMistakes.filter { mistake in
            mistake.kind != .retake && !allRetakes.contains { $0.start <= mistake.start && $0.end >= mistake.end }
        }
        return (allRetakes + others).sorted { $0.start < $1.start }
    }

    /// Ratcliff/Obershelp similarity matching Python `difflib.SequenceMatcher.ratio()`.
    public static func sequenceSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(lhs)
        let b = Array(rhs)
        let total = a.count + b.count
        guard total > 0 else { return 1.0 }
        let matched = matchingCharacterCount(a: a, aStart: 0, aEnd: a.count, b: b, bStart: 0, bEnd: b.count)
        return (2.0 * Double(matched)) / Double(total)
    }

    private static func matchingCharacterCount(
        a: [Character], aStart: Int, aEnd: Int,
        b: [Character], bStart: Int, bEnd: Int
    ) -> Int {
        guard aStart < aEnd, bStart < bEnd else { return 0 }
        let aLen = aEnd - aStart
        let bLen = bEnd - bStart
        var previous = [Int](repeating: 0, count: bLen + 1)
        var current = [Int](repeating: 0, count: bLen + 1)
        var bestLength = 0
        var bestAEnd = aStart
        var bestBEnd = bStart

        for i in 0..<aLen {
            let ca = a[aStart + i]
            for j in 0..<bLen {
                if ca == b[bStart + j] {
                    let length = previous[j] + 1
                    current[j + 1] = length
                    if length > bestLength {
                        bestLength = length
                        bestAEnd = aStart + i + 1
                        bestBEnd = bStart + j + 1
                    }
                } else {
                    current[j + 1] = 0
                }
            }
            swap(&previous, &current)
            for j in 0...bLen { current[j] = 0 }
        }

        guard bestLength > 0 else { return 0 }
        let bestAStart = bestAEnd - bestLength
        let bestBStart = bestBEnd - bestLength
        return bestLength
            + matchingCharacterCount(a: a, aStart: aStart, aEnd: bestAStart, b: b, bStart: bStart, bEnd: bestBStart)
            + matchingCharacterCount(a: a, aStart: bestAEnd, aEnd: aEnd, b: b, bStart: bestBEnd, bEnd: bEnd)
    }

    private static func percentile(_ values: [Double], fraction: Double) -> Double {
        guard !values.isEmpty else { return -180 }
        let sorted = values.sorted()
        let position = max(0, min(Double(sorted.count - 1), fraction * Double(sorted.count - 1)))
        let lower = Int(floor(position))
        let upper = Int(ceil(position))
        if lower == upper { return sorted[lower] }
        let weight = position - Double(lower)
        return sorted[lower] * (1 - weight) + sorted[upper] * weight
    }
}
