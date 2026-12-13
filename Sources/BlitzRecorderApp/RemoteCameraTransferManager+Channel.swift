import BlitzRecorderCore
import BlitzRecorderTransport
import Foundation
import Network

struct RemoteCameraChannelRequest {
    let takeID: UUID
    let host: NWEndpoint.Host?
    let usbDeviceID: Int?
    let port: UInt16
    let token: String
    let offset: Int64
    let byteCount: Int64
}

extension RemoteCameraTransferManager {
    /// Reads the clip from the iPhone's raw-byte channel into the partial file. The import finishes once both the
    /// bytes and the iPhone's `transferComplete` checksum are in, in whichever order they arrive.
    func receiveChannel(_ request: RemoteCameraChannelRequest) {
        guard request.offset >= 0, request.byteCount >= request.offset,
              channelTasks[request.takeID] == nil, let partialURL = partialURL(takeID: request.takeID) else { return }
        scheduleTimeout(takeID: request.takeID, reason: "Timed out opening the iPhone transfer channel.")
        let takeID = request.takeID
        channelSHA256.removeValue(forKey: takeID)
        let token = request.token
        let reportProgress: @Sendable (Int64) -> Void = { [weak self] total in
            guard let self else { return }
            Task { @MainActor in
                self.noteChannelProgress(.init(takeID: takeID, token: token, receivedByteCount: total))
            }
        }
        let task = Task { [weak self] in
            do {
                let result = try await RawFileTransferClient.receiveWithChecksum(.init(
                    host: request.host, port: request.port, token: request.token, destinationURL: partialURL,
                    offset: request.offset, byteCount: request.byteCount, usbDeviceID: request.usbDeviceID,
                    onProgress: reportProgress
                ))
                await self?.finishChannel(
                    .init(takeID: takeID, token: token, receivedByteCount: result.byteCount),
                    sha256: result.sha256
                )
            } catch {
                self?.failChannel(.init(takeID: takeID, token: token, error: error))
            }
        }
        channelTasks[takeID] = ChannelRead(token: token, task: task)
    }

    struct ChannelProgress {
        let takeID: UUID
        let token: String
        let receivedByteCount: Int64
    }

    private func noteChannelProgress(_ progress: ChannelProgress) {
        guard channelTasks[progress.takeID]?.token == progress.token else { return }
        updateReceivedByteCount(progress)
        scheduleTimeout(takeID: progress.takeID, reason: "Timed out while receiving iPhone recording data.")
    }

    private func finishChannel(_ progress: ChannelProgress, sha256: String?) async {
        guard channelTasks[progress.takeID]?.token == progress.token else { return }
        channelTasks.removeValue(forKey: progress.takeID)
        if resumeAfterClosingChannel(progress.takeID) { return }
        if let sha256 {
            channelSHA256[progress.takeID] = sha256
        }
        updateReceivedByteCount(progress)
        guard let completion = pendingChannelCompletions.removeValue(forKey: progress.takeID) else { return }
        await completeTransfer(takeID: progress.takeID, byteCount: completion.byteCount, sha256: completion.sha256,
                               settings: completion.settings)
    }

    struct ChannelFailure {
        let takeID: UUID
        let token: String
        let error: Error
    }

    private func failChannel(_ failure: ChannelFailure) {
        guard channelTasks[failure.takeID]?.token == failure.token else { return }
        channelTasks.removeValue(forKey: failure.takeID)
        if resumeAfterClosingChannel(failure.takeID) { return }
        let message = "iPhone transfer channel failed: \(failure.error.localizedDescription)"
        CaptureLog.note("camera.mov \(message)")
        onMessage(message)
        channelSHA256.removeValue(forKey: failure.takeID)
        pendingChannelCompletions.removeValue(forKey: failure.takeID)
        scheduleTimeout(takeID: failure.takeID, reason: "Timed out waiting for the iPhone to resume sending the clip.")
    }
}
