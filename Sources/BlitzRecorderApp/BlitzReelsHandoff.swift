import AppKit
import AVFoundation
import CryptoKit
import Observation

struct BlitzReelsUploadInit: Decodable { let upload_url: URL; let storage_key: String }
struct BlitzReelsUploadResult: Decodable { let id: String; let processing_status: String }

struct BlitzReelsHandoffRecord: Codable {
    let fingerprint: String
    let organizationID: String
    let userID: String
    let origin: String
    let storageKey: String
    let idempotencyKey: String
    let fileName: String
    var uploaded: Bool
    var assetID: String?
    /// Bytes sent, which differ from the export's size when a MOV went up as an MP4.
    var uploadedBytes: Int64?
    /// The export this upload came from, so its row can say it is in BlitzReels without hashing it again.
    var sourcePath: String? = nil
    /// When BlitzReels saved it. An export rewritten after this is a new file.
    var sentAt: Date? = nil
}

/// The step a connection or a send is at, so every BlitzReels surface shows the same state.
enum BlitzReelsHandoffPhase: Equatable {
    case idle, connecting, disconnecting, preparing, uploading, saving, sent, cancelled
    /// Signing in or reading the account failed.
    case connectionFailed
    /// A send failed. Sending again picks up where it stopped.
    case failed
}

struct BlitzReelsSendRequest {
    let fileURL: URL
    let project: RecordingProject
    let settings: RecordingSettings
}

enum BlitzReelsExportFiles {
    /// BlitzReels takes MP4; a MOV export is repackaged as MP4 on the way, without re-encoding.
    static let sendableExtensions: Set<String> = ["mp4", "mov"]

    /// Repackages a MOV export as an MP4 next to it, keeping its video and sound as they are.
    static func repackagedAsMP4(_ url: URL) async throws -> URL {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("blitzreels-\(UUID().uuidString).mp4")
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: url), presetName: AVAssetExportPresetPassthrough) else {
            throw BlitzReelsHandoffError.movNotRepackable
        }
        do {
            try await session.export(to: output, as: .mp4)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: output)
            CaptureLog.note("BlitzReels: repackaging \(url.lastPathComponent) as MP4 failed: \(error)")
            throw BlitzReelsHandoffError.movNotRepackable
        }
        return output
    }

    static func files(_ project: RecordingProject) -> [URL] {
        let paths = project.exports.sorted { $0.createdAt > $1.createdAt }.map(\.path)
            + (project.finalVideoPath.map { [$0] } ?? [])
        let sourcePaths = Set(project.sources.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        var seen = Set<String>()
        return paths.compactMap { path in
            let url = URL(fileURLWithPath: path)
            guard sendableExtensions.contains(url.pathExtension.lowercased()), !sourcePaths.contains(url.standardizedFileURL.path),
                  seen.insert(url.standardizedFileURL.path).inserted,
                  FileManager.default.isReadableFile(atPath: path) else { return nil }
            return url
        }
    }

    static func receipts(takeDirectoryPath: String) -> [BlitzReelsHandoffRecord] {
        let url = URL(fileURLWithPath: takeDirectoryPath).appendingPathComponent("blitzreels-exports.json")
        return (try? JSONDecoder().decode([BlitzReelsHandoffRecord].self, from: Data(contentsOf: url))) ?? []
    }

    struct SentLookup {
        let fileURL: URL
        let receipts: [BlitzReelsHandoffRecord]
    }

    /// The upload that put this export in BlitzReels, if any. Receipts written before the path was kept are
    /// matched by name, and an export rewritten after it was sent no longer counts.
    static func sent(_ lookup: SentLookup) -> BlitzReelsHandoffRecord? {
        let path = lookup.fileURL.path
        let stem = lookup.fileURL.deletingPathExtension().lastPathComponent
        let modified = (try? lookup.fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return lookup.receipts.last { record in
            guard record.assetID != nil else { return false }
            let sameFile = record.sourcePath.map { $0 == path }
                ?? (URL(fileURLWithPath: record.fileName).deletingPathExtension().lastPathComponent == stem)
            guard sameFile else { return false }
            guard let sentAt = record.sentAt, let modified else { return true }
            return modified <= sentAt.addingTimeInterval(1)
        }
    }

    static func fingerprint(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
@Observable
final class BlitzReelsHandoffController {
    static let shared = BlitzReelsHandoffController()
    let connection = BlitzReelsConnection(client: .configured)
    private(set) var projectID: UUID?
    private(set) var selectedExportURL: URL?
    private(set) var status = ""
    private(set) var isWorking = false
    private(set) var phase = BlitzReelsHandoffPhase.idle
    private(set) var progress: Double?
    /// Size of the file being uploaded, known while `phase` is `.uploading`.
    private(set) var uploadByteCount: Int64?
    private(set) var createURL: URL?
    private(set) var upgradeURL: URL?
    private(set) var setupURL: URL?
    @ObservationIgnored private var task: Task<Void, Never>?

    func selectExport(_ request: BlitzReelsSendRequest) {
        guard !isWorking else { return }
        if projectID != request.project.id || selectedExportURL != request.fileURL {
            createURL = nil
            status = ""
            phase = .idle
        }
        projectID = request.project.id
        selectedExportURL = request.fileURL
    }

    func cancel() { task?.cancel() }

    func selectWorkspace(_ id: String) {
        guard !isWorking else { return }
        connection.selectWorkspace(id)
        createURL = nil
        status = ""
        phase = .idle
    }

    func connect() {
        guard !isWorking else { return }
        phase = .connecting
        perform {
            self.status = "Sign in through your browser to connect BlitzReels."
            try await self.connection.connect()
            self.status = "Connected. Choose a workspace and send your video."
            self.phase = .idle
        }
    }

    func restoreConnection() async {
        guard !isWorking, connection.hasCredential else { return }
        let wasBlocked = setupURL != nil || phase == .connectionFailed
        do {
            try await connection.reload()
            guard !isWorking else { return }
            setupURL = nil
            if wasBlocked {
                status = ""
                phase = .idle
            }
        } catch {
            CaptureLog.note("BlitzReels: restoring the connection failed: \(BlitzReelsHandoffError.logDescription(error))")
            guard !isWorking else { return }
            if case BlitzReelsHandoffError.accountSetup = error {
                setupURL = connection.client.origin.appendingPathComponent("dashboard/onboarding")
            }
            status = error.localizedDescription
            phase = .connectionFailed
        }
    }

    func disconnect() {
        guard !isWorking else { return }
        phase = .disconnecting
        perform {
            self.status = "Disconnecting…"
            try await self.connection.disconnect()
            self.createURL = nil
            self.status = "Disconnected from BlitzReels."
            self.phase = .idle
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        upgradeURL = nil
        setupURL = nil
        task = Task {
            defer { isWorking = false; progress = nil; uploadByteCount = nil; task = nil }
            do { try await operation() }
            catch is CancellationError {
                status = "Cancelled. Your exported video is still on this Mac."
                phase = .cancelled
            }
            catch let error as URLError where error.code == .cancelled {
                status = "Cancelled. Your exported video is still on this Mac."
                phase = .cancelled
            }
            catch {
                phase = phase == .connecting || phase == .disconnecting ? .connectionFailed : .failed
                CaptureLog.note("BlitzReels: \(BlitzReelsHandoffError.logDescription(error))")
                if case BlitzReelsHandoffError.accountSetup = error {
                    setupURL = connection.client.origin.appendingPathComponent("dashboard/onboarding")
                }
                if case BlitzReelsHandoffError.planAccess = error,
                   let id = connection.selectedWorkspaceID {
                    upgradeURL = connection.client.origin.appendingPathComponent("dashboard/workspaces/\(id)/billing")
                }
                status = error.localizedDescription
            }
        }
    }

    func send(_ request: BlitzReelsSendRequest) {
        guard !isWorking else { return }
        selectExport(request)
        createURL = nil
        status = "Preparing \(request.fileURL.lastPathComponent)…"
        phase = .preparing
        perform { try await self.upload(request) }
    }

    private static let maximumUploadBytes: Int64 = 5 * 1024 * 1024 * 1024

    private func upload(_ request: BlitzReelsSendRequest) async throws {
        guard BlitzReelsExportFiles.sendableExtensions.contains(request.fileURL.pathExtension.lowercased()),
              BlitzReelsExportFiles.files(request.project).contains(request.fileURL) else {
            throw BlitzReelsHandoffError.exportRequired
        }
        let access = try TakeFileStore().prepareOutputDirectory(settings: request.settings)
        defer { access.stop() }
        let scoped = request.fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { request.fileURL.stopAccessingSecurityScopedResource() } }
        let sourceSize = Int64(try request.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard sourceSize > 0 && sourceSize <= Self.maximumUploadBytes else { throw BlitzReelsHandoffError.fileSize }
        let chosenWorkspace = connection.selectedWorkspaceID
        try await connection.reload()
        guard let workspace = connection.selectedWorkspace,
              let userID = connection.account?.user.id,
              chosenWorkspace == workspace.id else { throw BlitzReelsHandoffError.workspaceAccess }
        status = "Preparing \(request.fileURL.lastPathComponent)…"
        let hashTask = Task.detached { try BlitzReelsExportFiles.fingerprint(request.fileURL) }
        let fingerprint = try await withTaskCancellationHandler { try await hashTask.value } onCancel: { hashTask.cancel() }
        try Task.checkCancellation()
        let receiptURL = URL(fileURLWithPath: request.project.takeDirectoryPath).appendingPathComponent("blitzreels-exports.json")
        var receipts = (try? JSONDecoder().decode([BlitzReelsHandoffRecord].self, from: Data(contentsOf: receiptURL))) ?? []
        let origin = connection.client.origin.absoluteString
        var receipt = receipts.first {
            $0.fingerprint == fingerprint && $0.organizationID == workspace.id && $0.userID == userID && $0.origin == origin
        }

        func save(_ saved: BlitzReelsHandoffRecord) throws {
            var record = saved
            record.sourcePath = request.fileURL.path
            if record.assetID != nil, record.sentAt == nil { record.sentAt = Date() }
            receipts.removeAll {
                $0.fingerprint == fingerprint && $0.organizationID == workspace.id && $0.userID == userID && $0.origin == origin
            }
            receipts.append(record)
            try JSONEncoder().encode(receipts).write(to: receiptURL, options: .atomic)
        }

        if let id = receipt?.assetID {
            do {
                let _: BlitzReelsUploadResult = try await connection.send(.init(
                    path: "api/blitzrecorder/media/\(id)?organization_id=\(workspace.id)", method: "GET", key: nil, body: nil
                ))
                if receipt?.sourcePath != request.fileURL.path { try save(receipt!) }
                finish(.init(assetID: id, organizationID: workspace.id))
                return
            } catch BlitzReelsHandoffError.missingAsset {
                receipt = nil
            }
        }

        let name = receipt?.fileName ?? (String(request.fileURL.deletingPathExtension().lastPathComponent.prefix(190)) + ".mp4")
        let identity = receipt?.idempotencyKey ?? "recorder-\(UUID().uuidString)"
        if receipt?.uploaded != true {
            var uploadURL = request.fileURL
            if request.fileURL.pathExtension.lowercased() != "mp4" {
                status = "Making an MP4 of \(request.fileURL.lastPathComponent)…"
                uploadURL = try await BlitzReelsExportFiles.repackagedAsMP4(request.fileURL)
            }
            defer { if uploadURL != request.fileURL { try? FileManager.default.removeItem(at: uploadURL) } }
            let size = Int64(try uploadURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard size > 0 && size <= Self.maximumUploadBytes else { throw BlitzReelsHandoffError.fileSize }
            status = "Preparing upload to \(workspace.name)…"
            let upload: BlitzReelsUploadInit = try await connection.send(.init(
                path: "api/blitzrecorder/media/upload/init", method: "POST", key: nil,
                body: ["organization_id": workspace.id, "file_name": name, "content_type": "video/mp4", "file_size_bytes": size],
                idempotencyKey: identity
            ))
            guard upload.upload_url.scheme == "https"
                || (upload.upload_url.hasLocalDevelopmentHost && connection.client.origin.hasLocalDevelopmentHost) else {
                throw BlitzReelsHandoffError.invalidResponse
            }
            receipt = .init(fingerprint: fingerprint, organizationID: workspace.id, userID: userID, origin: origin,
                            storageKey: upload.storage_key, idempotencyKey: identity, fileName: name, uploaded: false,
                            assetID: nil, uploadedBytes: size)
            try save(receipt!)
            status = "Uploading \(name)…"
            uploadByteCount = size
            progress = 0
            phase = .uploading
            var put = URLRequest(url: upload.upload_url)
            put.httpMethod = "PUT"
            put.timeoutInterval = 3600
            put.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
            let delegate = BlitzReelsUploadProgress { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.phase == .uploading else { return }
                    self.progress = fraction
                }
            }
            let (data, response) = try await connection.client.session.upload(for: put, fromFile: uploadURL, delegate: delegate)
            try BlitzReelsHTTPClient.validate(.init(data: data, response: response))
            receipt!.uploaded = true
            try save(receipt!)
        }
        try Task.checkCancellation()
        phase = .saving
        status = "Saving your video in BlitzReels…"
        let result: BlitzReelsUploadResult = try await connection.send(.init(
            path: "api/blitzrecorder/media/upload/finalize", method: "POST", key: nil,
            body: ["organization_id": workspace.id, "storage_key": receipt!.storageKey,
                   "file_name": name, "content_type": "video/mp4",
                   "file_size_bytes": receipt!.uploadedBytes ?? sourceSize],
            idempotencyKey: identity
        ))
        receipt!.assetID = result.id
        try save(receipt!)
        try Task.checkCancellation()
        finish(.init(assetID: result.id, organizationID: workspace.id))
    }

    private func finish(_ request: BlitzReelsHTTPClient.CreateURLRequest) {
        let url = connection.client.createURL(request)
        createURL = url
        phase = .sent
        status = "Uploaded. Choose captions and optional B-roll in BlitzReels."
        NSWorkspace.shared.open(url)
    }
}

private final class BlitzReelsUploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let update: @Sendable (Double) -> Void
    init(update: @escaping @Sendable (Double) -> Void) { self.update = update }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        update(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}

enum BlitzReelsHandoffError: LocalizedError {
    case invalidResponse, signInAgain, workspaceAccess, rateLimited, keychain, fileAccess, fileSize, authorization
    case exportRequired, missingAsset, unknownClient, movNotRepackable
    case planAccess(String), accountSetup(String), server(String)

    /// A log line for a failed send. Network errors keep only their code, since they carry the signed upload link.
    static func logDescription(_ error: Error) -> String {
        if let error = error as? URLError { return "network error \(error.code.rawValue)" }
        return String(describing: error)
    }

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "BlitzReels returned an unexpected response. Try again."
        case .signInAgain: "Your BlitzReels connection expired. Connect again to continue."
        case .workspaceAccess: "Choose a workspace you can access before sending this export."
        case .rateLimited: "BlitzReels is busy. Try again in a moment."
        case .keychain: "The connection could not be saved securely in Keychain."
        case .fileAccess: "This file is no longer accessible. Export it again to a folder BlitzRecorder can access."
        case .fileSize: "Choose a video up to 5 GB. Export a smaller version for larger videos."
        case .authorization: "BlitzReels sign-in could not be completed. Connect again to retry."
        case .exportRequired: "Export your video first, then send that export to BlitzReels."
        case .missingAsset: "This uploaded video is no longer available. Send the export again."
        case .unknownClient: "BlitzReels no longer knows this Mac. Connect again to continue."
        case .movNotRepackable: "This MOV can't be sent as it is. Export it as an MP4, then send that file."
        case .planAccess(let message), .accountSetup(let message), .server(let message): message
        }
    }
}
