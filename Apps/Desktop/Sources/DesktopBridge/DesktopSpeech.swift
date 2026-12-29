import BlitzRecorderDomain
import BlitzRecorderEngine
import CProjectLock
import Foundation

struct DesktopSpeech {
    let tracks: [Fields]
    let duration: Double
    let twoSpeakers: Bool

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
        self.twoSpeakers = request["speakerCount"] as? String == "two"
    }

    static func prompt(_ request: Fields) -> String {
        let custom = request["vocabulary"] as? String ?? ""
        let saved = (try? VoiceLibrary.local.profiles()) ?? []
        let names = (request["speakerNames"] as? [String] ?? []) + saved.map(\.name)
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
        var analysis = [DesktopSpeakers]()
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
            let voices = try DesktopSpeakers(source: source, duration: duration, path: track["voicePath"] as? String)
            let aligned = voices.aligning(spoken)
            for var word in aligned {
                word.source = source
                words.append(word)
            }
            analysis.append(voices)
        }
        let limit = twoSpeakers ? (analysis.count == 2 ? 1 : 2) : 16
        let intervals = analysis.flatMap { $0.intervals(maximum: limit) }
        let confidence = words.reduce(Float.zero) { $0 + $1.confidence } / Float(max(1, words.count))
        let take = RecordingTranscriptAssembler.assemble(.init(
            mediaPath: name, generatedAt: Date(), duration: duration, confidence: confidence,
            text: "", suggestedTitle: nil, words: words, diarizedIntervals: intervals,
            preservesDetectedSpeakers: true
        ))
        var speakers = take.speakers
        let grouped = Dictionary(grouping: take.words ?? [], by: \.speakerID)
        for index in speakers.indices {
            speakers[index].voice?.model = DesktopSpeakers.model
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

    func readTranscript() throws -> RecordingTranscript {
        let info = try transcriptURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw DesktopError.invalid("Reopen the original transcript.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(RecordingTranscript.self, from: Data(contentsOf: transcriptURL))
    }

    private func storeTranscript(_ transcript: RecordingTranscript) throws -> Fields {
        let cues = CaptionGenerator.cues(transcript)
        guard !cues.isEmpty else {
            throw DesktopError.invalid("No speech found. Check the audio source and language in Settings.")
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(transcript).write(to: transcriptURL, options: .atomic)
        let mistakes = MistakeDetection.find(.init(transcript: transcript, levels: nil)).mistakes
            .map(StudioMistakeSummary.init)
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
        return try withSpeechLock {
            let previous = try? readTranscript()
            let retained = previous.map { SpeakerIdentity.preservingNames(.init(transcript: transcript, previous: $0)) }
                ?? transcript
            let profiles = (try? VoiceLibrary.local.profiles()) ?? []
            return try storeTranscript(SpeakerIdentity.suggestingNames(.init(transcript: retained, profiles: profiles)))
        }
    }

    struct Rename {
        let fields: Fields
        let library: VoiceLibrary
        let read: VoiceLibrary.Reader
    }

    func editSpeaker(_ command: Rename) throws -> Fields {
        try withSpeechLock {
            let request = command.fields
            let verified = try checkedSpeaker(request)
            let current = verified.transcript
            let source = verified.speaker.id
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
            var renamed = current.renamingSpeaker(.init(speakerID: source, name: name))
            guard let index = renamed.speakers.firstIndex(where: { $0.id == source }) else {
                throw DesktopError.invalid("Reopen the transcript before changing speakers.")
            }
            if request["remember"] as? Bool == true {
                guard let voice = verified.speaker.voice else {
                    throw DesktopError.invalid("Generate a transcript to separate voices first.")
                }
                renamed.speakers[index].savedVoiceID = try command.library.remember(.init(
                    name: name, voice: voice, sample: excerpt(verified), read: command.read
                ))
            } else if verified.speaker.name != name {
                renamed.speakers[index].savedVoiceID = nil
            }
            return try storeTranscript(renamed)
        }
    }
}
