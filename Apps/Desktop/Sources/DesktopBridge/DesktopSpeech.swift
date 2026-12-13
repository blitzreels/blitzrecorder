import BlitzRecorderDomain
import BlitzRecorderEngine
import CProjectLock
import Foundation

struct DesktopSpeech {
    let tracks: [Fields]
    let duration: Double

    init(_ request: Fields) throws {
        if let tracks = request["whisperSources"] as? [Fields] {
            self.tracks = tracks
        } else {
            self.tracks = [request]
        }
        guard !tracks.isEmpty, tracks.count <= 2, let duration = request["duration"] as? Double,
              duration.isFinite, duration > 0 else {
            throw DesktopError.invalid("Incomplete speech recognition data.")
        }
        self.duration = duration
    }

    static func prompt(_ request: Fields) -> String {
        let custom = request["vocabulary"] as? String ?? ""
        let names = request["speakerNames"] as? [String] ?? []
        let terms = TranscriptionVocabulary.terms(.init(custom: custom, names: names))
        return terms.map { term in
            term.components(separatedBy: .controlCharacters).joined(separator: " ")
        }.joined(separator: ", ")
    }

    private func title(_ text: String) -> String? {
        let line = text.components(separatedBy: CharacterSet(charactersIn: ".!?\n。！？"))
            .first { $0.count > 6 } ?? text
        let trimmed = line.split(whereSeparator: \.isWhitespace).prefix(9).joined(separator: " ")
            .replacingOccurrences(of: " - ", with: " – ")
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        guard trimmed.count > 2 else { return nil }
        return trimmed.count <= 72 ? trimmed : String(trimmed.prefix(71)) + "…"
    }

    func transcript(_ name: String) throws -> RecordingTranscript {
        var words = [TranscriptWord]()
        var intervals = [DiarizedInterval]()
        var sources = Set<TranscriptWord.Source>()
        for track in tracks {
            guard let file = track["whisperJsonPath"] as? String,
                  let source = TranscriptWord.Source(rawValue: track["audioSource"] as? String ?? "microphone"),
                  source != .mixed, sources.insert(source).inserted else {
                throw DesktopError.invalid("Invalid speech recognition track.")
            }
            let speech = try WhisperTranscriptImporter.parse(
                jsonData: Data(contentsOf: URL(fileURLWithPath: file)),
                mediaPath: name,
                fallbackDuration: duration
            )
            let spoken = (speech.words ?? []).filter {
                !["[BLANK_AUDIO]", "[MUSIC]", "[SILENCE]", "(MUSIC)"].contains($0.text.uppercased())
            }
            if spoken.isEmpty { continue }
            for var word in spoken {
                word.source = source
                words.append(word)
            }
            let label = source == .microphone ? "mic" : "sys-1"
            intervals.append(.init(speakerID: label, startTime: 0, endTime: duration, embedding: []))
        }
        let confidence = words.reduce(Float.zero) { $0 + $1.confidence } / Float(max(1, words.count))
        let take = RecordingTranscriptAssembler.assemble(.init(
            mediaPath: name, generatedAt: Date(), duration: duration, confidence: confidence,
            text: "", suggestedTitle: nil, words: words, diarizedIntervals: intervals
        ))
        var speakers = take.speakers
        let grouped = Dictionary(grouping: take.words ?? [], by: \.speakerID)
        for index in speakers.indices {
            let origins = Set((grouped[speakers[index].id] ?? []).compactMap(\.source))
            if origins == [.microphone] { speakers[index].context = "Microphone" }
            if origins == [.systemAudio] { speakers[index].context = "System audio" }
        }
        return RecordingTranscript(
            version: take.version, id: take.id, mediaPath: name, generatedAt: take.generatedAt,
            duration: duration, confidence: take.confidence, text: take.text, suggestedTitle: title(take.text),
            speakers: speakers, segments: take.segments, words: take.words, speechRanges: nil,
            quality: take.quality
        )
    }
}

extension DesktopProject {
    private var transcriptURL: URL { directory.appendingPathComponent(TakeFolderLayout.transcriptName) }

    private func storeTranscript(_ transcript: RecordingTranscript) throws -> Fields {
        let cues = CaptionGenerator.cues(transcript)
        guard !cues.isEmpty else {
            throw DesktopError.invalid("No speech found. Check the audio source and language in Settings.")
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(transcript).write(to: transcriptURL, options: .atomic)
        let mistakes = MistakeDetection.find(.init(transcript: transcript)).mistakes.map(StudioMistakeSummary.init)
        return ["transcript": try DesktopBridge.object(transcript), "mistakes": try DesktopBridge.object(mistakes),
                "cues": try DesktopBridge.object(cues)]
    }

    private func withSpeechLock(_ body: () throws -> Fields) throws -> Fields {
        let lock = directory.appendingPathComponent(".blitzrecorder-edit.lock").path.withCString(br_project_lock)
        guard lock != 0 else {
            throw DesktopError.invalid("Could not save this transcript. Try again after the current edit.")
        }
        defer { br_project_unlock(lock) }
        return try body()
    }

    func importSpeech(_ request: Fields) throws -> Fields {
        let name = ["screen.mp4", "screen.mov", "camera.mp4", "camera.mov"].first {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
        guard let name else { throw DesktopError.invalid("The recording is unavailable.") }
        let transcript = try DesktopSpeech(request).transcript(name)
        return try withSpeechLock { try storeTranscript(transcript) }
    }

    func editSpeaker(_ request: Fields) throws -> Fields {
        try withSpeechLock {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let current = try decoder.decode(RecordingTranscript.self, from: Data(contentsOf: transcriptURL))
            guard let transcriptID = request["transcriptID"] as? String, UUID(uuidString: transcriptID) == current.id,
                  let source = request["speakerID"] as? String, current.speakers.contains(where: { $0.id == source }) else {
                throw DesktopError.invalid("Reopen the latest transcript before changing speakers.")
            }
            if let target = request["mergeInto"] as? String {
                guard target != source, current.speakers.contains(where: { $0.id == target }) else {
                    throw DesktopError.invalid("Choose a different speaker to merge into.")
                }
                return try storeTranscript(current.mergingSpeaker(.init(sourceSpeakerID: source, targetSpeakerID: target)))
            }
            guard let name = (request["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  name.count <= 80, name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw DesktopError.invalid("Use a speaker name of at most 80 characters.")
            }
            return try storeTranscript(current.renamingSpeaker(.init(speakerID: source, name: name)))
        }
    }
}
