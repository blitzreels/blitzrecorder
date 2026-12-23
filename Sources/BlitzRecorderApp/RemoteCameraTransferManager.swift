import BlitzRecorderCore
import AVFoundation
import CoreMedia
#if canImport(Cinematic)
import Cinematic
#endif
import CryptoKit
import Foundation

@MainActor
final class RemoteCameraTransferManager {
    typealias ImportedMediaValidator = @MainActor (URL, RemoteCameraTransferManifest?) async throws -> [String]

    private struct TransferSession {
        let destinationURL: URL
        let partialURL: URL
        let fileHandle: FileHandle
        var expectedByteCount: Int64
        var manifest: RemoteCameraTransferManifest?
        var receivedByteCount: Int64
        var settings: RecordingSettings?
    }

    private let pendingImportStore: RemoteCameraPendingImportStore
    private let sendCommand: (RemoteCameraCommand) -> Void
    let onMessage: (String) -> Void
    private let onTransferFinished: (UUID) -> Void
    private let validateImportedMedia: ImportedMediaValidator

    struct PendingChannelCompletion {
        let byteCount: Int64
        let sha256: String?
        let settings: RecordingSettings
    }

    private var transfers: [UUID: TransferSession] = [:]
    private var validating = Set<UUID>()
    private var recoveryRequest: PendingImportsRequest?
    private var attemptedRecoveries = Set<UUID>()
    private var resumeAfterChannel = Set<UUID>()

    struct ChannelRead {
        let token: String
        let task: Task<Void, Never>
    }

    var channelTasks: [UUID: ChannelRead] = [:]
    var channelSHA256: [UUID: String] = [:]
    var pendingChannelCompletions: [UUID: PendingChannelCompletion] = [:]
    private var continuations: [UUID: CheckedContinuation<MediaWriterCompletion, Error>] = [:]
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    /// Stops the iPhone has not answered yet, kept with their original time so a stop sent while the iPhone was
    /// out of reach is sent again when it comes back, and the clip still ends where the Mac stopped.
    private var unansweredStops: [UUID: RemoteCameraTimeline] = [:]

    init(
        pendingImportStore: RemoteCameraPendingImportStore = RemoteCameraPendingImportStore(),
        sendCommand: @escaping (RemoteCameraCommand) -> Void,
        onMessage: @escaping (String) -> Void,
        onTransferFinished: @escaping (UUID) -> Void,
        validateImportedMedia: @escaping ImportedMediaValidator = RemoteCameraTransferManager.validateImportedMedia
    ) {
        self.pendingImportStore = pendingImportStore
        self.sendCommand = sendCommand
        self.onMessage = onMessage
        self.onTransferFinished = onTransferFinished
        self.validateImportedMedia = validateImportedMedia
    }

    func pauseBackgroundImports() {
        for id in Array(transfers.keys) where continuations[id] == nil && unansweredStops[id] == nil {
            finish(takeID: id, result: .failure(RecorderError.remoteCameraTransferFailed(
                RemoteCameraTransferProtocol.pausedForTakeReason
            )))
        }
    }

    func registerPendingImport(
        takeID: UUID,
        serviceID: String?,
        take: RecordingTake,
        settings: RecordingSettings
    ) {
        pendingImportStore.upsert(RemoteCameraPendingImport(
            takeID: takeID,
            serviceID: serviceID,
            scratchDirectory: take.scratchDirectory,
            destinationURL: take.cameraURL,
            createdAt: Date(),
            expectedByteCount: nil
        ), settings: settings)
    }

    func removePendingImport(takeID: UUID, settings: RecordingSettings) {
        unansweredStops.removeValue(forKey: takeID)
        pendingImportStore.remove(takeID: takeID, settings: settings)
    }

    func takeID(activeTakeID: UUID?, take: RecordingTake, settings: RecordingSettings) -> UUID? {
        RemoteCameraTakeIDResolver.takeID(
            activeTakeID: activeTakeID,
            pendingTransferDestinationURLs: transfers.mapValues(\.destinationURL),
            pendingImports: pendingImportStore.all(settings: settings),
            take: take
        )
    }

    func hasCompletedImport(for take: RecordingTake) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: take.cameraURL.path),
              let size = attributes[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    func waitForStopAndImport(takeID: UUID, take: RecordingTake, settings: RecordingSettings) async throws -> MediaWriterCompletion {
        try await withCheckedThrowingContinuation { continuation in
            continuations[takeID] = continuation
            pendingImportStore.updatePhase(takeID: takeID, phase: .waitingForStop, settings: settings)
            if transfers[takeID] != nil {
                onMessage("Waiting for iPhone media download...")
                scheduleTimeout(
                    takeID: takeID,
                    reason: "Timed out while receiving iPhone recording data."
                )
                return
            }

            onMessage("Stopping iPhone recording...")
            let stop = RemoteCameraTimeline(takeID: takeID, hostStopTime: DispatchTime.now().uptimeNanoseconds)
            unansweredStops[takeID] = stop
            sendCommand(.stop(stop))
            let resumeOffset = beginTransfer(
                takeID: takeID,
                destinationURL: take.cameraURL,
                expectedByteCount: 0,
                settings: settings
            )
            guard let resumeOffset else { return }
            if resumeOffset > 0 {
                onMessage("iPhone media download will resume when the recording is ready.")
            }
        }
    }

    @discardableResult
    func beginTransfer(
        takeID: UUID,
        destinationURL: URL,
        expectedByteCount: Int64,
        settings: RecordingSettings? = nil
    ) -> Int64? {
        do {
            try FileManager.default.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let partialURL = destinationURL.appendingPathExtension("partial")
            if !FileManager.default.fileExists(atPath: partialURL.path) {
                FileManager.default.createFile(atPath: partialURL.path, contents: nil)
            }
            let resumeOffset = (try? FileManager.default
                .attributesOfItem(atPath: partialURL.path)[.size] as? NSNumber)?
                .int64Value ?? 0
            let handle = try FileHandle(forWritingTo: partialURL)
            try handle.seek(toOffset: UInt64(resumeOffset))
            transfers[takeID] = TransferSession(
                destinationURL: destinationURL,
                partialURL: partialURL,
                fileHandle: handle,
                expectedByteCount: expectedByteCount,
                manifest: nil,
                receivedByteCount: resumeOffset,
                settings: settings
            )
            if let settings {
                pendingImportStore.updatePhase(takeID: takeID, phase: .transferring, settings: settings)
            }
            scheduleTimeout(
                takeID: takeID,
                reason: "Timed out waiting for iPhone recording transfer."
            )
            onMessage(resumeOffset > 0
                ? "Resuming iPhone media download..."
                : "Downloading iPhone media...")
            return resumeOffset
        } catch {
            finish(takeID: takeID, result: .failure(error))
            return nil
        }
    }

    func applyTransferReady(
        takeID: UUID,
        byteCount: Int64,
        manifest: RemoteCameraTransferManifest,
        settings: RecordingSettings,
        hostTimelineStartTime: UInt64?,
        estimatedHostStartTime: UInt64?
    ) {
        unansweredStops.removeValue(forKey: takeID)
        if transfers.isEmpty, validating.isEmpty,
           let pending = pendingImportStore.all(settings: settings).first(where: { $0.takeID == takeID }),
           pending.phase == .failedUnrecoverable,
           pending.serviceID == nil || pending.serviceID == RemoteCameraProviderID.serviceID(from: settings.selectedCameraID) {
            _ = beginTransfer(takeID: takeID, destinationURL: pending.destinationURL,
                              expectedByteCount: byteCount, settings: settings)
        }
        guard var transfer = transfers[takeID] else { return }
        var manifest = manifest
        manifest.hostTimelineStartTime = manifest.hostTimelineStartTime ?? hostTimelineStartTime
        manifest.estimatedHostStartTime = manifest.estimatedHostStartTime ?? estimatedHostStartTime

        if transfer.receivedByteCount > byteCount {
            try? transfer.fileHandle.truncate(atOffset: 0)
            try? transfer.fileHandle.seek(toOffset: 0)
            transfer.receivedByteCount = 0
        }

        transfer.expectedByteCount = byteCount
        transfer.manifest = manifest
        transfers[takeID] = transfer
        pendingImportStore.updatePhase(takeID: takeID, phase: .ready, settings: settings)
        pendingImportStore.updateExpectedByteCount(
            takeID: takeID,
            expectedByteCount: byteCount,
            settings: settings
        )
        scheduleTimeout(
            takeID: takeID,
            reason: "Timed out while receiving iPhone recording data."
        )
        let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
        let diagnosticsSummary = Self.recordingDiagnosticsSummary(for: manifest)
        onMessage(
            diagnosticsSummary.map { "Downloading iPhone media (\(size)). \($0)" }
                ?? "Downloading iPhone media (\(size))..."
        )
        sendCommand(.requestTransfer(takeID: takeID, resumeOffset: transfer.receivedByteCount))
    }

    func writeChunk(takeID: UUID, offset: Int64, data: Data, isFinal: Bool) {
        guard var transfer = transfers[takeID] else { return }
        do {
            switch RemoteCameraTransferProtocol.chunkDisposition(
                offset: offset,
                receivedByteCount: transfer.receivedByteCount
            ) {
            case .append:
                break
            case .alreadyReceived(let acknowledgedByteCount):
                sendCommand(.transferAck(
                    takeID: takeID,
                    receivedByteCount: acknowledgedByteCount
                ))
                return
            case .gap(let expectedOffset, let receivedOffset):
                throw RecorderError.remoteCameraTransferFailed(
                    "Expected chunk at offset \(expectedOffset), received \(receivedOffset)."
                )
            }
            try transfer.fileHandle.seek(toOffset: UInt64(offset))
            try transfer.fileHandle.write(contentsOf: data)
            transfer.receivedByteCount = max(transfer.receivedByteCount, offset + Int64(data.count))
            transfers[takeID] = transfer
            sendCommand(.transferAck(
                takeID: takeID,
                receivedByteCount: transfer.receivedByteCount
            ))
            scheduleTimeout(
                takeID: takeID,
                reason: "Timed out while receiving iPhone recording data."
            )
            _ = isFinal
        } catch {
            finish(takeID: takeID, result: .failure(error))
        }
    }

    func completeTransfer(takeID: UUID, byteCount: Int64, sha256: String?, settings: RecordingSettings) async {
        if channelTasks[takeID] != nil {
            pendingChannelCompletions[takeID] = .init(byteCount: byteCount, sha256: sha256, settings: settings)
            return
        }
        guard let transfer = transfers[takeID] else { return }
        await finishCompletedTransfer(takeID: takeID, transfer: transfer, byteCount: byteCount, sha256: sha256, settings: settings)
    }

    func failInFlightTransfer(takeID: UUID, reason: String) {
        guard transfers[takeID] != nil || continuations[takeID] != nil else { return }
        finish(takeID: takeID, result: .failure(RecorderError.remoteCameraTransferFailed(reason)))
    }

    struct PendingImportsRequest {
        let serviceID: String
        /// A take still being recorded after a reconnect; asking for its clip would end it on the iPhone.
        let recordingTakeID: UUID?
        let settings: RecordingSettings
    }

    func disconnected() {
        channelTasks.values.forEach { $0.task.cancel() }
        resumeAfterChannel.removeAll()
        recoveryRequest = nil
    }

    func resetRecoveryQueue() {
        recoveryRequest = nil
        attemptedRecoveries.removeAll()
    }

    func requestPendingImports(_ request: PendingImportsRequest) {
        guard request.recordingTakeID == nil else { return }
        recoveryRequest = request
        guard transfers.isEmpty, validating.isEmpty, unansweredStops.isEmpty else { return }
        let settings = request.settings
        for pendingImport in pendingImportStore.all(settings: settings) {
            guard pendingImport.serviceID == nil || pendingImport.serviceID == request.serviceID else { continue }
            guard pendingImport.phase != .failedUnrecoverable,
                  attemptedRecoveries.insert(pendingImport.takeID).inserted else { continue }
            guard FileManager.default.fileExists(atPath: pendingImport.scratchDirectory.path) else {
                pendingImportStore.remove(takeID: pendingImport.takeID, settings: settings)
                continue
            }
            guard let resumeOffset = beginTransfer(
                takeID: pendingImport.takeID,
                destinationURL: pendingImport.destinationURL,
                expectedByteCount: pendingImport.expectedByteCount ?? 0,
                settings: settings
            ) else { continue }
            sendCommand(.requestTransfer(takeID: pendingImport.takeID, resumeOffset: resumeOffset))
            return
        }
    }

    /// After a reconnect only: stops sent while the iPhone was out of reach go out again with their original time.
    func resendUnansweredStops(settings: RecordingSettings) {
        let serviceID = RemoteCameraProviderID.serviceID(from: settings.selectedCameraID)
        let pendingImports = pendingImportStore.all(settings: settings)
        for pending in pendingImports where pending.serviceID == nil || pending.serviceID == serviceID {
            let id = pending.takeID
            guard transfers[id] != nil, unansweredStops[id] == nil, !validating.contains(id) else { continue }
            if channelTasks[id] != nil {
                resumeAfterChannel.insert(id)
            } else {
                resumeTransfer(id)
            }
        }
        for stop in unansweredStops.values {
            guard let pendingImport = pendingImports.first(where: { $0.takeID == stop.takeID }) else {
                unansweredStops.removeValue(forKey: stop.takeID)
                continue
            }
            guard pendingImport.serviceID == nil || pendingImport.serviceID == serviceID else { continue }
            if transfers[stop.takeID] == nil {
                _ = beginTransfer(takeID: stop.takeID, destinationURL: pendingImport.destinationURL,
                                  expectedByteCount: 0, settings: settings)
            }
            sendCommand(.stop(stop))
        }
    }

    func resumeAfterClosingChannel(_ id: UUID) -> Bool {
        guard transfers[id] != nil else { return false }
        guard resumeAfterChannel.remove(id) != nil else { return Task.isCancelled }
        resumeTransfer(id)
        return true
    }

    private func resumeTransfer(_ id: UUID) {
        guard var transfer = transfers[id] else { return }
        do {
            try transfer.fileHandle.synchronize()
            let size = try transfer.fileHandle.seekToEnd()
            transfer.receivedByteCount = Int64(size)
            transfers[id] = transfer
            channelSHA256.removeValue(forKey: id)
            pendingChannelCompletions.removeValue(forKey: id)
            attemptedRecoveries.insert(id)
            scheduleTimeout(takeID: id, reason: "Timed out resuming the iPhone recording.")
            sendCommand(.requestTransfer(takeID: id, resumeOffset: transfer.receivedByteCount))
        } catch {
            finish(takeID: id, result: .failure(error))
        }
    }

    func partialURL(takeID: UUID) -> URL? {
        transfers[takeID]?.partialURL
    }

    func updateReceivedByteCount(_ progress: ChannelProgress) {
        transfers[progress.takeID]?.receivedByteCount = progress.receivedByteCount
    }

    func scheduleTimeout(takeID: UUID, reason: String) {
        timeoutTasks.removeValue(forKey: takeID)?.cancel()
        timeoutTasks[takeID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.timeoutTasks.removeValue(forKey: takeID)
                guard self.transfers[takeID] != nil || self.continuations[takeID] != nil else {
                    return
                }
                self.finish(
                    takeID: takeID,
                    result: .failure(RecorderError.remoteCameraTransferFailed(reason))
                )
            }
        }
    }

    private func finish(takeID: UUID, result: Result<MediaWriterCompletion, Error>) {
        timeoutTasks.removeValue(forKey: takeID)?.cancel()
        resumeAfterChannel.remove(takeID)
        channelTasks.removeValue(forKey: takeID)?.task.cancel()
        channelSHA256.removeValue(forKey: takeID)
        pendingChannelCompletions.removeValue(forKey: takeID)
        if let transfer = transfers.removeValue(forKey: takeID) {
            if let settings = transfer.settings {
                pendingImportStore.updatePhase(takeID: takeID, phase: .failedRecoverable, settings: settings)
            }
            try? transfer.fileHandle.close()
        }
        onTransferFinished(takeID)
        guard let continuation = continuations.removeValue(forKey: takeID) else {
            return
        }
        switch result {
        case .success(let completion):
            continuation.resume(returning: completion)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func finishCompletedTransfer(
        takeID: UUID,
        transfer: TransferSession,
        byteCount: Int64,
        sha256: String?,
        settings: RecordingSettings
    ) async {
        guard validating.insert(takeID).inserted else { return }
        defer {
            validating.remove(takeID)
            if let recoveryRequest { requestPendingImports(recoveryRequest) }
        }
        timeoutTasks.removeValue(forKey: takeID)?.cancel()
        do {
            try transfer.fileHandle.synchronize()
            try transfer.fileHandle.close()
            transfers.removeValue(forKey: takeID)
            let importedByteCount = (try FileManager.default
                .attributesOfItem(atPath: transfer.partialURL.path)[.size] as? NSNumber)?
                .int64Value ?? 0
            guard transfer.expectedByteCount <= 0 || transfer.expectedByteCount == byteCount else {
                throw RecorderError.remoteCameraTransferFailed("The iPhone returned a different clip size.")
            }
            guard importedByteCount == byteCount else {
                throw RecorderError.remoteCameraTransferFailed("Expected \(byteCount) bytes, imported \(importedByteCount).")
            }
            if let sha256 {
                let importedSHA256: String
                if let streamedSHA256 = channelSHA256.removeValue(forKey: takeID) {
                    importedSHA256 = streamedSHA256
                } else {
                    let partialURL = transfer.partialURL
                    importedSHA256 = try await Task.detached(priority: .userInitiated) {
                        try Self.sha256HexDigest(for: partialURL)
                    }.value
                }
                guard importedSHA256 == sha256 else {
                    if attemptedRecoveries.contains(takeID), continuations[takeID] == nil {
                        let invalid = transfer.partialURL.appendingPathExtension("invalid")
                        if !FileManager.default.fileExists(atPath: invalid.path) {
                            try FileManager.default.moveItem(at: transfer.partialURL, to: invalid)
                            attemptedRecoveries.remove(takeID)
                            onMessage("The partial copy differs from the iPhone. Downloading a fresh copy.")
                            return
                        }
                    }
                    throw RecorderError.remoteCameraTransferFailed("Checksum mismatch.")
                }
            } else {
                channelSHA256.removeValue(forKey: takeID)
            }
            let validationWarnings = try await validateImportedMedia(transfer.partialURL, transfer.manifest)
            if FileManager.default.fileExists(atPath: transfer.destinationURL.path) {
                let values = try transfer.destinationURL.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey
                ])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw RecorderError.remoteCameraTransferFailed(
                        "The iPhone import destination is not a regular file."
                    )
                }
                _ = try FileManager.default.replaceItemAt(
                    transfer.destinationURL,
                    withItemAt: transfer.partialURL
                )
            } else {
                try FileManager.default.moveItem(at: transfer.partialURL, to: transfer.destinationURL)
            }
            try Self.writeManifest(transfer.manifest, destinationURL: transfer.destinationURL, sha256: sha256)
            validationWarnings.forEach { warning in
                onMessage("iPhone media warning: \(warning)")
            }
            pendingImportStore.updatePhase(takeID: takeID, phase: .complete, settings: settings)
            pendingImportStore.remove(takeID: takeID, settings: settings)
            sendCommand(.transferAck(takeID: takeID, receivedByteCount: byteCount))
            onTransferFinished(takeID)
            guard let continuation = continuations.removeValue(forKey: takeID) else {
                onMessage("Recovered Remote iPhone camera import: \(transfer.destinationURL.path)")
                deliverLateClip(.init(
                    takeDirectory: transfer.destinationURL.deletingLastPathComponent(), settings: settings
                ))
                return
            }
            continuation.resume(returning: .wrote(transfer.destinationURL))
        } catch {
            let damaged = sha256 != nil && (error as? AVError)?.code == .fileFailedToParse
            let failureMessage = damaged
                ? "The iPhone movie is damaged. Both copies were kept. Automatic retries stopped."
                : Self.importFailureStatusMessage(for: error)
            CaptureLog.note("camera.mov remote import failed: \(failureMessage)")
            onMessage(failureMessage)
            pendingImportStore.updatePhase(
                takeID: takeID, phase: damaged ? .failedUnrecoverable : .failedRecoverable, settings: settings
            )
            transfers.removeValue(forKey: takeID)
            onTransferFinished(takeID)
            if let continuation = continuations.removeValue(forKey: takeID) {
                continuation.resume(throwing: error)
            }
        }
    }

    /// The take this clip belongs to was saved without waiting for it, so its project has to be told.
    private func deliverLateClip(_ request: LateCameraClip.Request) {
        Task { [onMessage] in
            let isAdded = await Task.detached(priority: .utility) {
                let access = OutputDirectoryAccess(locations: request.settings.projectLibraries)
                defer { access.stop() }
                let isAdded = Result { try LateCameraClip.deliver(request) }
                    .noted(as: "Adding the iPhone clip to \(request.takeDirectory.lastPathComponent)") ?? false
                await TakeLengthCheck.recheckReplacedTracks(in: request.takeDirectory)
                return isAdded
            }.value
            if isAdded { onMessage("The iPhone clip was added to its recording.") }
        }
    }
}
