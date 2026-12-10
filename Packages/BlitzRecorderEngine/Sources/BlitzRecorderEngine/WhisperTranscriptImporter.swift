import Foundation

/// Parses `whisper.cpp` (`whisper-cli -ojf` / `-oj`) JSON output into BlitzRecorder's canonical `RecordingTranscript`.
public enum WhisperTranscriptImporter: Sendable {
    private struct WhisperDocument: Decodable {
        let transcription: [WhisperEntry]?
    }

    private struct WhisperEntry: Decodable {
        let offsets: WhisperOffsets?
        let text: String?
        let tokens: [WhisperToken]?
    }

    private struct WhisperOffsets: Decodable {
        let from: Double?
        let to: Double?
    }

    private struct WhisperToken: Decodable {
        let text: String?
        let offsets: WhisperOffsets?
        let p: Double?
    }

    public static func parse(
        jsonData: Data,
        mediaPath: String,
        fallbackDuration: Double = 0
    ) throws -> RecordingTranscript {
        let doc = try JSONDecoder().decode(WhisperDocument.self, from: jsonData)
        let entries = doc.transcription ?? []
        let speakerID = "speaker-1"
        var words: [TranscriptWord] = []
        var segments: [RecordingTranscript.Segment] = []
        var maxEnd = max(0, fallbackDuration)

        for entry in entries {
            let segStart = max(0, (entry.offsets?.from ?? 0) / 1000.0)
            let segEnd = max(segStart, (entry.offsets?.to ?? 0) / 1000.0)
            if segEnd > maxEnd { maxEnd = segEnd }

            let cleanedSeg = (entry.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedSeg.isEmpty && segEnd > segStart {
                segments.append(
                    RecordingTranscript.Segment(
                        id: UUID(),
                        speakerID: speakerID,
                        startTime: segStart,
                        endTime: segEnd,
                        text: cleanedSeg,
                        confidence: 0.92
                    )
                )
            }

            if let tokens = entry.tokens, !tokens.isEmpty {
                var currentWord = ""
                var currentStart = segStart
                var currentEnd = segStart
                var confSum: Double = 0
                var confCount = 0

                func flushWord() {
                    let trimmed = currentWord.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        let end = max(currentStart + 0.04, currentEnd)
                        if end > maxEnd { maxEnd = end }
                        words.append(
                            TranscriptWord(
                                text: trimmed,
                                startTime: currentStart,
                                endTime: end,
                                confidence: Float(confCount > 0 ? confSum / Double(confCount) : 0.9),
                                speakerID: speakerID,
                                source: .microphone
                            )
                        )
                    }
                    currentWord = ""
                    confSum = 0
                    confCount = 0
                }

                for token in tokens {
                    guard let raw = token.text, !raw.isEmpty else { continue }
                    // Skip whisper control tokens such as [_BEG_], [_TT_123], [BLANK_AUDIO]
                    if raw.hasPrefix("[") && raw.hasSuffix("]") { continue }
                    let tStart = max(0, (token.offsets?.from ?? (segStart * 1000.0)) / 1000.0)
                    let tEnd = max(tStart, (token.offsets?.to ?? (tStart * 1000.0 + 60.0)) / 1000.0)
                    let startsNewWord = raw.first?.isWhitespace == true
                    if startsNewWord && !currentWord.isEmpty {
                        flushWord()
                    }
                    if currentWord.isEmpty {
                        currentStart = tStart
                    }
                    currentWord += raw
                    currentEnd = max(currentEnd, tEnd)
                    confSum += token.p ?? 0.9
                    confCount += 1
                }
                flushWord()
            } else if !cleanedSeg.isEmpty && segEnd > segStart {
                let parts = cleanedSeg.split(whereSeparator: \.isWhitespace).map(String.init)
                let totalChars = max(1, parts.reduce(0) { $0 + $1.count + 1 })
                let dur = segEnd - segStart
                var cursor = 0
                for part in parts {
                    let ws = segStart + dur * Double(cursor) / Double(totalChars)
                    cursor += part.count + 1
                    let we = segStart + dur * Double(cursor) / Double(totalChars)
                    words.append(
                        TranscriptWord(
                            text: part,
                            startTime: ws,
                            endTime: max(ws + 0.04, we),
                            confidence: 0.9,
                            speakerID: speakerID,
                            source: .microphone
                        )
                    )
                }
            }
        }

        let fullText = segments.map(\.text).joined(separator: " ")
        return RecordingTranscript(
            version: 1,
            id: UUID(),
            mediaPath: mediaPath,
            generatedAt: Date(),
            duration: maxEnd,
            confidence: 0.92,
            text: fullText,
            suggestedTitle: nil,
            speakers: [.init(id: speakerID, name: "Speaker 1", context: "Microphone")],
            segments: segments,
            words: words
        )
    }
}
