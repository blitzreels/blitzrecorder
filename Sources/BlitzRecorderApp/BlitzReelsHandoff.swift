import AppKit
import AVFoundation
import CryptoKit
import Observation

struct BlitzReelsUploadInit: Decodable { let upload_url: URL; let storage_key: String }
struct BlitzReelsUploadResult: Decodable { let id: String; let processing_status: String }

/// The step a connection or a send is at, so every BlitzReels surface shows the same state.
enum BlitzReelsHandoffPhase: Equatable {
    case idle, connecting, disconnecting, exporting, preparing, uploading, saving, sent, cancelled
    /// Signing in or reading the account failed.
    case connectionFailed
    /// A send failed. Sending again picks up where it stopped.
    case failed
}

enum BlitzReelsDeliveryMode: String, CaseIterable {
    case project, video

    var title: String { self == .project ? "Editable project" : "Finished video" }
    var symbol: String { self == .project ? "square.stack.3d.up" : "play.rectangle" }
}

struct BlitzReelsDeliveryPreferences {
    let defaults: UserDefaults
    let destination: BlitzReelsReceiptDestination

    private var key: String { "BlitzReels.delivery.\(destination.origin).\(destination.userID)" }

    var mode: BlitzReelsDeliveryMode {
        get { defaults.string(forKey: key).flatMap(BlitzReelsDeliveryMode.init) ?? .project }
        nonmutating set { defaults.set(newValue.rawValue, forKey: key) }
    }

    var look: BlitzReelsHandoffStyleChoice {
        get { defaults.string(forKey: key + ".look").flatMap(BlitzReelsHandoffStyleChoice.init) ?? .asEdited }
        nonmutating set { defaults.set(newValue.rawValue, forKey: key + ".look") }
    }
}

struct BlitzReelsSendRequest {
    let fileURL: URL
    let project: RecordingProject
    let settings: RecordingSettings
}

struct BlitzReelsOriginalLayersRequest {
    let project: RecordingProject
    let settings: RecordingSettings
    let framingPreset: BlitzReelsHandoffFramingPreset
    let autoLookID: String?

    init(
        project: RecordingProject,
        settings: RecordingSettings,
        framingPreset: BlitzReelsHandoffFramingPreset = .asEdited,
        autoLookID: String? = nil
    ) {
        self.project = project
        self.settings = settings
        self.framingPreset = framingPreset
        self.autoLookID = autoLookID
    }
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
    static let shared = BlitzReelsHandoffController(connection: BlitzReelsConnection(client: .configured))
    let connection: BlitzReelsConnection

    init(connection: BlitzReelsConnection) {
        self.connection = connection
    }

    private(set) var projectID: UUID?
    private(set) var selectedExportURL: URL?
    private(set) var transfer: Transfer?
    private var exportState: EditorExportState?
    var includesExport: Bool { exportState != nil }

    struct Transfer {
        let projectID: UUID
        let title: String
        let workspace: String
        let destination: BlitzReelsReceiptDestination
        let mode: BlitzReelsDeliveryMode
        let revision: Int
        let look: BlitzReelsHandoffStyleChoice
    }

    struct ExportRequest {
        let project: RecordingProject
        let state: EditorExportState
        let render: @MainActor () async throws -> BlitzReelsSendRequest
    }

    var fraction: Double? {
        switch phase {
        case .exporting: exportState?.exportProgress
        case .uploading: progress
        default: nil
        }
    }

    var preferences: BlitzReelsDeliveryPreferences? {
        connection.receiptDestination.map { .init(defaults: .standard, destination: $0) }
    }

    func dismissTransfer() {
        guard !isWorking else { return }
        transfer = nil
        requestedExport = nil
        selectedExportURL = nil
        completedUpload = nil
        status = ""
        phase = .idle
        upgradeURL = nil
        setupURL = nil
    }

    private func startTransfer(_ item: Transfer) {
        requestedExport = nil
        transfer = item
        projectID = item.projectID
        selectedExportURL = nil
        completedUpload = nil
        progress = nil
        uploadByteCount = nil
    }

    func exportAndSend(_ request: ExportRequest) {
        guard !isWorking, let destination = connection.receiptDestination,
              let workspace = connection.selectedWorkspace else { return }
        startTransfer(.init(projectID: request.project.id, title: request.project.displayTitle,
                            workspace: workspace.name, destination: destination, mode: .video,
                            revision: request.project.editRevision, look: .asEdited))
        exportState = request.state
        phase = .exporting
        status = "Exporting the current edit…"
        perform {
            try Task.checkCancellation()
            let video = try await request.render()
            try Task.checkCancellation()
            guard video.project.id == request.project.id, self.connection.receiptDestination == destination else {
                throw BlitzReelsHandoffError.workspaceAccess
            }
            self.selectedExportURL = video.fileURL
            self.phase = .preparing
            try await self.upload(video)
        }
    }
    private(set) var status = ""
    private(set) var isWorking = false
    private(set) var phase = BlitzReelsHandoffPhase.idle
    private(set) var progress: Double?
    /// Size of the file being uploaded, known while `phase` is `.uploading`.
    private(set) var uploadByteCount: Int64?
    private var completedUpload: (destination: BlitzReelsReceiptDestination, url: URL)?
    var createURL: URL? {
        guard let completedUpload, completedUpload.destination == connection.receiptDestination else { return nil }
        return completedUpload.url
    }
    private(set) var upgradeURL: URL?
    private(set) var setupURL: URL?
    @ObservationIgnored private var task: Task<Void, Never>?

    private(set) var requestedExport: URL?

    func consumeRequestedExport(_ id: UUID) -> URL? {
        guard projectID == id else { return nil }
        defer { requestedExport = nil }
        return requestedExport
    }

    func selectExport(_ request: BlitzReelsSendRequest) {
        guard !isWorking else { return }
        if projectID != request.project.id || selectedExportURL != request.fileURL {
            dismissTransfer()
        }
        requestedExport = request.fileURL
        projectID = request.project.id
        selectedExportURL = request.fileURL
    }

    func cancel() {
        task?.cancel()
    }

    func selectWorkspace(_ id: String) {
        guard !isWorking else { return }
        dismissTransfer()
        connection.selectWorkspace(id)
    }

    func connect() {
        guard !isWorking else { return }
        dismissTransfer()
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
        let wasBlocked = setupURL != nil || upgradeURL != nil || phase == .connectionFailed
        do {
            try await connection.reload()
            guard !isWorking else { return }
            setupURL = nil
            upgradeURL = nil
            if wasBlocked && phase == .connectionFailed {
                status = ""
                phase = .idle
            }
        } catch {
            CaptureLog.note("BlitzReels: restoring the connection failed: \(BlitzReelsHandoffError.logDescription(error))")
            guard !isWorking else { return }
            if case BlitzReelsHandoffError.accountSetup = error {
                setupURL = connection.client.origin.appendingPathComponent("dashboard/onboarding")
            }
            if transfer == nil || connection.account == nil {
                status = error.localizedDescription
                phase = .connectionFailed
            }
        }
    }

    func disconnect() {
        guard !isWorking else { return }
        dismissTransfer()
        phase = .disconnecting
        perform {
            self.status = "Disconnecting…"
            try await self.connection.disconnect()
            self.completedUpload = nil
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
            defer {
                isWorking = false
                progress = nil
                uploadByteCount = nil
                exportState = nil
                task = nil
                if phase == .cancelled { transfer = nil }
            }
            do {
                try Task.checkCancellation()
                try await operation()
            }
            catch is CancellationError {
                status = "Cancelled. Your files are still on this Mac."
                phase = .cancelled
            }
            catch let error as URLError where error.code == .cancelled {
                status = "Cancelled. Your files are still on this Mac."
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
        guard !isWorking, let destination = connection.receiptDestination,
              let workspace = connection.selectedWorkspace else { return }
        startTransfer(.init(projectID: request.project.id, title: request.project.displayTitle,
                            workspace: workspace.name, destination: destination, mode: .video,
                            revision: request.project.editRevision, look: .asEdited))
        selectedExportURL = request.fileURL
        status = "Preparing \(request.fileURL.lastPathComponent)…"
        phase = .preparing
        perform { try await self.upload(request) }
    }

    /// Uploads the project's original video & audio source tracks directly (passthrough-repackaged, zero re-encode)
    /// and creates a multi-layer BlitzReels project preserving all local cuts, scenes, crops, and transcript.
    func sendOriginalLayers(_ request: BlitzReelsOriginalLayersRequest) {
        guard !isWorking, let destination = connection.receiptDestination,
              let workspace = connection.selectedWorkspace else { return }
        startTransfer(.init(projectID: request.project.id, title: request.project.displayTitle,
                            workspace: workspace.name, destination: destination, mode: .project,
                            revision: request.project.editRevision,
                            look: request.framingPreset == .asEdited ? .asEdited : .houseStyle))
        status = "Preparing original layers…"
        phase = .preparing
        perform { try await self.uploadOriginalLayers(request) }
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
        try await connection.reload()
        guard let workspace = connection.selectedWorkspace,
              let destination = connection.receiptDestination,
              transfer?.destination == destination else { throw BlitzReelsHandoffError.workspaceAccess }
        status = "Preparing \(request.fileURL.lastPathComponent)…"
        let hashTask = Task.detached { try BlitzReelsExportFiles.fingerprint(request.fileURL) }
        let fingerprint = try await withTaskCancellationHandler { try await hashTask.value } onCancel: { hashTask.cancel() }
        try Task.checkCancellation()
        let store = BlitzReelsReceipts.Store(takeDirectoryPath: request.project.takeDirectoryPath)
        let history = try store.read()
        var receipt = history.latest(.init(destination: destination, match: .fingerprint(fingerprint)))

        func save(_ saved: BlitzReelsHandoffRecord) throws {
            var record = saved
            record.sourcePath = request.fileURL.path
            if record.assetID != nil, record.sentAt == nil { record.sentAt = Date() }
            try store.save(record)
        }

        if var confirmed = receipt, let id = confirmed.assetID {
            do {
                let _: BlitzReelsUploadResult = try await connection.send(.init(
                    path: "api/blitzrecorder/media/\(id)?organization_id=\(workspace.id)", method: "GET", key: nil, body: nil
                ))
                let displayed = history.latest(.init(destination: destination, match: .completedExport(request.fileURL)))
                if confirmed.sourcePath != request.fileURL.path || displayed?.assetID != id {
                    confirmed.sentAt = Date()
                    try save(confirmed)
                }
                finish(.init(assetID: id, destination: destination))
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
            receipt = .init(fingerprint: fingerprint, organizationID: workspace.id, userID: destination.userID, origin: destination.origin,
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
        finish(.init(assetID: result.id, destination: destination))
    }

    private func uploadOriginalLayers(_ request: BlitzReelsOriginalLayersRequest) async throws {
        let store = TakeFileStore()
        let resolvedSettings = store.recordingSettings(
            from: request.project,
            baseSettings: request.settings,
            outputFormat: .mp4
        )
        let sceneEvents = store.sceneEvents(from: request.project)
        let take = store.recordingTake(from: request.project, settings: resolvedSettings, outputFormat: .mp4)
        let tracks = BlitzReelsProjectPackageBuilder.originalSourceFiles(
            for: request.project,
            settings: resolvedSettings,
            sceneEvents: sceneEvents
        )
        guard tracks.contains(where: \.isVideo) else {
            throw BlitzReelsHandoffError.exportRequired
        }

        try await connection.reload()
        guard let workspace = connection.selectedWorkspace,
              let destination = connection.receiptDestination,
              transfer?.destination == destination else { throw BlitzReelsHandoffError.workspaceAccess }

        let videoSources = try await Merger.availableVideoSources(.init(
            take: take,
            settings: resolvedSettings,
            sceneEvents: sceneEvents,
            loadsAllCameraAngles: false
        ))
        let sourceInputs = FinalExportPlanning.applyingTimelineTrim(.init(
            sources: videoSources.map(\.planningInput),
            offset: take.timelineTrimOffset
        ))
        let exportPlan = try FinalExportPlanning.plan(
            settings: resolvedSettings,
            sceneEvents: sceneEvents,
            sources: sourceInputs,
            cuts: request.project.edits.enabledCuts
        )

        var audioInputs: [BlitzReelsAudioTrackInput] = []
        for track in tracks where !track.isVideo {
            let asset = AVURLAsset(url: track.url)
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            guard duration.isFinite, duration > 0 else { continue }
            let offset = request.project.sourceTimelineOffsetSeconds[track.role] ?? 0
            let volume = track.role == "systemAudio" ? resolvedSettings.systemAudioGain : resolvedSettings.microphoneGain
            audioInputs.append(.init(
                role: track.role,
                url: track.url,
                sourceOffsetSeconds: offset,
                durationSeconds: duration,
                volume: volume
            ))
        }

        let receiptStore = BlitzReelsReceipts.Store(takeDirectoryPath: request.project.takeDirectoryPath)
        var assetIDsByRole: [String: String] = [:]
        var fingerprints: [String] = []
        let totalTracks = Double(tracks.count)

        for (index, track) in tracks.enumerated() {
            try Task.checkCancellation()
            phase = .preparing
            status = "Uploading \(track.role) (\(index + 1)/\(tracks.count))…"
            let assetID = try await uploadSingleSourceTrack(
                track: track,
                workspace: workspace,
                destination: destination,
                receiptStore: receiptStore,
                progressRange: (Double(index) / totalTracks)...(Double(index + 1) / totalTracks)
            )
            assetIDsByRole[track.role] = assetID
            fingerprints.append("\(track.role)=\(assetID)")
        }

        phase = .saving
        status = "Building multi-layer project in BlitzReels…"

        let transcriptStore = TranscriptArtifactStore()
        let transcriptURL = transcriptStore.locations(for: request.project).jsonURL
        let transcript = FileManager.default.fileExists(atPath: transcriptURL.path)
            ? (try? transcriptStore.load(from: transcriptURL))
            : nil

        let manifest = BlitzReelsProjectPackageBuilder.compile(.init(
            organizationID: workspace.id,
            project: request.project,
            settings: resolvedSettings,
            exportPlan: exportPlan,
            assetIDsByRole: assetIDsByRole,
            audioTracks: audioInputs,
            transcript: transcript,
            framingPreset: request.framingPreset,
            autoLookID: request.autoLookID
        ))

        let encoded = try JSONEncoder().encode(manifest)
        let bodyObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let presetSuffix = [
            request.framingPreset == .asEdited ? nil : request.framingPreset.rawValue,
            request.autoLookID.map { "look-\($0)" }
        ].compactMap { $0 }.joined(separator: "-")
        let suffixToken = presetSuffix.isEmpty ? "" : "-\(presetSuffix)"
        let handoffKey = "recorder-layers-\(request.project.id.uuidString)-r\(request.project.editRevision)\(suffixToken)-\(SHA256.hash(data: Data(fingerprints.sorted().joined(separator: "|").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined())"

        let response: BlitzReelsProjectHandoffResponse = try await connection.send(.init(
            path: "api/blitzrecorder/projects/handoff",
            method: "POST",
            key: nil,
            body: bodyObject,
            idempotencyKey: handoffKey
        ))

        try Task.checkCancellation()
        guard let projectURL = URL(string: response.project_url) else {
            throw BlitzReelsHandoffError.invalidResponse
        }
        try? receiptStore.save(.init(
            fingerprint: "project-handoff:\(handoffKey)",
            organizationID: destination.organizationID,
            userID: destination.userID,
            origin: destination.origin,
            storageKey: "projects/\(response.project_id)",
            idempotencyKey: handoffKey,
            fileName: request.project.displayTitle,
            uploaded: true,
            assetID: nil,
            projectID: response.project_id,
            projectURL: response.project_url,
            lookID: request.autoLookID,
            uploadedBytes: nil,
            sourcePath: request.project.takeDirectoryPath,
            sentAt: Date(),
            editRevision: request.project.editRevision
        ))
        completedUpload = (destination, projectURL)
        phase = .sent
        status = "Multi-layer project created in BlitzReels."
    }

    private func uploadSingleSourceTrack(
        track: BlitzReelsOriginalTrackFile,
        workspace: BlitzReelsWorkspace,
        destination: BlitzReelsReceiptDestination,
        receiptStore: BlitzReelsReceipts.Store,
        progressRange: ClosedRange<Double>
    ) async throws -> String {
        let sourceSize = Int64(try track.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard sourceSize > 0 && sourceSize <= Self.maximumUploadBytes else { throw BlitzReelsHandoffError.fileSize }

        let hashTask = Task.detached { try BlitzReelsExportFiles.fingerprint(track.url) }
        let fingerprint = try await withTaskCancellationHandler { try await hashTask.value } onCancel: { hashTask.cancel() }
        try Task.checkCancellation()

        let history = try receiptStore.read()
        var receipt = history.latest(.init(destination: destination, match: .fingerprint(fingerprint)))

        func save(_ saved: BlitzReelsHandoffRecord) throws {
            var record = saved
            record.sourcePath = track.url.path
            if record.assetID != nil, record.sentAt == nil { record.sentAt = Date() }
            try receiptStore.save(record)
        }

        if let confirmed = receipt, let id = confirmed.assetID {
            do {
                let _: BlitzReelsUploadResult = try await connection.send(.init(
                    path: "api/blitzrecorder/media/\(id)?organization_id=\(workspace.id)",
                    method: "GET",
                    key: nil,
                    body: nil
                ))
                progress = progressRange.upperBound
                return id
            } catch BlitzReelsHandoffError.missingAsset {
                receipt = nil
            }
        }

        let targetExtension = track.isVideo ? "mp4" : "m4a"
        let stem = String(track.url.deletingPathExtension().lastPathComponent.prefix(180))
        let name = receipt?.fileName ?? "\(stem).\(targetExtension)"
        let identity = receipt?.idempotencyKey ?? "recorder-src-\(UUID().uuidString)"

        if receipt?.uploaded != true {
            var uploadURL = track.url
            if track.isVideo && track.url.pathExtension.lowercased() != "mp4" {
                status = "Repackaging \(track.role) as MP4 (lossless)…"
                uploadURL = try await BlitzReelsExportFiles.repackagedAsMP4(track.url)
            }
            defer { if uploadURL != track.url { try? FileManager.default.removeItem(at: uploadURL) } }

            let size = Int64(try uploadURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard size > 0 && size <= Self.maximumUploadBytes else { throw BlitzReelsHandoffError.fileSize }

            let upload: BlitzReelsUploadInit = try await connection.send(.init(
                path: "api/blitzrecorder/media/upload/init",
                method: "POST",
                key: nil,
                body: [
                    "organization_id": workspace.id,
                    "file_name": name,
                    "content_type": track.contentType,
                    "file_size_bytes": size
                ],
                idempotencyKey: identity
            ))
            guard upload.upload_url.scheme == "https"
                || (upload.upload_url.hasLocalDevelopmentHost && connection.client.origin.hasLocalDevelopmentHost) else {
                throw BlitzReelsHandoffError.invalidResponse
            }

            receipt = .init(
                fingerprint: fingerprint,
                organizationID: workspace.id,
                userID: destination.userID,
                origin: destination.origin,
                storageKey: upload.storage_key,
                idempotencyKey: identity,
                fileName: name,
                uploaded: false,
                assetID: nil,
                uploadedBytes: size
            )
            try save(receipt!)

            uploadByteCount = size
            progress = progressRange.lowerBound
            phase = .uploading
            var put = URLRequest(url: upload.upload_url)
            put.httpMethod = "PUT"
            put.timeoutInterval = 3600
            put.setValue(track.contentType, forHTTPHeaderField: "Content-Type")
            let span = progressRange.upperBound - progressRange.lowerBound
            let delegate = BlitzReelsUploadProgress { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.phase == .uploading else { return }
                    self.progress = progressRange.lowerBound + fraction * span
                }
            }
            let (data, response) = try await connection.client.session.upload(for: put, fromFile: uploadURL, delegate: delegate)
            try BlitzReelsHTTPClient.validate(.init(data: data, response: response))
            receipt!.uploaded = true
            try save(receipt!)
        }

        try Task.checkCancellation()
        let result: BlitzReelsUploadResult = try await connection.send(.init(
            path: "api/blitzrecorder/media/upload/finalize",
            method: "POST",
            key: nil,
            body: [
                "organization_id": workspace.id,
                "storage_key": receipt!.storageKey,
                "file_name": name,
                "content_type": track.contentType,
                "file_size_bytes": receipt!.uploadedBytes ?? sourceSize
            ],
            idempotencyKey: identity
        ))
        receipt!.assetID = result.id
        try save(receipt!)
        progress = progressRange.upperBound
        return result.id
    }

    private struct CompletedAsset {
        let assetID: String
        let destination: BlitzReelsReceiptDestination
    }

    private func finish(_ asset: CompletedAsset) {
        let url = connection.client.createURL(.init(assetID: asset.assetID, organizationID: asset.destination.organizationID))
        completedUpload = (asset.destination, url)
        phase = .sent
        status = "Uploaded. Choose captions and optional B-roll in BlitzReels."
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
