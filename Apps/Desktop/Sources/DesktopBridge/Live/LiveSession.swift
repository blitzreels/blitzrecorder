import BlitzRecorderEngine
import Foundation

final class LiveSession: @unchecked Sendable {
    static let shared = LiveSession(root: LiveTool.folder())

    private let queue = DispatchQueue(label: "blitz.live.session")
    private let recognition = DispatchQueue(label: "blitz.live.speech", qos: .utility)
    private let writer = DispatchQueue(label: "blitz.live.notes", qos: .utility)
    private let root: URL
    private var sessions = [URL: Meeting]()
    private var active: Meeting?

    private final class Meeting: @unchecked Sendable {
        let directory: URL
        let transcriber: LiveTranscription
        let readsScreen: Bool
        let listens: Bool
        var document: LiveDocument
        var tracks = [TranscriptWord.Source: LiveAudio]()
        var pending = 0
        var writing = false
        var asking = false
        var answer = ""
        var lastUpdate = 0.0
        var lastWords = 0
        var revision = UUID()
        var error: String?
        var model: Bool
        var finishing = false

        init(document: LiveDocument, options: Fields, root: URL) {
            directory = URL(fileURLWithPath: document.takeDirectory!, isDirectory: true)
            self.document = document
            transcriber = LiveTranscription(root: root, language: document.language ?? "auto",
                                             prompt: DesktopSpeech.prompt(options))
            readsScreen = options["readsScreen"] as? Bool == true
            listens = options["listens"] as? Bool == true
            model = LiveSession.hasModel
        }

        func save() {
            revision = UUID()
            do {
                try document.save(directory)
            } catch {
                self.error = error.localizedDescription
            }
        }

        func snapshot(_ request: Fields) throws -> Fields {
            var state: Fields = ["revision": revision.uuidString, "pending": pending, "listens": listens,
                                 "readsScreen": readsScreen, "writing": writing, "asking": asking,
                                 "answer": answer, "model": model, "finishing": finishing]
            state["error"] = error
            if request["revision"] as? String != revision.uuidString {
                let latestOnly = document.recording && request["complete"] as? Bool != true
                var view = document
                if latestOnly {
                    view.lines = Array(view.lines.suffix(180))
                    view.screenMoments = Array(view.screenMoments.suffix(12))
                }
                state["document"] = try DesktopBridge.object(view)
                if request["complete"] as? Bool == true { state["markdown"] = document.markdown }
            }
            return state
        }
    }

    init(root: URL) { self.root = root }

    static var hasModel: Bool {
        guard let response = try? SpeechModels.notes.handle(["action": "list"]),
              let items = response["models"] as? [Fields] else { return false }
        return items.first?["installed"] as? Bool == true
    }

    private func start(_ request: Fields) throws -> Fields {
        let folder = try directory(request)
        guard active == nil else { throw DesktopError.invalid("Finish the previous call before starting new notes.") }
        guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent(LiveDocument.filename).path) else {
            throw DesktopError.invalid("This recording already has notes.")
        }
        guard LiveDocument.hasRecordingMarker(folder) else {
            throw DesktopError.invalid("Start live notes with a new recording.")
        }
        let language = request["language"] as? String ?? "auto"
        guard (2...5).contains(language.count), language.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            throw DesktopError.invalid("Choose a transcription language.")
        }
        let document = LiveDocument(recording: true, language: language, takeDirectory: folder.path)
        let meeting = Meeting(document: document, options: request, root: root)
        try document.save(folder)
        sessions[folder] = meeting
        active = meeting
        return try meeting.snapshot(request)
    }

    private func directory(_ request: Fields) throws -> URL {
        guard let path = request["directory"] as? String, !path.isEmpty else { throw DesktopError.invalid("Select a recording.") }
        let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard LiveDocument.available(folder) else { throw DesktopError.invalid("This recording moved.") }
        return folder
    }

    private func meeting(_ request: Fields) throws -> Meeting {
        let folder = try directory(request)
        if let existing = sessions[folder] { return existing }
        guard var value = try LiveDocument.read(folder) else { throw DesktopError.invalid("No notes for this recording.") }
        value.recording = false
        let saved = Meeting(document: value, options: [:], root: root)
        sessions[folder] = saved
        return saved
    }

    func handle(_ request: Fields) throws -> Fields {
        try queue.sync {
            let action = request["action"] as? String
            if action == "start" { return try start(request) }
            if action == "ingest" {
                guard let current = active, current.listens else { return [:] }
                let packets: [LiveAudio.Packet] = try DesktopBridge.decode(request["audio"])
                guard packets.count <= 12 else { throw DesktopError.invalid("Too many live audio sources.") }
                for packet in packets {
                    var track = current.tracks[packet.source] ?? LiveAudio(source: packet.source)
                    let windows = try track.receive(packet)
                    current.tracks[packet.source] = track
                    enqueue((current, windows))
                }
                return [:]
            }
            let current = try meeting(request)
            switch action {
            case "read":
                current.model = Self.hasModel
            case "mark", "glance":
                guard current === active else { throw DesktopError.invalid("This recording has ended.") }
                if try current.document.observe((request, current.readsScreen)) { current.save() }
            case "end":
                guard current === active else { return try current.snapshot(request) }
                active = nil
                current.finishing = true
                current.document.recording = false
                current.save()
                for var track in current.tracks.values { enqueue((current, track.drain())) }
                current.tracks = [:]
                advance(current)
            case "ask", "update":
                current.model = Self.hasModel
                guard current.model else { throw DesktopError.invalid("Download the notes model in Settings › Transcription.") }
                guard !current.asking && !current.writing && !current.finishing else {
                    throw DesktopError.invalid("Wait for the current notes to finish.")
                }
                let text = (request["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard action != "ask" || (1...1200).contains(text.count) else { throw DesktopError.invalid("Enter a question.") }
                generate((current, action == "ask" ? text : nil))
            default: throw DesktopError.invalid("Unknown live notes request.")
            }
            if sessions.count > 6 {
                sessions = sessions.filter {
                    let session = $0.value
                    return session === current || session === active || session.asking || session.writing || session.finishing
                }
            }
            return try current.snapshot(request)
        }
    }

    private func enqueue(_ job: (meeting: Meeting, windows: [LiveAudio.Window])) {
        let current = job.meeting
        for window in job.windows {
            guard current.pending < 16 else {
                current.error = "Live transcription fell behind. Transcribe the saved recording for all the words."
                break
            }
            current.pending += 1
            recognition.async { [self] in
                let result = Result { try current.transcriber.recognize(window) }
                queue.async { [self] in
                    current.pending -= 1
                    switch result {
                    case .success(let lines):
                        if !lines.isEmpty {
                            current.document.append(lines)
                            current.save()
                        }
                    case .failure(let error): current.error = error.localizedDescription
                    }
                    advance(current)
                }
            }
        }
    }

    private func advance(_ current: Meeting) {
        guard current.pending == 0, !current.asking, !current.writing else { return }
        if current.finishing {
            current.finishing = false
            current.document.nameMarks()
            current.save()
            if current.model && (!current.document.lines.isEmpty || !current.document.screenMoments.isEmpty) {
                generate((current, nil))
            }
        } else if current.document.recording && current.model,
                  let time = current.document.lines.last?.end,
                  time - current.lastUpdate >= (current.lastUpdate == 0 ? 30 : 120),
                  wordCount(current.document) - current.lastWords >= 40 {
            generate((current, nil))
        }
    }

    private func wordCount(_ document: LiveDocument) -> Int {
        document.lines.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    private func generate(_ job: (meeting: Meeting, question: String?)) {
        let current = job.meeting
        current.error = nil
        let document = current.document
        if job.question != nil {
            current.asking = true
            current.answer = ""
        } else {
            current.writing = true
            current.lastUpdate = document.lines.last?.end ?? 0
            current.lastWords = wordCount(document)
        }
        writer.async { [self] in
            let result = Result {
                try LiveWriter.write(.init(document: document, question: job.question,
                                           executable: LiveWriter.executable, model: try LiveWriter.model(),
                                           progress: { partial in
                    self.queue.async { current.answer = partial }
                }))
            }
            queue.async { [self] in
                current.asking = false
                current.writing = false
                switch result {
                case .success(.answer(let text)): current.answer = text
                case .success(.notes(let notes)):
                    if document.recording { current.document.notes = notes }
                    else { current.document.recap = notes }
                    current.save()
                case .failure(let error): current.error = error.localizedDescription
                }
                advance(current)
            }
        }
    }
}
