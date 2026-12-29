import Foundation

/// Finds the places where someone goes back and says their words again. It compares the words themselves, not the
/// phrases between pauses, so a line restarted over several pauses is still one retake.
struct RetakeFinder {
    struct Word {
        /// The word without case, accents or punctuation.
        let token: String
        var raw: String
        let start: Double
        let end: Double
        /// It comes right after a pause or a finished sentence.
        let opensPhrase: Bool
        /// It ends with a full stop, a question mark or an exclamation mark.
        var endsSentence: Bool
        /// Where its phrase starts when it opens one, so an "euh" before it goes too.
        let phraseStart: Double
    }

    struct Retake {
        /// The first word of the try that goes.
        let first: Int
        /// The first word of the try that stays.
        let kept: Int
    }

    let words: [Word]

    /// How far back a line can restart.
    private static let longestTry = 30.0
    private static let mostWords = 60
    private static let clearPause = 0.25
    private static let smallPause = 0.12
    /// After a short try that breaks off, this long a silence makes one word in common enough.
    private static let longPause = 0.4
    /// Two short words in common are a coincidence ("et le", "in the").
    private static let shortestPair = 8
    /// The same opening said again this soon is a restart, even when the line then goes another way.
    private static let sharedOpening = 3
    private static let soonestWords = 8
    /// A try that breaks off needs only two words in common, when it is this short or those words are this long.
    private static let shortestLine = 4
    private static let clearOpening = 6
    /// How many words into its phrase a try can match and still be the whole phrase.
    private static let nearStart = 2
    /// The end of a sentence often opens the next one: "…the animation. The animation you want".
    private static let longestEcho = 3

    func find() -> [Retake] {
        var found: [Retake] = []
        var index = 0
        while index < words.count {
            var kept = index
            while let next = restart(of: kept) { kept = next }
            guard kept > index, !startsTooEarly(.init(first: index, kept: kept)) else {
                index += 1
                continue
            }
            found.append(fromPhraseStarts(.init(first: index, kept: kept)))
            index = max(kept, index + 1)
        }
        return found
    }

    /// "…it is crazy. I am building a crazy, I am building an app": the words also match one word early, on the end
    /// of the sentence before. That word stays.
    private func startsTooEarly(_ retake: Retake) -> Bool {
        guard !words[retake.first].opensPhrase, pause(before: retake.first) < Self.smallPause else { return false }
        let last = min(retake.first + Self.nearStart + 1, retake.kept - 1)
        guard retake.first < last else { return false }
        return ((retake.first + 1)...last).contains { words[$0].opensPhrase && restart(of: $0) != nil }
    }

    /// "Tonya uses Blender… Ton IA uses Blender": when the tries match a word or two into their phrases, the whole
    /// phrases are the tries, and the cut lands in the pause between them.
    private func fromPhraseStarts(_ retake: Retake) -> Retake {
        guard !words[retake.first].opensPhrase, !words[retake.kept].opensPhrase,
              let first = phraseStart(near: retake.first), let kept = phraseStart(near: retake.kept),
              kept > retake.first else { return retake }
        return .init(first: first, kept: kept)
    }

    private func phraseStart(near index: Int) -> Int? {
        (max(0, index - Self.nearStart)...index).last { words[$0].opensPhrase }
    }

    /// The next place where the words from here on are said again.
    private func restart(of index: Int) -> Int? {
        let last = min(words.count - 1, index + Self.mostWords)
        guard index + 1 <= last else { return nil }
        for candidate in (index + 1)...last {
            guard words[candidate].start - words[index].start <= Self.longestTry else { return nil }
            if isRestart(.init(first: index, kept: candidate)) { return candidate }
        }
        return nil
    }

    private func isRestart(_ pair: Retake) -> Bool {
        if pair.kept - pair.first == 1 { return isRepeatedWord(pair) }
        if isEcho(pair) { return false }
        let isPaused = words[pair.kept].opensPhrase || pause(before: pair.kept) >= Self.smallPause
        let reach = min(words.count, pair.kept + (pair.kept - pair.first) + 3)
        let said = words[pair.first..<pair.kept].map(\.token)
        let again = words[pair.kept..<reach].map(\.token)
        let isWholePhrase = words[pair.first].opensPhrase && words[pair.kept].opensPhrase
        if opensTheSame(pair) { return true }
        guard isPaused else {
            return repeatsExactly(.init(said: said, again: again, isWholePhrase: false))
        }
        if matches(.init(said: said, again: again, isWholePhrase: isWholePhrase)) { return true }
        guard words[pair.first].opensPhrase else { return false }
        if isSmallOpening(pair.kept), again.count > 2,
           matches(.init(said: said, again: Array(again.dropFirst()), isWholePhrase: isWholePhrase)) { return true }
        guard isSmallOpening(pair.first), said.count > 2 else { return false }
        return matches(.init(said: Array(said.dropFirst()), again: again, isWholePhrase: isWholePhrase))
    }

    /// "And", "so", "et" said in one breath with the line, which can come with one try and not the other. A short word
    /// with a pause after it is the end of the line before.
    private func isSmallOpening(_ index: Int) -> Bool {
        words[index].token.count <= 3 && index + 1 < words.count && !words[index + 1].opensPhrase
            && pause(before: index + 1) < Self.smallPause
    }

    /// "If your videos get… If your videos bring": three or more words open both tries. After a finished sentence
    /// half of its letters have to come back, or lists built on one opening ("I need to use hooks. I need to…")
    /// would go. A line said in one breath ("the future of marketing, the future of content") and questions asked
    /// in a row often open alike, so they stay.
    private func opensTheSame(_ pair: Retake) -> Bool {
        guard startsFresh(pair.first), pause(before: pair.kept) >= Self.smallPause,
              !words[pair.kept - 1].raw.hasSuffix("?") else { return false }
        let said = pair.kept - pair.first
        var shared = 0
        while shared < said, pair.kept + shared < words.count,
              SpokenWords.isSame(.init(first: words[pair.first + shared].token,
                                       second: words[pair.kept + shared].token)) { shared += 1 }
        let letters = words[pair.first..<pair.kept].map(\.token.count)
        let sharedLetters = letters.prefix(shared).reduce(0, +)
        if shared < Self.sharedOpening, !breaksOff(pair) { return false }
        switch shared {
        case 0: return false
        case 1: return said <= Self.shortestLine && pause(before: pair.kept) >= Self.longPause
        case 2: return said <= (sharedLetters >= Self.clearOpening ? Self.soonestWords : Self.shortestLine)
        default:
            guard words[pair.kept - 1].endsSentence else { return shared * 2 >= said || said <= Self.soonestWords }
            return sharedLetters * 2 >= letters.reduce(0, +)
        }
    }

    /// The first try is one phrase that stops on a pause with no punctuation: "Try the f… Try the free tier".
    private func breaksOff(_ pair: Retake) -> Bool {
        let last = words[pair.kept - 1]
        return words[pair.first].opensPhrase && words[pair.kept].opensPhrase
            && !words[(pair.first + 1)..<pair.kept].contains(where: \.opensPhrase)
            && pause(before: pair.kept) >= Self.clearPause && !last.endsSentence && !last.raw.hasSuffix(",")
    }

    /// A few words close a sentence and open the next one. Both are meant.
    private func isEcho(_ pair: Retake) -> Bool {
        pair.kept - pair.first <= Self.longestEcho && words[pair.kept - 1].endsSentence
            && !words[pair.first].opensPhrase && pause(before: pair.first) < Self.smallPause
    }

    private func startsFresh(_ index: Int) -> Bool {
        words[index].opensPhrase || pause(before: index) >= Self.smallPause || words[index - 1].raw.hasSuffix(",")
    }

    private struct Tries {
        let said: [String]
        let again: [String]
        /// Both tries start a phrase.
        let isWholePhrase: Bool
    }

    private func matches(_ tries: Tries) -> Bool {
        guard tries.said.count >= 2, tries.again.count >= 2, opensAlike(tries) else { return false }
        let length = tries.said.joined().count
        if repeatsWords(tries) {
            return tries.isWholePhrase || tries.said.count >= 3 || length >= Self.shortestPair
        }
        guard length >= Self.shortestPair, tries.isWholePhrase || tries.said.count >= 4 else { return false }
        let needed = length < 15 ? 0.9 : length < 30 ? 0.8 : 0.72
        return similarity(tries) >= needed
    }

    /// Cheap look at the first words, before the whole tries are compared.
    private func opensAlike(_ tries: Tries) -> Bool {
        let (said, again) = (tries.said, tries.again)
        guard SpokenWords.isSame(.init(first: said[0], second: again[0])) else { return false }
        if SpokenWords.isSame(.init(first: said[1], second: again[1])) || again[1].hasPrefix(said[1]) { return true }
        if again.count > 2, SpokenWords.isSame(.init(first: said[1], second: again[2])) { return true }
        return said.count > 2 && SpokenWords.isSame(.init(first: said[2], second: again[1]))
    }

    /// Every word comes back in order. The last one can be cut short ("Try the f… try the free tier").
    private func repeatsWords(_ tries: Tries) -> Bool {
        guard tries.again.count >= tries.said.count else { return false }
        return zip(tries.said, tries.again).enumerated().allSatisfy { index, pair in
            SpokenWords.isSame(.init(first: pair.0, second: pair.1))
                || (index == tries.said.count - 1 && pair.1.hasPrefix(pair.0))
        }
    }

    /// Without a pause, only the same words right after each other count.
    private func repeatsExactly(_ tries: Tries) -> Bool {
        tries.said.count >= 2 && Set(tries.said).count > 1
            && tries.said.joined(separator: " ").count >= Self.shortestPair && repeatsWords(tries)
    }

    /// One word said again after a pause, with the line going on after it: "Troisième… Troisième règle".
    private func isRepeatedWord(_ pair: Retake) -> Bool {
        let word = words[pair.first]
        guard !word.token.isEmpty, word.token == words[pair.kept].token, word.opensPhrase else { return false }
        let pause = pause(before: pair.kept)
        guard word.token.count >= 4 ? pause >= Self.smallPause : pause >= Self.clearPause && !word.endsSentence else {
            return false
        }
        var last = pair.kept
        while last + 1 < words.count, words[last + 1].token == word.token { last += 1 }
        guard last + 1 < words.count, !words[last].endsSentence else { return false }
        return words[last + 1].start - words[last].end < 0.6
    }

    private func pause(before index: Int) -> Double {
        index > 0 ? words[index].start - words[index - 1].end : .infinity
    }

    /// How much of the first try comes back at the start of the second, letter by letter, so a word the transcript
    /// heard two ways ("Blitz Reels", "Blizzrils") still counts.
    private func similarity(_ tries: Tries) -> Double {
        let said = Array(tries.said.joined().unicodeScalars)
        let again = Array(tries.again.joined().unicodeScalars.prefix(said.count + 12))
        guard !said.isEmpty, !again.isEmpty else { return 0 }
        var previous = Array(0...again.count)
        var current = previous
        for row in 1...said.count {
            current[0] = row
            for column in 1...again.count {
                let cost = said[row - 1] == again[column - 1] ? 0 : 1
                current[column] = min(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + cost)
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous.min() ?? said.count) / Double(said.count)
    }
}

enum SpokenWords {
    struct Pair {
        let first: String
        let second: String
    }

    /// A word without case, accents or punctuation, so "Ingénieure," and "ingenieure" compare equal.
    static func token(_ word: String) -> String {
        let folded = word.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// The same word, or one letter apart for words long enough that a letter is a transcription slip.
    static func isSame(_ words: Pair) -> Bool {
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
}
