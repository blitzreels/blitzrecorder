import BlitzRecorderDomain
import BlitzRecorderEngine
import Foundation

struct SpeakerExcerpt {
    let request: DesktopVoiceSample
    let project: UUID
    let title: String
    let text: String

    func audio(_ read: VoiceLibrary.Reader) throws -> Data {
        let data = try read(request)
        guard data.count >= 32000, data.count <= 400000, data.starts(with: "RIFF".utf8),
              data.dropFirst(8).starts(with: "WAVE".utf8) else {
            throw DesktopError.invalid("Could not read the voice sample.")
        }
        return data
    }
}

extension DesktopProject {
    struct SpeakerSelection {
        let transcript: RecordingTranscript
        let speaker: RecordingTranscript.Speaker
    }

    func checkedSpeaker(_ request: Fields) throws -> SpeakerSelection {
        let current = try readTranscript()
        guard let id = (request["transcriptID"] as? String).flatMap(UUID.init(uuidString:)), id == current.id,
              let source = request["speakerID"] as? String,
              let speaker = current.speakers.first(where: { $0.id == source }) else {
            throw DesktopError.invalid("Reopen the latest transcript before changing speakers.")
        }
        return .init(transcript: current, speaker: speaker)
    }

    func excerpt(_ selection: SpeakerSelection) -> SpeakerExcerpt? {
        let transcript = selection.transcript
        let id = selection.speaker.id
        let others = transcript.segments.filter { $0.speakerID != id }
        let eligible = transcript.segments.filter {
            $0.speakerID == id && $0.startTime.isFinite && $0.startTime >= 0 && $0.endTime.isFinite
                && min($0.endTime, transcript.duration) - $0.startTime >= 3 && $0.confidence >= 0.65
        }.sorted { lhs, rhs in
            let longer = lhs.endTime - lhs.startTime >= 8
            return longer == (rhs.endTime - rhs.startTime >= 8) ? lhs.startTime < rhs.startTime : longer
        }
        for segment in eligible {
            let start = segment.startTime
            let end = min(start + 12, segment.endTime, transcript.duration)
            guard !others.contains(where: { min($0.endTime, end) - max($0.startTime, start) > 0.1 }) else { continue }
            let source = transcript.words?.first {
                $0.speakerID == id && $0.startTime >= start && $0.startTime < end
            }?.source
            let candidates = source == .systemAudio ? ["system-audio"] : source == .microphone
                ? ["audio"] : ["audio", "system-audio"]
            for stem in candidates {
                for ext in ["m4a", "wav", "caf"] {
                    let path = directory.appendingPathComponent(stem + "." + ext)
                    guard let info = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                    let projectID = (state["id"] as? String).flatMap(UUID.init(uuidString:)) ?? transcript.id
                    let title = (try? StudioBridge.loadTakeSummary(at: directory))?.title ?? directory.lastPathComponent
                    return SpeakerExcerpt(request: .init(path: path.path, start: start, duration: end - start),
                                          project: projectID, title: title, text: segment.text)
                }
            }
        }
        return nil
    }
}

struct VoiceReview {
    let profiles: [SavedSpeakerVoice]

    private struct Group {
        let item: Fields
        var sources = Set<String>()
        var samples = [SpeakerVoice]()

        func similarity(_ sample: SpeakerVoice) -> Float {
            guard samples.allSatisfy({ $0.model == sample.model }) else { return 0 }
            return samples.map { other in
                var dot: Float = 0, left: Float = 0, right: Float = 0
                for index in sample.embedding.indices {
                    let a = sample.embedding[index], b = other.embedding[index]
                    dot += a * b
                    left += a * a
                    right += b * b
                }
                return dot / (left * right).squareRoot()
            }.min() ?? 0
        }
    }

    func scan(_ root: URL) throws -> Fields {
        var groups = [Group]()
        var known = 0, insufficient = 0, scanned = 0
        for take in StudioBridge.scanTakes(in: root) where take.transcriptPath != nil {
            let url = URL(fileURLWithPath: take.directory, isDirectory: true)
            guard !DesktopLibrary.hasRecordingLock(url),
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
                  let project = try? DesktopProject(request: ["directory": take.directory]),
                  let transcript = try? project.readTranscript() else { continue }
            scanned += 1
            for speaker in transcript.speakers {
                guard let voice = speaker.voice, voice.isUsable else { insufficient += 1; continue }
                if profiles.contains(where: { $0.id == speaker.savedVoiceID || $0.samples.contains(voice) })
                    || SpeakerIdentity.match(.init(voice: voice, profiles: profiles)) != nil {
                    known += 1
                    continue
                }
                guard let clip = project.excerpt(.init(transcript: transcript, speaker: speaker)) else {
                    insufficient += 1
                    continue
                }
                let ranked = groups.indices.filter {
                    !groups[$0].sources.contains(take.directory)
                }.map { ($0, groups[$0].similarity(voice)) }.sorted { $0.1 > $1.1 }
                let index: Int
                if let best = ranked.first, best.1 >= 0.86, ranked.count == 1 || best.1 - ranked[1].1 >= 0.06 {
                    index = best.0
                } else {
                    index = groups.count
                    let fields: Fields = ["name": speaker.name == "You" ? "" : speaker.name,
                        "title": take.title, "speakerID": speaker.id, "transcriptID": transcript.id.uuidString,
                        "directory": take.directory, "text": clip.text, "start": clip.request.start,
                        "duration": clip.request.duration]
                    groups.append(.init(item: fields))
                }
                groups[index].sources.insert(take.directory)
                if groups[index].samples.count < 8 { groups[index].samples.append(voice) }
            }
        }
        let results: [Fields] = groups.map { group in
            var item = group.item
            item["recordings"] = group.sources.count
            return item
        }
        return ["found": results, "known": known, "insufficient": insufficient, "scanned": scanned]
    }
}
