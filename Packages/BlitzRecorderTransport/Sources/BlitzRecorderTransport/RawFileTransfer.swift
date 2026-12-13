import CryptoKit
import Foundation
import Network
import Security

/// Moves a recording as plain bytes on its own TCP connection, so a large clip neither goes through JSON nor
/// waits behind the live view. The sender gives out a one-time token over the already trusted control channel;
/// the receiver connects, sends the token, and reads the file from the agreed offset until the sender closes.
public enum RawFileTransfer {
    static let greetingPrefix = "BLITZFILE1 "
    static let chunkSize = 1 << 20
    static let maximumGreetingLength = 256

    public enum Failure: LocalizedError, Equatable {
        case listenerUnavailable(String)
        case connectionFailed(String)
        case incomplete(expected: Int64, received: Int64)

        public var errorDescription: String? {
            switch self {
            case .listenerUnavailable(let reason): "The iPhone could not open a transfer channel: \(reason)"
            case .connectionFailed(let reason): "The transfer channel closed: \(reason)"
            case .incomplete(let expected, let received): "The transfer stopped at \(received) of \(expected) bytes."
            }
        }
    }

    static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }
}

/// The sending side, on the iPhone. One listener serves every offer; each token works once.
public final class RawFileTransferServer: @unchecked Sendable {
    public struct Offer: Sendable {
        public let fileURL: URL
        public let offset: Int64

        public init(fileURL: URL, offset: Int64) {
            self.fileURL = fileURL
            self.offset = offset
        }
    }

    public enum Outcome: Sendable, Equatable {
        case sent(byteCount: Int64, sha256: String? = nil)
        case failed(String)
    }

    /// Called on a background queue once an offer has been fully handed to the network, or has failed.
    public var onFinished: (@Sendable (String, Outcome) -> Void)?
    /// Called when a receiver presents the token and sending begins.
    public var onStarted: (@Sendable (String) -> Void)?
    /// Bytes of the file handed to the network so far, counted from the start of the file.
    public var onProgress: (@Sendable (String, Int64) -> Void)?

    private let queue = DispatchQueue(label: "blitzrecorder.raw-file-transfer.server")
    private var listener: NWListener?
    private var port: UInt16?
    private var offers: [String: Offer] = [:]

    public init() {}

    /// Starts listening if needed and returns the port the receiver connects to.
    public func start() async throws -> UInt16 {
        if let port = queue.sync(execute: { self.port }) { return port }
        let listener: NWListener
        do {
            listener = try NWListener(using: RawFileTransfer.parameters(), on: .any)
        } catch {
            throw RawFileTransfer.Failure.listenerUnavailable(error.localizedDescription)
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            let resumed = Resumed()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let port = listener.port?.rawValue ?? 0
                    self?.queue.async { [weak self] in self?.port = port }
                    if resumed.claim() { continuation.resume(returning: port) }
                case .failed(let error):
                    self?.queue.async { [weak self] in
                        if self?.listener === listener {
                            self?.listener = nil
                            self?.port = nil
                        }
                    }
                    if resumed.claim() {
                        continuation.resume(throwing: RawFileTransfer.Failure.listenerUnavailable(error.localizedDescription))
                    }
                case .cancelled:
                    self?.queue.async { [weak self] in
                        if self?.listener === listener {
                            self?.listener = nil
                            self?.port = nil
                        }
                    }
                    if resumed.claim() {
                        continuation.resume(throwing: RawFileTransfer.Failure.listenerUnavailable("cancelled"))
                    }
                default:
                    break
                }
            }
            queue.sync { self.listener = listener }
            listener.start(queue: queue)
        }
    }

    /// Registers a file to send and returns the one-time token the receiver must present.
    public func offer(_ offer: Offer) -> String {
        let token = RawFileTransfer.makeToken()
        queue.sync { offers[token] = offer }
        return token
    }

    public func revoke(_ token: String) {
        queue.async { self.offers.removeValue(forKey: token) }
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            port = nil
            offers.removeAll()
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        readGreeting(connection, buffer: Data())
    }

    private func readGreeting(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: RawFileTransfer.maximumGreetingLength) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(decoding: buffer[..<newline], as: UTF8.self)
                guard line.hasPrefix(RawFileTransfer.greetingPrefix),
                      case let token = String(line.dropFirst(RawFileTransfer.greetingPrefix.count)),
                      let offer = self.offers.removeValue(forKey: token) else {
                    connection.cancel()
                    return
                }
                self.onStarted?(token)
                self.send(.init(connection: connection, token: token, offer: offer))
                return
            }
            guard error == nil, !isComplete, buffer.count < RawFileTransfer.maximumGreetingLength else {
                connection.cancel()
                return
            }
            self.readGreeting(connection, buffer: buffer)
        }
    }

    private struct Sending {
        let connection: NWConnection
        let token: String
        let offer: Offer
    }

    private func send(_ sending: Sending) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: sending.offer.fileURL)
            try handle.seek(toOffset: UInt64(max(0, sending.offer.offset)))
        } catch {
            sending.connection.cancel()
            onFinished?(sending.token, .failed(error.localizedDescription))
            return
        }
        let hasher: SHA256? = sending.offer.offset == 0 ? SHA256() : nil
        sendNext(.init(sending: sending, handle: handle, sentByteCount: 0, hasher: hasher))
    }

    private struct Progress {
        let sending: Sending
        let handle: FileHandle
        let sentByteCount: Int64
        let hasher: SHA256?
    }

    private func sendNext(_ progress: Progress) {
        let connection = progress.sending.connection
        let chunk: Data
        do {
            chunk = try progress.handle.read(upToCount: RawFileTransfer.chunkSize) ?? Data()
        } catch {
            try? progress.handle.close()
            connection.cancel()
            onFinished?(progress.sending.token, .failed(error.localizedDescription))
            return
        }
        guard !chunk.isEmpty else {
            try? progress.handle.close()
            let sha256Hex = progress.hasher.map { $0.finalize().map { String(format: "%02x", $0) }.joined() }
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if let error {
                    connection.cancel()
                    self.onFinished?(progress.sending.token, .failed(error.localizedDescription))
                    return
                }
                self.onFinished?(progress.sending.token, .sent(byteCount: progress.sentByteCount, sha256: sha256Hex))
                // The receiver closes once it has read everything; closing first could cut the tail.
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() }
                self.queue.asyncAfter(deadline: .now() + 30) { connection.cancel() }
            })
            return
        }
        var nextHasher = progress.hasher
        nextHasher?.update(data: chunk)
        let updatedHasher = nextHasher
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error {
                try? progress.handle.close()
                connection.cancel()
                self.onFinished?(progress.sending.token, .failed(error.localizedDescription))
                return
            }
            let sent = progress.sentByteCount + Int64(chunk.count)
            self.onProgress?(progress.sending.token, progress.sending.offer.offset + sent)
            self.sendNext(.init(sending: progress.sending, handle: progress.handle, sentByteCount: sent, hasher: updatedHasher))
        })
    }
}

/// The receiving side, on the Mac.
public enum RawFileTransferClient {
    public struct ReceiveResult: Sendable, Equatable {
        public let byteCount: Int64
        /// Populated in RAM during full (`offset == 0`) transfers so the caller skips re-reading the file from disk.
        public let sha256: String?

        public init(byteCount: Int64, sha256: String?) {
            self.byteCount = byteCount
            self.sha256 = sha256
        }
    }

    public struct Request: Sendable {
        public let host: NWEndpoint.Host?
        public let usbDeviceID: Int?
        public let port: UInt16
        public let token: String
        /// The partial file; bytes are written from `offset` onwards.
        public let destinationURL: URL
        public let offset: Int64
        /// The full size of the file being sent.
        public let byteCount: Int64
        /// Total bytes now in the destination file, reported about every megabyte.
        public let onProgress: @Sendable (Int64) -> Void

        public init(host: NWEndpoint.Host?, port: UInt16, token: String, destinationURL: URL, offset: Int64,
                    byteCount: Int64, usbDeviceID: Int? = nil, onProgress: @escaping @Sendable (Int64) -> Void) {
            self.host = host
            self.usbDeviceID = usbDeviceID
            self.port = port
            self.token = token
            self.destinationURL = destinationURL
            self.offset = offset
            self.byteCount = byteCount
            self.onProgress = onProgress
        }
    }

    /// Receives the file and returns its final size. Throws when the channel closes before every byte arrived.
    public static func receive(_ request: Request) async throws -> Int64 {
        try await receiveWithChecksum(request).byteCount
    }

    /// Receives the file and computes its SHA-256 in RAM on the fly when `offset == 0`, eliminating a second disk
    /// read pass on external drives.
    public static func receiveWithChecksum(_ request: Request) async throws -> ReceiveResult {
        #if os(macOS)
        if request.usbDeviceID != nil, let usbResult = try await receiveOverUSBIfAvailable(request) {
            return usbResult
        }
        #endif
        try Task.checkCancellation()
        guard let host = request.host else {
            throw RawFileTransfer.Failure.connectionFailed("The iPhone address is unknown.")
        }
        guard let port = NWEndpoint.Port(rawValue: request.port) else {
            throw RawFileTransfer.Failure.connectionFailed("invalid port \(request.port)")
        }
        if !FileManager.default.fileExists(atPath: request.destinationURL.path) {
            FileManager.default.createFile(atPath: request.destinationURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: request.destinationURL)
        let writeOffset = UInt64(max(0, request.offset))
        try handle.truncate(atOffset: writeOffset)
        try handle.seek(toOffset: writeOffset)
        let connection = NWConnection(host: host, port: port, using: RawFileTransfer.parameters())
        let queue = DispatchQueue(label: "blitzrecorder.raw-file-transfer.client")
        let receiver = Receiver(request: request, connection: connection, handle: handle)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.continuation = continuation
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let greeting = Data((RawFileTransfer.greetingPrefix + request.token + "\n").utf8)
                        connection.send(content: greeting, completion: .contentProcessed { error in
                            if let error { receiver.finish(.failure(.connectionFailed(error.localizedDescription))) }
                        })
                        receiver.receiveNext()
                    case .failed(let error):
                        receiver.finish(.failure(.connectionFailed(error.localizedDescription)))
                    case .waiting(let error):
                        receiver.finish(.failure(.connectionFailed(error.localizedDescription)))
                    case .cancelled:
                        receiver.finish(.failure(.connectionFailed("cancelled")))
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    #if os(macOS)
    private static func receiveOverUSBIfAvailable(_ request: Request) async throws -> ReceiveResult? {
        let reader = Task.detached(priority: .userInitiated) { () -> ReceiveResult? in
            try Task.checkCancellation()
            guard let deviceID = request.usbDeviceID,
                  let fd = USBMuxClient.connect(deviceID: deviceID, port: request.port, timeoutSeconds: 2) else {
                return nil
            }
            defer { Darwin.close(fd) }

            var readTimeout = timeval(tv_sec: 15, tv_usec: 0)
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &readTimeout, socklen_t(MemoryLayout<timeval>.size))
            var rcvBuf: Int32 = 4 * 1_048_576
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))

            let greeting = Data((RawFileTransfer.greetingPrefix + request.token + "\n").utf8)
            guard USBMuxClient.writeAll(greeting, to: fd) else {
                return nil
            }

            try Task.checkCancellation()
            if !FileManager.default.fileExists(atPath: request.destinationURL.path) {
                FileManager.default.createFile(atPath: request.destinationURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: request.destinationURL)
            defer {
                try? handle.synchronize()
                try? handle.close()
            }
            let writeOffset = UInt64(max(0, request.offset))
            try handle.truncate(atOffset: writeOffset)
            try handle.seek(toOffset: writeOffset)

            var total = max(0, request.offset)
            var lastReported = total
            var hasher: SHA256? = request.offset == 0 ? SHA256() : nil
            var buffer = [UInt8](repeating: 0, count: RawFileTransfer.chunkSize)

            while !Task.isCancelled {
                if request.byteCount > 0, total >= request.byteCount {
                    break
                }
                let count = buffer.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return 0 }
                    return Darwin.recv(fd, base, raw.count, 0)
                }
                try Task.checkCancellation()
                if count > 0 {
                    let slice = buffer[0..<count]
                    hasher?.update(data: slice)
                    try handle.write(contentsOf: slice)
                    total += Int64(count)
                    if total - lastReported >= Int64(RawFileTransfer.chunkSize) {
                        lastReported = total
                        request.onProgress(total)
                    }
                    if request.byteCount > 0, total >= request.byteCount {
                        break
                    }
                } else if count == 0 {
                    break
                } else {
                    if errno == EINTR { continue }
                    if total == max(0, request.offset) {
                        // Failed before any payload arrived; let the TCP/Bonjour path take over.
                        return nil
                    }
                    throw RawFileTransfer.Failure.connectionFailed("USB transfer interrupted (\(errno))")
                }
            }

            if Task.isCancelled {
                throw CancellationError()
            }
            if total == max(0, request.offset), request.byteCount > total {
                // Token was not served on this USB device (e.g. a different iPhone is plugged in); fall back.
                return nil
            }
            guard total >= request.byteCount else {
                throw RawFileTransfer.Failure.incomplete(expected: request.byteCount, received: total)
            }
            request.onProgress(total)
            let sha256Hex = hasher.map { $0.finalize().map { String(format: "%02x", $0) }.joined() }
            return ReceiveResult(byteCount: total, sha256: sha256Hex)
        }
        return try await withTaskCancellationHandler {
            try await reader.value
        } onCancel: {
            reader.cancel()
        }
    }
    #endif

    private final class Receiver: @unchecked Sendable {
        let request: Request
        let connection: NWConnection
        let handle: FileHandle
        var continuation: CheckedContinuation<ReceiveResult, Error>?
        private var total: Int64
        private var lastReported: Int64
        private var hasher: SHA256?

        init(request: Request, connection: NWConnection, handle: FileHandle) {
            self.request = request
            self.connection = connection
            self.handle = handle
            total = max(0, request.offset)
            lastReported = total
            hasher = request.offset == 0 ? SHA256() : nil
        }

        func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: RawFileTransfer.chunkSize) {
                [self] data, _, isComplete, error in
                guard continuation != nil else { return }
                if let data, !data.isEmpty {
                    hasher?.update(data: data)
                    do {
                        try handle.write(contentsOf: data)
                    } catch {
                        finish(.failure(.connectionFailed(error.localizedDescription)))
                        return
                    }
                    total += Int64(data.count)
                    if total - lastReported >= Int64(RawFileTransfer.chunkSize) {
                        lastReported = total
                        request.onProgress(total)
                    }
                }
                if let error {
                    finish(.failure(.connectionFailed(error.localizedDescription)))
                } else if isComplete {
                    if total >= request.byteCount {
                        let sha256Hex = hasher.map { $0.finalize().map { String(format: "%02x", $0) }.joined() }
                        finish(.success(ReceiveResult(byteCount: total, sha256: sha256Hex)))
                    } else {
                        finish(.failure(.incomplete(expected: request.byteCount, received: total)))
                    }
                } else {
                    receiveNext()
                }
            }
        }

        func finish(_ result: Result<ReceiveResult, RawFileTransfer.Failure>) {
            guard let continuation else { return }
            self.continuation = nil
            try? handle.synchronize()
            try? handle.close()
            connection.cancel()
            if case .success(let received) = result { request.onProgress(received.byteCount) }
            continuation.resume(with: result.mapError { $0 as Error })
        }
    }
}

private final class Resumed: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
