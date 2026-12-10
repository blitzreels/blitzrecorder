#if os(macOS)
import Darwin
#endif
import Foundation
import Network

public enum JSONFrameConnectionError: Error, Equatable {
    case frameTooLarge(Int)
    case connectionUnavailable
}

public struct JSONLineFramer {
    public static let delimiter = UInt8(ascii: "\n")
    /// Prefix byte for length-delimited binary frames (e.g. raw H.264 preview packets).
    /// JSON objects always begin with `{` (0x7B), so binary frames coexist cleanly on the same stream.
    public static let binaryMagic: UInt8 = 0x02

    private var buffer = Data()
    private let maximumFrameLength: Int

    public init(maximumFrameLength: Int = 1_048_576) {
        self.maximumFrameLength = maximumFrameLength
    }

    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        if buffer.count > maximumFrameLength + 5 {
            throw JSONFrameConnectionError.frameTooLarge(buffer.count)
        }

        var frames: [Data] = []
        while !buffer.isEmpty {
            let start = buffer.startIndex
            if buffer[start] == Self.binaryMagic {
                guard buffer.count >= 5 else { break }
                var rawLength: UInt32 = 0
                let lenStart = buffer.index(after: start)
                let lenEnd = buffer.index(lenStart, offsetBy: 4)
                _ = withUnsafeMutableBytes(of: &rawLength) { buffer.copyBytes(to: $0, from: lenStart..<lenEnd) }
                let payloadLength = Int(UInt32(bigEndian: rawLength))
                if payloadLength > maximumFrameLength {
                    throw JSONFrameConnectionError.frameTooLarge(payloadLength)
                }
                let totalLength = 5 + payloadLength
                guard buffer.count >= totalLength else { break }
                let payloadEnd = buffer.index(lenEnd, offsetBy: payloadLength)
                var frame = Data(capacity: 1 + payloadLength)
                frame.append(Self.binaryMagic)
                frame.append(buffer[lenEnd..<payloadEnd])
                frames.append(frame)
                buffer.removeSubrange(start..<payloadEnd)
            } else {
                guard let delimiterIndex = buffer.firstIndex(of: Self.delimiter) else {
                    if buffer.count > maximumFrameLength {
                        throw JSONFrameConnectionError.frameTooLarge(buffer.count)
                    }
                    break
                }
                let frame = buffer[..<delimiterIndex]
                if frame.count > maximumFrameLength {
                    throw JSONFrameConnectionError.frameTooLarge(frame.count)
                }
                frames.append(Data(frame))
                buffer.removeSubrange(...delimiterIndex)
            }
        }
        return frames
    }

    public static func encode<Message: Encodable>(_ message: Message) throws -> Data {
        var data = try JSONMessageCodec.encode(message)
        data.append(delimiter)
        return data
    }

    public static func encodeBinary(_ payload: Data) -> Data {
        var out = Data(capacity: 5 + payload.count)
        out.append(binaryMagic)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}

public final class JSONFrameConnection: @unchecked Sendable {
    private let connection: NWConnection?
    #if os(macOS)
    private var usbFD: Int32 = -1
    private var usbReadSource: DispatchSourceRead?
    private let usbWriteQueue = DispatchQueue(label: "blitzrecorder.json-frame-usb-write")
    private let usbStateLock = NSLock()
    private var usbClosed = false
    #endif
    private let queue: DispatchQueue
    private var framer = JSONLineFramer()
    private var isStarted = false

    public var onStateChanged: (@Sendable (NWConnection.State) -> Void)?
    public var onFrameReceived: (@Sendable (Data) -> Void)?
    public var onFailed: (@Sendable (String) -> Void)?

    public var isUSBWired: Bool {
        #if os(macOS)
        return connection == nil
        #else
        return false
        #endif
    }

    public init(
        connection: NWConnection,
        queue: DispatchQueue = DispatchQueue(label: "blitzrecorder.json-frame-connection")
    ) {
        self.connection = connection
        self.queue = queue
    }

    #if os(macOS)
    /// Wraps a connected `usbmuxd` socket file descriptor for low-latency wired USB-C control and live preview.
    /// Ownership of `usbFileDescriptor` transfers to this connection.
    public init(
        usbFileDescriptor: Int32,
        queue: DispatchQueue = DispatchQueue(label: "blitzrecorder.json-frame-connection")
    ) {
        self.connection = nil
        self.usbFD = usbFileDescriptor
        self.queue = queue
    }
    #endif

    public convenience init(
        endpoint: NWEndpoint,
        queue: DispatchQueue = DispatchQueue(label: "blitzrecorder.json-frame-connection")
    ) {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.includePeerToPeer = true
        self.init(connection: NWConnection(to: endpoint, using: parameters), queue: queue)
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        if let connection {
            connection.stateUpdateHandler = { [weak self] state in
                self?.onStateChanged?(state)
                if case .ready = state {
                    self?.receiveNextFrame()
                }
            }
            connection.start(queue: queue)
            return
        }
        #if os(macOS)
        startUSB()
        #endif
    }

    public func send<Message: Encodable>(_ message: Message, completion: (@Sendable (Error?) -> Void)? = nil) {
        do {
            let data = try JSONLineFramer.encode(message)
            sendEncoded(data, completion: completion)
        } catch {
            completion?(error)
        }
    }

    public func sendBinary(_ payload: Data, completion: (@Sendable (Error?) -> Void)? = nil) {
        sendEncoded(JSONLineFramer.encodeBinary(payload), completion: completion)
    }

    private func sendEncoded(_ data: Data, completion: (@Sendable (Error?) -> Void)?) {
        if let connection {
            connection.send(content: data, completion: .contentProcessed { error in
                completion?(error)
            })
            return
        }
        #if os(macOS)
        usbWriteQueue.async { [weak self] in
            guard let self else {
                completion?(JSONFrameConnectionError.connectionUnavailable)
                return
            }
            let fd = self.usbStateLock.withLock { self.usbClosed ? -1 : self.usbFD }
            guard fd >= 0 else {
                completion?(JSONFrameConnectionError.connectionUnavailable)
                return
            }
            if USBMuxClient.writeAll(data, to: fd) {
                completion?(nil)
            } else {
                let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                completion?(error)
                self.queue.async { [weak self] in
                    self?.onFailed?(error.localizedDescription)
                    self?.cancel()
                }
            }
        }
        #else
        completion?(JSONFrameConnectionError.connectionUnavailable)
        #endif
    }

    /// The peer's address on the path in use, for opening a second connection to the same device.
    public var remoteHost: NWEndpoint.Host? {
        if case .hostPort(let host, _) = connection?.currentPath?.remoteEndpoint { return host }
        return nil
    }

    public func cancel() {
        if let connection {
            connection.stateUpdateHandler = nil
            connection.cancel()
            return
        }
        #if os(macOS)
        cancelUSB(notifyState: false)
        #endif
    }

    #if os(macOS)
    private func startUSB() {
        let fd = usbStateLock.withLock { usbClosed ? -1 : usbFD }
        guard fd >= 0 else { return }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var rcvBuf: Int32 = 2 * 1_048_576
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))
        var sndBuf: Int32 = 1_048_576
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndBuf, socklen_t(MemoryLayout<Int32>.size))
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainUSBReads(fd: fd)
        }
        source.setCancelHandler { [weak self] in
            guard let self else {
                Darwin.close(fd)
                return
            }
            let shouldClose = self.usbStateLock.withLock { () -> Bool in
                guard !self.usbClosed, self.usbFD == fd else { return false }
                self.usbClosed = true
                self.usbFD = -1
                return true
            }
            if shouldClose {
                Darwin.close(fd)
            }
        }
        usbReadSource = source
        source.resume()
        queue.async { [weak self] in
            self?.onStateChanged?(.ready)
        }
    }

    private func drainUSBReads(fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.recv(fd, base, raw.count, 0)
            }
            if count > 0 {
                let data = Data(buffer[0..<count])
                do {
                    for frame in try framer.append(data) {
                        onFrameReceived?(frame)
                    }
                } catch {
                    onFailed?(error.localizedDescription)
                    cancelUSB(notifyState: false)
                    return
                }
            } else if count == 0 {
                cancelUSB(notifyState: true)
                return
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                let message = String(cString: strerror(errno))
                onFailed?(message)
                cancelUSB(notifyState: false)
                return
            }
        }
    }

    private func cancelUSB(notifyState: Bool) {
        let stateHandler = notifyState ? onStateChanged : nil
        onStateChanged = nil
        onFrameReceived = nil
        onFailed = nil
        if let source = usbReadSource {
            usbReadSource = nil
            source.cancel()
        } else {
            let fdToClose = usbStateLock.withLock { () -> Int32 in
                guard !usbClosed, usbFD >= 0 else { return -1 }
                let fd = usbFD
                usbFD = -1
                usbClosed = true
                return fd
            }
            if fdToClose >= 0 {
                Darwin.close(fdToClose)
            }
        }
        stateHandler?(.cancelled)
    }

    deinit {
        if connection == nil {
            cancelUSB(notifyState: false)
        }
    }
    #endif

    private func receiveNextFrame() {
        guard let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                self.onFailed?(error.localizedDescription)
                return
            }

            if let data, !data.isEmpty {
                do {
                    for frame in try self.framer.append(data) {
                        self.onFrameReceived?(frame)
                    }
                } catch {
                    self.onFailed?(error.localizedDescription)
                    self.cancel()
                    return
                }
            }

            if isComplete {
                self.cancel()
            } else {
                self.receiveNextFrame()
            }
        }
    }
}
