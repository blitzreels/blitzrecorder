import CModelDigest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SpeechModel: Equatable, Sendable {
    let id: String
    let name: String
    let detail: String
    let filename: String
    let size: Int64
    let digest: String

    static let models: [Self] = [
        .init(id: "whisperMedium", name: "Whisper Medium",
              detail: "Clearer speech recognition with language selection.",
              filename: "ggml-medium-q5_0.bin", size: 539212467,
              digest: "19fea4b380c3a618ec4723c3eef2eb785ffba0d0538cf43f8f235e7b3b34220f"),
        .init(id: "whisperLargeTurbo", name: "Whisper Large Turbo",
              detail: "More accurate on calls, with a faster pass than Large.",
              filename: "ggml-large-v3-turbo-q5_0.bin", size: 574041195,
              digest: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
        .init(id: "whisperLarge", name: "Whisper Large",
              detail: "The largest model for long calls. Takes the most memory and time.",
              filename: "ggml-large-v3-q5_0.bin", size: 1081140203,
              digest: "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1")
    ]

    static let notes = Self(id: "localNotes", name: "Qwen2.5 1.5B Instruct",
        detail: "Write summaries, decisions and follow-up drafts on this computer.",
        filename: "qwen2.5-1.5b-instruct-q4_k_m.gguf", size: 1117320736,
        digest: "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e")

    var url: URL {
        let project = self == Self.notes ? "Qwen/Qwen2.5-1.5B-Instruct-GGUF" : "ggerganov/whisper.cpp"
        return URL(string: "https://huggingface.co/" + project + "/resolve/main/" + filename)!
    }

    func available(_ file: URL) -> Bool {
        guard let values = try? FileManager.default.attributesOfItem(atPath: file.path),
              values[.type] as? FileAttributeType == .typeRegular,
              let bytes = values[.size] as? NSNumber else { return false }
        return bytes.int64Value == size
    }

    func verify(_ file: URL) throws {
        guard available(file),
              file.path.withCString({ path in digest.withCString { br_model_matches_sha256(path, $0) != 0 } }) else {
            throw DesktopError.invalid("The downloaded model did not match the expected file. Download it again.")
        }
    }
}

final class SpeechModels: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = SpeechModels(folder: storage)
    static let notes = SpeechModels(folder: storage.deletingLastPathComponent().appendingPathComponent("Notes"),
                                    models: [.notes])
    static var storage: URL {
        if let location = ProcessInfo.processInfo.environment["BR_TEST_BACKGROUND_FOLDER"], !location.isEmpty {
            return URL(fileURLWithPath: location, isDirectory: true).deletingLastPathComponent().appendingPathComponent("Speech")
        }
        let manager = FileManager.default
        #if os(Windows)
        let base = ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        let base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        #endif
        return (base ?? manager.homeDirectoryForCurrentUser)
            .appendingPathComponent("BlitzRecorder", isDirectory: true)
            .appendingPathComponent("Speech", isDirectory: true)
    }

    private struct Download {
        let model: SpeechModel
        let task: URLSessionDownloadTask
        var bytes: Int64 = 0
        var checking = false
    }

    private let lock = NSLock()
    private let folder: URL
    private let manager = FileManager.default
    private var current: Download?
    private var failure: (model: String, message: String)?
    private var verified: [String: Date] = [:]
    private let registered: [SpeechModel]

    init(folder: URL, models: [SpeechModel] = SpeechModel.models) {
        self.folder = folder
        self.registered = models
    }

    private func configured(_ request: Fields) throws -> SpeechModel {
        guard let name = request["model"] as? String, let model = registered.first(where: { $0.id == name }) else {
            throw DesktopError.invalid("Choose a supported speech model.")
        }
        return model
    }

    private func file(_ model: SpeechModel) -> URL {
        folder.appendingPathComponent(model.filename)
    }

    private func begin(_ model: SpeechModel) throws {
        guard current == nil else { throw DesktopError.invalid("Wait for the current model or cancel its download.") }
        guard !model.available(file(model)) else { return }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard try manager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw DesktopError.invalid("Check the speech models folder.")
        }
        var request = URLRequest(url: model.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 7200
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: request)
        current = Download(model: model, task: task)
        failure = nil
        task.resume()
        session.finishTasksAndInvalidate()
    }

    private func remove(_ model: SpeechModel) throws {
        guard current?.model != model else { throw DesktopError.invalid("Cancel the download before removing this model.") }
        let target = file(model)
        if manager.fileExists(atPath: target.path) {
            guard try manager.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType == .typeRegular else {
                throw DesktopError.invalid("Check the speech model file.")
            }
            try manager.removeItem(at: target)
        }
        verified.removeValue(forKey: model.id)
        if failure?.model == model.id { failure = nil }
    }

    private func status(_ model: SpeechModel) -> Fields {
        var item: Fields = ["id": model.id, "name": model.name, "detail": model.detail,
                            "bytes": model.size, "installed": model.available(file(model))]
        item["damaged"] = manager.fileExists(atPath: file(model).path) && !model.available(file(model))
        if let download = current, download.model == model {
            item["received"] = download.bytes
            item["checking"] = download.checking
        }
        if failure?.model == model.id { item["error"] = failure?.message }
        return item
    }

    func handle(_ request: Fields) throws -> Fields {
        lock.lock()
        defer { lock.unlock() }
        switch request["action"] as? String {
        case "list": break
        case "install": try begin(configured(request))
        case "remove": try remove(configured(request))
        case "cancel":
            guard let job = current, job.model == (try configured(request)) else { break }
            current = nil
            job.task.cancel()
        default: throw DesktopError.invalid("Unknown speech model operation.")
        }
        return ["models": registered.map(status)]
    }

    func plan(_ request: Fields) throws -> Fields {
        let prompt = DesktopSpeech.prompt(request)
        guard let selected = request["model"] as? String, selected != "base" else { return ["prompt": prompt] }
        let model = try configured(request)
        let target = file(model)
        lock.lock()
        defer { lock.unlock() }
        guard model.available(target) else {
            if model == .notes { throw DesktopError.invalid("Download the notes model in Settings › Transcription.") }
            throw DesktopError.invalid("Download the selected model or choose Whisper Base in Settings.")
        }
        let attributes = try manager.attributesOfItem(atPath: target.path)
        let modified = attributes[.modificationDate] as? Date
        if modified == nil || verified[model.id] != modified {
            try model.verify(target)
            verified[model.id] = modified
        }
        return ["prompt": prompt, "modelPath": target.path]
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let host = request.url?.host?.lowercased() ?? ""
        let allowed = host == "huggingface.co" || host.hasSuffix(".huggingface.co") || host.hasSuffix(".hf.co")
        completionHandler(allowed && request.url?.scheme == "https" ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard let job = current, job.task === downloadTask else { return }
        if totalBytesWritten > job.model.size || totalBytesExpectedToWrite > job.model.size {
            failure = (job.model.id, "The model download exceeded its expected size.")
            current = nil
            downloadTask.cancel()
            return
        }
        current?.bytes = totalBytesWritten
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        guard let job = current, job.task === downloadTask else { lock.unlock(); return }
        current?.checking = true
        lock.unlock()
        let verification = Result<Void, Error> {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
                throw DesktopError.invalid("Could not download the model. Check the connection and try again.")
            }
            try job.model.verify(location)
        }
        lock.lock()
        defer { lock.unlock() }
        guard current?.task === downloadTask else { return }
        defer { current = nil }
        do {
            try verification.get()
            let target = file(job.model)
            if !job.model.available(target) {
                let staged = folder.appendingPathComponent(".download-" + UUID().uuidString)
                defer { try? manager.removeItem(at: staged) }
                try manager.moveItem(at: location, to: staged)
                guard !manager.fileExists(atPath: target.path) else {
                    throw DesktopError.invalid("Remove the old model and try the download again.")
                }
                try manager.moveItem(at: staged, to: target)
                verified[job.model.id] = try manager.attributesOfItem(atPath: target.path)[.modificationDate] as? Date
            }
        } catch {
            failure = (job.model.id, error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        guard let job = current, job.task === task else { return }
        failure = (job.model.id, "Could not download the model. Check your connection and free space, then try again.")
        current = nil
    }
}
