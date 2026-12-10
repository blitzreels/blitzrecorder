import Foundation

actor SpeakerVoiceStore {
    static let shared = SpeakerVoiceStore(url: FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
    )[0].appendingPathComponent("BlitzRecorder/SpeakerVoices.json"))

    let url: URL

    init(url: URL) {
        self.url = url
    }

    func profiles() throws -> [SavedSpeakerVoice] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([SavedSpeakerVoice].self, from: Data(contentsOf: url))
    }

    struct RememberRequest: Sendable {
        let name: String
        let voice: SpeakerVoice
        let profileID: UUID?
    }

    func remember(_ request: RememberRequest) throws -> UUID {
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "You", request.voice.isUsable else {
            throw VoiceMemoryError.insufficientSpeech
        }
        var saved = try profiles()
        let id: UUID
        if let index = saved.firstIndex(where: { $0.id == request.profileID }) {
            id = saved[index].id
            saved[index].name = name
            if !saved[index].samples.contains(request.voice) {
                saved[index].samples.append(request.voice)
                saved[index].samples = Array(saved[index].samples.suffix(5))
            }
        } else {
            id = UUID()
            saved.append(.init(id: id, name: name, samples: [request.voice]))
        }
        try write(saved)
        return id
    }

    func forget(_ id: UUID) throws {
        let saved = try profiles()
        let preview = saved.first { $0.id == id }?.preview
        try write(saved.filter { $0.id != id })
        if let preview { try? FileManager.default.removeItem(at: previewURL(preview)) }
    }

    func write(_ profiles: [SavedSpeakerVoice]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(profiles).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    enum VoiceMemoryError: LocalizedError {
        case insufficientSpeech

        var errorDescription: String? {
            "Enter a name and run Fix speakers to collect at least three seconds of this voice."
        }
    }
}
