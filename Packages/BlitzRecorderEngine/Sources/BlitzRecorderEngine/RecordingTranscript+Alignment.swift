import Foundation

extension RecordingTranscript {
    /// Speech recognition writes a word down up to a quarter of a second early, and stretches the last word of a
    /// phrase over the pause after it. This moves every word onto the sound it was said in, so a cut next to a word
    /// starts and stops where the voice does.
    public func aligned(to levels: SpeechLevels) -> RecordingTranscript {
        guard let words, !words.isEmpty, !levels.bursts.isEmpty else { return self }
        var copy = self
        copy.words = WordAlignment(words: words, bursts: levels.bursts).aligned
        return copy
    }
}

private struct WordAlignment {
    let words: [TranscriptWord]
    let bursts: [SpeechLevels.Span]

    /// How early a word is usually written down.
    private static let lead = 0.12
    private static let farthestBurst = 0.35
    private static let edgeSlack = 0.25
    private static let shortestWord = 0.04

    var aligned: [TranscriptWord] {
        let homes = homes
        var result = words
        var index = 0
        while index < words.count {
            guard let home = homes[index] else {
                index += 1
                continue
            }
            var last = index
            while last + 1 < words.count, homes[last + 1] == home { last += 1 }
            var next = last + 1
            while next < words.count, homes[next] == nil { next += 1 }
            result.replaceSubrange(index...last, with: placed(.init(
                words: Array(words[index...last]), home: home, nextHome: next < words.count ? homes[next] : nil
            )))
            index = last + 1
        }
        return result
    }

    /// The burst each word was said in, never going back in time. Nil for a word far from any voice.
    private var homes: [Int?] {
        var current = 0
        return words.map { word in
            guard word.startTime.isFinite, word.endTime.isFinite else { return nil }
            let anchor = word.startTime + min(Self.lead, max(0, word.endTime - word.startTime) / 2)
            while current + 1 < bursts.count, bursts[current].end <= anchor {
                let since = anchor - bursts[current].end
                let until = bursts[current + 1].start - anchor
                guard until <= 0 || (until <= Self.farthestBurst && until <= 2 * since + 0.1) else { break }
                current += 1
            }
            let distance = max(bursts[current].start - anchor, anchor - bursts[current].end)
            return distance <= Self.farthestBurst ? current : nil
        }
    }

    private struct Placement {
        let words: [TranscriptWord]
        let home: Int
        let nextHome: Int?
    }

    private func placed(_ placement: Placement) -> [TranscriptWord] {
        guard let first = placement.words.first, let last = placement.words.last else { return [] }
        let burst = bursts[placement.home]
        let start = first.startTime - burst.start <= Self.edgeSlack ? burst.start : first.startTime
        let end = restOfWord(.init(word: last, home: placement.home, nextHome: placement.nextHome))
            ?? (burst.end - last.endTime <= Self.edgeSlack ? burst.end : last.endTime)
        var cursor = start
        return placement.words.enumerated().map { index, word in
            let isLast = index == placement.words.count - 1
            let wordStart = index == 0 ? start : max(cursor, min(word.startTime, end))
            let wordEnd = isLast
                ? end : max(wordStart, min(word.endTime, placement.words[index + 1].startTime, end))
            cursor = wordEnd
            return .init(
                text: word.text, startTime: wordStart, endTime: max(wordEnd, wordStart + Self.shortestWord),
                confidence: word.confidence, speakerID: word.speakerID, source: word.source
            )
        }
    }

    private struct Tail {
        let word: TranscriptWord
        let home: Int
        let nextHome: Int?
    }

    /// A long word can go quiet in the middle ("sous-titres"). The part after the gap is still that word.
    private func restOfWord(_ tail: Tail) -> Double? {
        let next = tail.home + 1
        guard next < bursts.count, tail.nextHome.map({ $0 > next }) ?? true else { return nil }
        let longest = 0.35 + 0.09 * Double(tail.word.text.count)
        guard bursts[next].start - bursts[tail.home].end <= 0.2,
              bursts[next].start < tail.word.endTime - 0.08,
              bursts[next].end - max(tail.word.startTime, bursts[tail.home].start) <= longest else { return nil }
        return bursts[next].end
    }
}
