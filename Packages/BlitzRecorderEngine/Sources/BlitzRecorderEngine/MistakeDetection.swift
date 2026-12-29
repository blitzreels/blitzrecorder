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

/// Finds slips from the transcript, placed with the loudness of the audio. Both are already read, so it runs in
/// milliseconds.
public enum MistakeDetection {
    public struct Request: Sendable {
        public let transcript: RecordingTranscript
        /// Nil while the audio is not read. Mistakes are then placed on the transcript's own, rougher times.
        public let levels: SpeechLevels?

        public init(transcript: RecordingTranscript, levels: SpeechLevels?) {
            self.transcript = transcript
            self.levels = levels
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
    private static let alignedPause = 0.25
    /// Sound kept before the try that stays, so its first word is not clipped.
    private static let leadIn = 0.1
    /// Room left around each word before the sound next to it counts as wordless.
    private static let wordPadding = 0.15
    private static let shortestSound = 0.3
    /// A sound on its own between two pauses, like a cough, can be shorter.
    private static let shortestLoneSound = 0.16
    /// Running into a word, anything shorter is that word written down late or cut short.
    private static let shortestJoinedSound = 0.55
    /// This much voice in a row is a line the transcript missed, not a cough.
    private static let longestSound = 4.0
    /// How far from its written time a number or an acronym can still be heard.
    private static let longWordReach = 1.0
    /// Wordless sounds this close together are one slip.
    private static let soundGap = 0.8
    private static let fillerWords: Set<String> = [
        "uh", "uhh", "um", "umm", "uhm", "er", "erm", "ehm", "euh", "euuh", "heu", "euhm", "hum", "hm", "hmm", "mm",
        "mmh", "mmm", "mhm", "mmhm", "mmhmm"
    ]

    public static func find(_ request: Request) -> Result {
        guard !isConversation(request.transcript) else { return .init(mistakes: [], isConversation: true) }
        let levels = request.levels
        let transcript = levels.map { request.transcript.aligned(to: $0) } ?? request.transcript
        let own = (transcript.words ?? []).filter { $0.source != .systemAudio }
        let retakes = retakes(.init(transcript: transcript, words: own, levels: levels))
        let wordlessSounds = levels.map { sounds(.init(transcript: transcript, written: request.transcript, levels: $0)) }
            ?? sounds(transcript)
        let others = (wordlessSounds + fillers(.init(words: own, levels: levels))).filter { mistake in
            !retakes.contains { $0.start <= mistake.start && $0.end >= mistake.end }
        }
        return .init(mistakes: (retakes + others).sorted { $0.start < $1.start }, isConversation: false)
    }

    /// Several people talk. Someone further from the microphone can then be as quiet as a breath.
    public static func isConversation(_ transcript: RecordingTranscript) -> Bool {
        !isOneVoice(transcript)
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

    private struct Spoken {
        let transcript: RecordingTranscript
        let words: [TranscriptWord]
        let levels: SpeechLevels?
    }

    private static func retakes(_ spoken: Spoken) -> [Mistake] {
        let words = retakeWords(spoken)
        return RetakeFinder(words: words).find().compactMap { retake in
            let first = words[retake.first]
            let kept = words[retake.kept]
            let gap = kept.start - words[retake.kept - 1].end
            let start = first.opensPhrase
                ? first.phraseStart : spoken.levels?.quietest(near: first.start) ?? first.start
            let end = spoken.levels.map { gap < leadIn ? $0.quietest(near: kept.start) : kept.start - leadIn }
                ?? kept.start - leadIn
            guard end - start > 0.1 else { return nil }
            let line = words[retake.kept...].prefix { $0.start == kept.start || !$0.opensPhrase }
            return .init(kind: .retake, start: start, end: end, text: line.map(\.raw).joined(separator: " "))
        }
    }

    private struct Timed {
        let text: String
        let start: Double
        let end: Double
    }

    /// Every word but the fillers, with where its phrase starts.
    private static func retakeWords(_ spoken: Spoken) -> [RetakeFinder.Word] {
        let timed = spoken.words.isEmpty
            ? spoken.transcript.segments.flatMap(evenlySpaced)
            : spoken.words.map { Timed(text: $0.text, start: $0.startTime, end: $0.endTime) }
        let pause = spoken.levels == nil ? pause : alignedPause
        var result: [RetakeFinder.Word] = []
        var previous: Timed?
        var phraseStart = 0.0
        var opensPhrase = true
        for word in timed where word.start.isFinite && word.end.isFinite {
            if previous.map({ word.start - $0.end >= pause || endsSentence($0.text) }) ?? true {
                phraseStart = word.start
                opensPhrase = true
            }
            previous = word
            let token = SpokenWords.token(word.text)
            if token.isEmpty, endsSentence(word.text), !result.isEmpty, !opensPhrase {
                result[result.count - 1].raw += word.text.trimmingCharacters(in: .whitespaces)
                result[result.count - 1].endsSentence = true
            }
            guard !token.isEmpty, !fillerWords.contains(token) else { continue }
            let raw = word.text.trimmingCharacters(in: .whitespaces)
            result.append(.init(
                token: token, raw: raw, start: word.start, end: word.end, opensPhrase: opensPhrase,
                endsSentence: endsSentence(raw) && !raw.hasSuffix("...") && !raw.hasSuffix("…"),
                phraseStart: opensPhrase ? phraseStart : word.start
            ))
            opensPhrase = false
        }
        return result
    }

    private static func evenlySpaced(_ segment: RecordingTranscript.Segment) -> [Timed] {
        let words = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, segment.startTime.isFinite, segment.endTime.isFinite else { return [] }
        let step = max(0, segment.endTime - segment.startTime) / Double(words.count)
        return words.enumerated().map { index, word in
            let start = segment.startTime + Double(index) * step
            return .init(text: word, start: start, end: start + step)
        }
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

    private struct Heard {
        let transcript: RecordingTranscript
        /// The transcript before its words were moved onto the sound.
        let written: RecordingTranscript
        let levels: SpeechLevels
    }

    /// With the audio read, a sound without words is a burst of voice no word was said in.
    private static func sounds(_ heard: Heard) -> [Mistake] {
        let voices = merged((heard.transcript.speechRanges ?? []).map { .init(start: $0.startTime, end: $0.endTime) })
        guard !voices.isEmpty, let words = heard.transcript.words, !words.isEmpty else {
            return sounds(heard.transcript)
        }
        let spoken = merged(words.map { .init(start: $0.startTime, end: $0.endTime) })
        let written = merged((heard.written.words ?? []).map { .init(start: $0.startTime, end: $0.endTime) })
        let longWords = (heard.written.words ?? []).filter { takesLongerToSay($0.text) }
        var result: [Mistake] = []
        var firstWord = 0
        var firstVoice = 0
        for burst in heard.levels.bursts {
            while firstWord < spoken.count, spoken[firstWord].end <= burst.start { firstWord += 1 }
            while firstVoice < voices.count, voices[firstVoice].end <= burst.start { firstVoice += 1 }
            let inside = spoken[firstWord...].prefix { $0.start < burst.end }
            let isAlone = inside.isEmpty
            var parts = [Span(start: burst.start, end: burst.end)]
            if let firstInside = inside.first, let lastInside = inside.last {
                parts = [.init(start: burst.start, end: heard.levels.quietest(near: firstInside.start)),
                         .init(start: heard.levels.quietest(near: lastInside.end), end: burst.end)]
            }
            for part in parts where part.end - part.start >= (isAlone ? shortestLoneSound : shortestJoinedSound) {
                let voiced = voices[firstVoice...].prefix { $0.start < part.end }
                    .reduce(0) { $0 + max(0, min($1.end, part.end) - max($1.start, part.start)) }
                guard voiced * 2 >= part.end - part.start else { continue }
                if longWords.contains(where: {
                    $0.endTime > part.start - longWordReach && $0.startTime < part.end + wordPadding * 2
                }) { continue }
                if !isAlone, written.contains(where: { min($0.end, part.end) - max($0.start, part.start) > 0.05 }) {
                    continue
                }
                if let last = result.last, part.start - last.end <= soundGap,
                   !inside.contains(where: { $0.end <= part.start }),
                   firstWord == 0 || spoken[firstWord - 1].end <= last.start {
                    result[result.count - 1] = .init(kind: .sound, start: last.start, end: part.end, text: "")
                } else {
                    result.append(.init(kind: .sound, start: part.start, end: part.end, text: ""))
                }
            }
        }
        return result.filter { $0.duration <= longestSound }
    }

    /// "1200", "$899" and "MRR" are short to write and long to say, so the voice goes on after their written time.
    /// "<unk>" is a word the transcript heard but could not write.
    private static func takesLongerToSay(_ word: String) -> Bool {
        let text = word.trimmingCharacters(in: .whitespaces)
        if text.contains(where: { $0.isNumber || $0.isCurrencySymbol }) || text.hasPrefix("<") { return true }
        return text.filter(\.isUppercase).count >= 2
            || text.trimmingCharacters(in: .punctuationCharacters).contains(".")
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

    private struct Fillers {
        let words: [TranscriptWord]
        let levels: SpeechLevels?
    }

    private static func fillers(_ request: Fillers) -> [Mistake] {
        request.words.compactMap { word in
            guard fillerWords.contains(SpokenWords.token(word.text)), word.endTime > word.startTime else { return nil }
            let start = request.levels?.quietest(near: word.startTime) ?? word.startTime
            let end = request.levels?.quietest(near: word.endTime) ?? word.endTime
            guard end > start else { return nil }
            return .init(kind: .filler, start: start, end: end, text: word.text.trimmingCharacters(in: .whitespaces))
        }
    }
}
