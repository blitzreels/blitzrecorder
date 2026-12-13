import BlitzRecorderCore
import Foundation

final class PhoneTransfer: @unchecked Sendable {
    let id = UUID()
    var count: Int64 = 0
    var sink: FileHandle?
    var channel: PhoneSocket?
    var offered = false
    var receivedCompletion = false
    var lastActivity = Date()

    func close() {
        channel?.interrupt()
        channel = nil
        try? sink?.close()
        sink = nil
    }
}

extension DesktopPhone {
    private static let invalidFile = DesktopError.invalid("Incomplete iPhone recording. Reconnect to resume the import.")
    private static let maxBytes: Int64 = 4 * 1024 * 1024 * 1024 * 1024

    func beginTransfer() throws {
        guard let clip = recording, clip.phone == trust?.deviceID, !DesktopLibrary.hasRecordingLock(clip.directory) else {
            throw Self.invalidFile
        }
        try clip.validate()
        transfer.close()
        transfer = PhoneTransfer()
        message = ""
        phase = "transferring"
        if PhoneRecording.regular(clip.original) {
            transfer.count = clip.expected
            transfer.receivedCompletion = true
            try finishTransfer()
            return
        }
        transfer.count = try clip.received()
        guard clip.expected == 0 || transfer.count <= clip.expected else { throw Self.invalidFile }
        if clip.checksum != nil && clip.expected > 0 && clip.expected == transfer.count {
            transfer.receivedCompletion = true
            try finishTransfer()
            return
        }
        try command(.requestTransfer(takeID: clip.id, resumeOffset: transfer.count))
        checkProgress(transfer.id)
    }

    private func checkProgress(_ id: UUID) {
        queue.asyncAfter(deadline: .now() + 15) { [self] in
            guard transfer.id == id, phase == "transferring" else { return }
            if transfer.lastActivity.timeIntervalSinceNow < -120 {
                fail("The iPhone transfer paused. Reconnect to resume from the last saved byte.")
            } else {
                checkProgress(id)
            }
        }
    }

    func receiveTransfer(_ event: RemoteCameraEvent) throws {
        guard var clip = recording, clip.phone == trust?.deviceID, phase != "processing" else { return }
        switch event {
        case .transferReady(let id, _, let size, let manifest):
            guard clip.id == id, id == manifest.takeID, size == manifest.byteCount,
                  size > 0, size <= Self.maxBytes, manifest.durationSeconds.isFinite, manifest.durationSeconds >= 0,
                  clip.expected == 0 || clip.expected == size else { return }
            guard phase != "transferring" || (!transfer.offered && transfer.sink == nil) else { return }
            clip.expected = size
            clip.manifest = manifest
            try clip.save()
            recording = clip
            if !bound { try beginTransfer() }
        case .transferChannel(let id, let port, let token, let offset, let size):
            guard phase == "transferring", clip.id == id, !transfer.offered,
                  offset == transfer.count, offset <= size, size <= Self.maxBytes, size > 0,
                  clip.expected == 0 || clip.expected == size, port >= 1024,
                  token.utf8.count == 64, token.allSatisfy(\.isHexDigit), var address = endpoint else { return }
            clip.expected = size
            try clip.save()
            recording = clip
            transfer.offered = true
            address.port = port
            receiveFile((address, token, offset, size, transfer.id))
        case .transferChunk(let id, let offset, let bytes, let last):
            guard phase == "transferring", clip.id == id, offset >= 0, !bytes.isEmpty,
                  bytes.count <= 1048576, offset <= Self.maxBytes - Int64(bytes.count) else { return }
            let end = offset + Int64(bytes.count)
            guard clip.expected == 0 || end <= clip.expected else { throw Self.invalidFile }
            switch RemoteCameraTransferProtocol.chunkDisposition(offset: offset, receivedByteCount: transfer.count) {
            case .gap: throw Self.invalidFile
            case .alreadyReceived:
                guard end <= transfer.count, clip.expected == 0 || transfer.count != clip.expected else { return }
            case .append:
                if last {
                    guard clip.expected == 0 || clip.expected == end else { throw Self.invalidFile }
                    clip.expected = end
                    try clip.save()
                    recording = clip
                }
                try append(bytes)
                if last { try transfer.sink?.synchronize() }
            }
            try command(.transferAck(takeID: id, receivedByteCount: transfer.count))
        case .transferComplete(let id, let size, let digest):
            guard phase == "transferring", clip.id == id, !transfer.receivedCompletion else { return }
            guard size > 0, size <= Self.maxBytes, size >= transfer.count, clip.expected == 0 || size == clip.expected,
                  transfer.offered || transfer.count == size,
                  let hash = digest ?? clip.manifest?.sha256, hash.utf8.count == 64, hash.allSatisfy(\.isHexDigit),
                  clip.manifest?.sha256.map({ $0.lowercased() == hash.lowercased() }) ?? true
            else { throw Self.invalidFile }
            clip.expected = size
            clip.checksum = hash
            recording = clip
            transfer.receivedCompletion = true
            try finishTransfer()
        default: break
        }
    }

    private func append(_ bytes: Data) throws {
        guard let recording, phase == "transferring" else { throw Self.invalidFile }
        if transfer.sink == nil { transfer.sink = try recording.openPartial() }
        guard let sink = transfer.sink else { throw Self.invalidFile }
        try sink.write(contentsOf: bytes)
        transfer.count += Int64(bytes.count)
        transfer.lastActivity = Date()
    }

    private func receiveFile(_ request: (endpoint: PhoneEndpoint, token: String, offset: Int64, size: Int64, id: UUID)) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard let stream = try? PhoneSocket(request.endpoint) else { return }
            let active = queue.sync {
                guard transfer.id == request.id, transfer.sink == nil, phase == "transferring" else { return false }
                transfer.channel = stream
                return true
            }
            guard active else { return }
            var offset = request.offset
            do {
                try stream.send(Data("BLITZFILE1 \(request.token)\n".utf8))
                while offset < request.size {
                    let count = Int(min(1 << 20, request.size - offset))
                    guard let block = try stream.read(.init(count: count, timeout: 30000)) else {
                        throw Self.invalidFile
                    }
                    try queue.sync {
                        guard transfer.id == request.id && transfer.count == offset else { throw Self.invalidFile }
                        try append(block)
                        try finishTransfer()
                    }
                    offset += Int64(block.count)
                }
            } catch {
                let started = offset > request.offset
                queue.async { [self] in
                    guard transfer.id == request.id, phase == "transferring" else { return }
                    transfer.channel = nil
                    if started { fail(error.localizedDescription) }
                }
            }
        }
    }

    private func finishTransfer() throws {
        guard let clip = recording, transfer.receivedCompletion, transfer.count == clip.expected else { return }
        try transfer.sink?.synchronize()
        transfer.close()
        try clip.save()
        phase = "processing"
        let task = transfer.id
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                try clip.storeOriginal()
                try PhoneMovie(recording: clip, tool: PhoneMonitor.decoder).apply()
                try clip.complete()
                queue.async { [self] in
                    guard task == transfer.id else { return }
                    try? command(.transferAck(takeID: clip.id, receivedByteCount: clip.expected))
                    clearTake()
                    phase = "imported"
                    message = ""
                }
            } catch {
                queue.async { [self] in
                    guard task == transfer.id else { return }
                    clearTake()
                    message = error.localizedDescription
                    phase = "error"
                }
            }
        }
    }
}
