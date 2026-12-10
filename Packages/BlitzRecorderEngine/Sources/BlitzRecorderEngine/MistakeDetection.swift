import Foundation

/// A part of a recording that looks like a slip: a line said again, a filler word, or a sound with no words.
public struct Mistake: Equatable, Identifiable, Sendable {
    public enum Kind: Int, CaseIterable, Sendable {
        case retake
        case sound
        case filler

        public var title: String {
            switch self {
            case .retake: "Repeated takes"
            case .sound: "Sounds without words"
            case .filler: "Filler words"
            }
        }

        public var detail: String {
            switch self {
            case .retake: "A line said again. The last try is kept."
            case .sound: "A hum, a whistle or a breath where nothing was said."
            case .filler: "Words like um and euh."
            }
        }
    }

    public let kind: Kind
    public let start: Double
    public let end: Double
    /// The line that stays for a retake, the word for a filler, nothing for a sound.
    public let text: String

    public init(kind: Kind, start: Double, end: Double, text: String) {
        self.kind = kind
        self.start = start
        self.end = end
        self.text = text
    }

    public var id: String { "\(kind.rawValue)-\(Int((start * 600).rounded()))" }
    public var duration: Double { end - start }
}

/// Finds slips from the transcript alone, so it runs in milliseconds and needs no pass over the audio.
public enum MistakeDetection {
    public struct Request: Sendable {
        public let transcript: RecordingTranscript

        public init(transcript: RecordingTranscript) {
            self.transcript = transcript
        }
    }

    public struct Result: Equatable, Sendable {
        public let mistakes: [Mistake]
        /// Several people talk, so nothing was looked for: in a conversation people repeat each other and hum
        /// along without it being a slip.
        public let isConversation: Bool

        public init(mistakes: [Mistake], isConversation: Bool) {
            self.mistakes = mistakes
            self.isConversation = isConversation
        }
    }

    /// A new phrase starts after this long without a word.
    private static let pause = 0.4
    /// How far a try can be from the one before it, in seconds and in phrases. Several tries chain, so a line
    /// said five times is still one retake.
    private static let window = 20.0
    private static let reach = 4
    /// Sound kept before the try that stays, so its first word is not clipped.
    private static let leadIn = 0.1
    /// Room left around each word before the sound next to it counts as wordless.
    private static let wordPadding = 0.15
    private static let shortestSound = 0.3
    private static let fillerWords: Set<String> = [
        "uh", "uhh", "um", "umm", "uhm", "er", "erm", "euh", "heu", "euhm", "hum", "hm", "hmm", "mm", "mmh", "mmm"
    ]

    public static func find(_ request: Request) -> Result {
        let transcript = request.transcript
        guard isOneVoice(transcript) else { return .init(mistakes: [], isConversation: true) }
        let own = (transcript.words ?? []).filter { $0.source != .systemAudio }
        let spokenPhrases = phrases(.init(transcript: transcript, words: own))
        let crossPhrase = retakes(spokenPhrases)
        let inline = inlineRetakes(spokenPhrases).filter { candidate in
            !crossPhrase.contains { $0.start <= candidate.start + 0.05 && $0.end >= candidate.end - 0.05 }
        }
        let allRetakes = crossPhrase + inline
        let others = (sounds(transcript) + fillers(own)).filter { mistake in
            !allRetakes.contains { $0.start <= mistake.start && $0.end >= mistake.end }
        }
        return .init(mistakes: (allRetakes + others).sorted { $0.start < $1.start }, isConversation: false)
    }

    /// One person says at least 85% of the words, into the microphone. A solo take that the transcript split
    /// between two voices still counts.
    private static func isOneVoice(_ transcript: RecordingTranscript) -> Bool {
        guard let words = transcript.words, !words.isEmpty else { return transcript.speakers.count <= 1 }
        var perSpeaker: [String?: Int] = [:]
        var ownWords = 0
        for word in words {
            perSpeaker[word.speakerID, default: 0] += 1
            if word.source != .systemAudio { ownWords += 1 }
        }
        let needed = 0.85 * Double(words.count)
        return Double(ownWords) >= needed && Double(perSpeaker.values.max() ?? 0) >= needed
    }

    // MARK: Repeated takes

    private struct TimedToken {
        let token: String
        let raw: String
        let start: Double
        let end: Double
        let isFiller: Bool
    }

    private struct Phrase {
        let start: Double
        let end: Double
        let words: [TimedToken]
        let text: String

        /// Non-filler tokens with their original timestamps preserved.
        var contentWords: [TimedToken] {
            words.filter { !$0.isFiller }
        }
    }

    private struct RestartMatch {
        let keptPhraseIndex: Int
        let cutStart: Double
    }

    /// Minimum joined character length for a 2-word restart so short coincidences ("et le", "in the") are ignored.
    private static let minimumTwoWordRestartCharacters = 8

    private static func retakes(_ phrases: [Phrase]) -> [Mistake] {
        var retakes: [Mistake] = []
        var index = 0
        while index < phrases.count {
            guard var match = restart(.init(phrases: phrases, index: index)) else {
                index += 1
                continue
            }
            let cutStart = match.cutStart
            var kept = match.keptPhraseIndex
            while let chained = restart(.init(phrases: phrases, index: kept)),
                  chained.cutStart <= phrases[kept].start + 0.05 {
                kept = chained.keptPhraseIndex
                match = chained
            }
            let end = phrases[kept].start - leadIn
            if end - cutStart > 0.2 {
                retakes.append(.init(kind: .retake, start: cutStart, end: end, text: phrases[kept].text))
            }
            index = kept
        }
        return retakes
    }

    private struct Lookup {
        let phrases: [Phrase]
        let index: Int
    }

    /// The last later phrase that says this one (or its trailing clause) again.
    private static func restart(_ lookup: Lookup) -> RestartMatch? {
        let phrase = lookup.phrases[lookup.index]
        let firstWords = phrase.contentWords
        guard !firstWords.isEmpty else { return nil }
        var found: RestartMatch?
        for next in (lookup.index + 1)..<min(lookup.phrases.count, lookup.index + 1 + reach) {
            let candidate = lookup.phrases[next]
            guard candidate.start - phrase.end <= window else { break }
            let secondWords = candidate.contentWords
            guard !secondWords.isEmpty else { continue }
            if restartsPrefix(.init(first: firstWords.map(\.token), second: secondWords.map(\.token))) {
                found = .init(keptPhraseIndex: next, cutStart: phrase.start)
            } else if let tailStartIndex = tailToHeadRestartStart(.init(first: firstWords.map(\.token), second: secondWords.map(\.token))) {
                // Only treat mid-sentence tail-to-head restarts on adjacent (or 1-gap) phrases so distant clauses don't falsely merge.
                if next <= lookup.index + 2 {
                    found = .init(keptPhraseIndex: next, cutStart: firstWords[tailStartIndex].start)
                }
            }
        }
        return found
    }

    /// Catches immediate restarts inside one continuous phrase when the pause was shorter than `pause` (e.g. 0.1–0.35 s):
    /// "et ils peuvent vraiment et ils peuvent vraiment bénéficier".
    private static func inlineRetakes(_ phrases: [Phrase]) -> [Mistake] {
        var found: [Mistake] = []
        for phrase in phrases {
            let content = phrase.contentWords
            guard content.count >= 4 else { continue }
            var index = 0
            while index < content.count - 3 {
                var matched: (cutStart: Double, resumeIndex: Int)?
                let maxSize = min(6, (content.count - index) / 2)
                if maxSize >= 2 {
                    outer: for size in stride(from: maxSize, through: 2, by: -1) {
                        let firstSlice = Array(content[index..<(index + size)]).map(\.token)
                        let joinedFirst = firstSlice.joined(separator: " ")
                        if size == 2 && joinedFirst.count < minimumTwoWordRestartCharacters { continue }
                        if Set(firstSlice).count == 1 { continue }
                        for gap in 0...1 {
                            let secondStart = index + size + gap
                            guard secondStart + size <= content.count else { continue }
                            let secondSlice = Array(content[secondStart..<(secondStart + size)]).map(\.token)
                            if matchesSequence(firstSlice, secondSlice) {
                                matched = (content[index].start, secondStart)
                                break outer
                            }
                        }
                    }
                }
                if let match = matched {
                    let resumeWord = content[match.resumeIndex]
                    let end = resumeWord.start - leadIn
                    if end - match.cutStart > 0.2 {
                        let keptText = content[match.resumeIndex...].map(\.raw).joined(separator: " ")
                        found.append(.init(kind: .retake, start: match.cutStart, end: end, text: keptText))
                    }
                    index = match.resumeIndex
                } else {
                    index += 1
                }
            }
        }
        return found
    }

    private struct Pair {
        let first: [String]
        let second: [String]
    }

    /// A short try repeated whole counts from three words (or two substantial words >= 8 chars).
    /// A longer one that changes partway needs four in common, so two sentences that merely open alike
    /// ("You can test. You can post.") are left alone.
    private static func restartsPrefix(_ pair: Pair) -> Bool {
        var matched = 0
        for (index, (first, second)) in zip(pair.first, pair.second).enumerated() {
            let cutShort = index == pair.first.count - 1 && second.hasPrefix(first)
            guard isSameWord(.init(first: first, second: second)) || cutShort else { break }
            matched += 1
        }
        if matched == pair.first.count {
            if matched >= 3 { return true }
            if matched == 2,
               pair.second.count >= 2,
               Set(pair.first).count > 1,
               pair.first.joined(separator: " ").count >= minimumTwoWordRestartCharacters {
                return true
            }
            return false
        }
        return matched >= 4 && matched * 2 >= min(pair.first.count, pair.second.count)
    }

    /// Matches when the end of `first` restarts at the beginning of `second` (allowing up to 1 leading connector word in `second`).
    /// Returns the index in `first` where the repeated tail begins.
    private static func tailToHeadRestartStart(_ pair: Pair) -> Int? {
        let a = pair.first
        let b = pair.second
        guard a.count >= 2, b.count >= 2 else { return nil }
        let maxSize = min(a.count, min(b.count, 6))
        guard maxSize >= 2 else { return nil }
        for size in stride(from: maxSize, through: 2, by: -1) {
            let startIndex = a.count - size
            let tail = Array(a[startIndex..<a.count])
            let joinedTail = tail.joined(separator: " ")
            guard joinedTail.count >= minimumTwoWordRestartCharacters else { continue }
            guard Set(tail).count > 1 else { continue }
            // Require either the full phrase A or at least 3 words when slicing mid-sentence, unless 2 long words (>= 10 chars) match cleanly.
            if startIndex > 0 && size == 2 && joinedTail.count < 10 { continue }
            let maxSkip = min(1, b.count - size)
            for skip in 0...maxSkip {
                let head = Array(b[skip..<(skip + size)])
                if matchesSequence(tail, head) {
                    return startIndex
                }
            }
        }
        return nil
    }

    private static func matchesSequence(_ left: [String], _ right: [String]) -> Bool {
        guard left.count == right.count, !left.isEmpty else { return false }
        let exactWordMatches = zip(left, right).allSatisfy { a, b in
            isSameWord(.init(first: a, second: b))
        }
        if exactWordMatches { return true }
        guard let lastLeft = left.last, let lastRight = right.last,
              isSameWord(.init(first: lastLeft, second: lastRight)) || lastRight.hasPrefix(lastLeft) else {
            return false
        }
        let compactLeft = left.joined()
        let compactRight = right.joined()
        return normalizedSimilarity(compactLeft, compactRight) >= 0.88
    }

    private static func normalizedSimilarity(_ left: String, _ right: String) -> Double {
        if left == right { return 1.0 }
        let a = Array(left)
        let b = Array(right)
        let maxLength = max(a.count, b.count)
        guard maxLength > 0 else { return 1.0 }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(
                    previous[j] + 1,
                    min(current[j - 1] + 1, previous[j - 1] + cost)
                )
            }
            swap(&previous, &current)
        }
        return 1.0 - (Double(previous[b.count]) / Double(maxLength))
    }

    private struct Words {
        let first: String
        let second: String
    }

    /// The same word, or one letter apart for words long enough that a letter is a transcription slip.
    private static func isSameWord(_ words: Words) -> Bool {
        if words.first == words.second { return true }
        let first = Array(words.first)
        let second = Array(words.second)
        guard min(first.count, second.count) >= 4, abs(first.count - second.count) <= 1 else { return false }
        var index = 0
        while index < min(first.count, second.count), first[index] == second[index] { index += 1 }
        return first.dropFirst(index + 1) == second.dropFirst(index + 1)
            || first.dropFirst(index) == second.dropFirst(index + 1)
            || first.dropFirst(index + 1) == second.dropFirst(index)
    }

    private struct Spoken {
        let transcript: RecordingTranscript
        let words: [TranscriptWord]
    }

    private static func phrases(_ spoken: Spoken) -> [Phrase] {
        guard !spoken.words.isEmpty else {
            return spoken.transcript.segments.compactMap { segment in
                let rawWords = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
                guard !rawWords.isEmpty, segment.startTime.isFinite, segment.endTime.isFinite else { return nil }
                let step = max(0, segment.endTime - segment.startTime) / Double(rawWords.count)
                let timed = rawWords.enumerated().compactMap { index, raw -> TimedToken? in
                    let normalized = token(raw)
                    guard !normalized.isEmpty else { return nil }
                    let start = segment.startTime + Double(index) * step
                    let end = start + step
                    return TimedToken(
                        token: normalized,
                        raw: raw.trimmingCharacters(in: .whitespaces),
                        start: start,
                        end: end,
                        isFiller: fillerWords.contains(normalized)
                    )
                }
                guard !timed.isEmpty else { return nil }
                return Phrase(
                    start: segment.startTime,
                    end: segment.endTime,
                    words: timed,
                    text: rawWords.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                )
            }
        }
        var result: [Phrase] = []
        var current: [TranscriptWord] = []
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let timed = current.compactMap { word -> TimedToken? in
                let normalized = token(word.text)
                guard !normalized.isEmpty, word.startTime.isFinite, word.endTime.isFinite else { return nil }
                return TimedToken(
                    token: normalized,
                    raw: word.text.trimmingCharacters(in: .whitespaces),
                    start: word.startTime,
                    end: word.endTime,
                    isFiller: fillerWords.contains(normalized)
                )
            }
            if !timed.isEmpty, first.startTime.isFinite, last.endTime.isFinite {
                result.append(Phrase(
                    start: first.startTime,
                    end: last.endTime,
                    words: timed,
                    text: current.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                ))
            }
            current = []
        }
        for word in spoken.words {
            if let last = current.last, word.startTime - last.endTime >= pause || endsSentence(last.text) { flush() }
            current.append(word)
        }
        flush()
        return result
    }

    /// A word without case, accents or punctuation, so "Ingénieure," and "ingenieure" compare equal.
    private static func token(_ word: String) -> String {
        let folded = word.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    private static func endsSentence(_ word: String) -> Bool {
        word.trimmingCharacters(in: .whitespaces).last.map { ".!?…".contains($0) } ?? false
    }

    // MARK: Sounds without words

    private struct Span {
        var start: Double
        var end: Double
    }

    /// Stretches the recording heard as a voice where no word was written down: an "euh" the transcript skipped,
    /// a whistle, a sigh. The pause finder keeps these because they are not quiet.
    private static func sounds(_ transcript: RecordingTranscript) -> [Mistake] {
        guard let heard = transcript.speechRanges, !heard.isEmpty else { return [] }
        let written = (transcript.words ?? []).isEmpty
            ? transcript.segments.map { Span(start: $0.startTime, end: $0.endTime) }
            : (transcript.words ?? []).map { Span(start: $0.startTime, end: $0.endTime) }
        let spoken = merged(written.map { .init(start: $0.start - wordPadding, end: $0.end + wordPadding) })
        var result: [Mistake] = []
        func add(_ span: Span) {
            guard span.end - span.start >= shortestSound else { return }
            result.append(.init(kind: .sound, start: max(0, span.start), end: span.end, text: ""))
        }
        var first = 0
        for voice in merged(heard.map { .init(start: $0.startTime, end: $0.endTime) }) {
            var cursor = voice.start
            while first < spoken.count, spoken[first].end <= cursor { first += 1 }
            var index = first
            while index < spoken.count, spoken[index].start < voice.end {
                add(.init(start: cursor, end: spoken[index].start))
                cursor = max(cursor, spoken[index].end)
                index += 1
            }
            add(.init(start: cursor, end: voice.end))
        }
        return result
    }

    private static func merged(_ spans: [Span]) -> [Span] {
        var result: [Span] = []
        for span in spans.filter({ $0.start.isFinite && $0.end.isFinite && $0.end > $0.start })
            .sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1].end = max(last.end, span.end)
            } else {
                result.append(span)
            }
        }
        return result
    }

    // MARK: Filler words

    private static func fillers(_ words: [TranscriptWord]) -> [Mistake] {
        words.compactMap { word in
            guard fillerWords.contains(token(word.text)), word.endTime > word.startTime else { return nil }
            return .init(
                kind: .filler, start: word.startTime, end: word.endTime,
                text: word.text.trimmingCharacters(in: .whitespaces)
            )
        }
    }
}
