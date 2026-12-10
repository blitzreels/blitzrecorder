#if os(macOS)
import Darwin
import Foundation

/// Minimal client for macOS's built-in `usbmuxd` daemon (`/var/run/usbmuxd`), which tunnels TCP connections
/// directly to an attached iPhone over USB-C at wired speed without requiring Wi-Fi or AWDL.
/// In sandboxed builds (e.g. Mac App Store) or when no iPhone is plugged in, every call returns nil/empty
/// quickly so callers transparently fall back to Bonjour over Wi-Fi/AWDL.
public enum USBMuxClient {
    public struct Device: Equatable, Sendable {
        public let deviceID: Int
        public let serialNumber: String?
        public let connectionType: String

        public init(deviceID: Int, serialNumber: String?, connectionType: String) {
            self.deviceID = deviceID
            self.serialNumber = serialNumber
            self.connectionType = connectionType
        }
    }

    private static let socketPath = "/var/run/usbmuxd"
    private static let protocolVersion: UInt32 = 1
    private static let plistMessageType: UInt32 = 8
    private static let headerSize = 16
    private static let maxPacketSize = 1 << 20

    /// Returns currently attached USB iOS devices, or an empty list if none are connected or `usbmuxd` is inaccessible.
    public static func attachedUSBDevices() -> [Device] {
        guard let fd = openDaemonSocket(timeoutSeconds: 1) else { return [] }
        defer { Darwin.close(fd) }

        let request: [String: Any] = [
            "MessageType": "ListDevices",
            "ClientVersionString": "BlitzRecorder",
            "ProgName": "BlitzRecorder"
        ]
        guard sendPlist(request, tag: 1, fd: fd),
              let reply = receivePlist(fd: fd),
              let deviceList = reply["DeviceList"] as? [[String: Any]] else {
            return []
        }

        return deviceList.compactMap { entry in
            guard let id = entry["DeviceID"] as? Int,
                  let props = entry["Properties"] as? [String: Any],
                  let connectionType = props["ConnectionType"] as? String,
                  connectionType == "USB" else {
                return nil
            }
            return Device(
                deviceID: id,
                serialNumber: props["SerialNumber"] as? String,
                connectionType: connectionType
            )
        }
    }

    public static var hasAttachedUSBDevice: Bool {
        !attachedUSBDevices().isEmpty
    }

    /// Opens a wired USB-C TCP stream to `port` on the first attached USB iPhone accepting it.
    /// The caller owns the returned file descriptor and must close it when done.
    public static func connect(toPort port: UInt16, timeoutSeconds: Int = 2) -> Int32? {
        let devices = attachedUSBDevices()
        guard !devices.isEmpty else { return nil }
        for device in devices {
            if let fd = connect(deviceID: device.deviceID, port: port, timeoutSeconds: timeoutSeconds) {
                return fd
            }
        }
        return nil
    }

    /// Opens a wired USB-C TCP stream to `port` on a specific `usbmuxd` device ID.
    public static func connect(deviceID: Int, port: UInt16, timeoutSeconds: Int = 2) -> Int32? {
        guard let fd = openDaemonSocket(timeoutSeconds: timeoutSeconds) else { return nil }

        let request: [String: Any] = [
            "MessageType": "Connect",
            "DeviceID": deviceID,
            "PortNumber": Int(port.bigEndian),
            "ClientVersionString": "BlitzRecorder",
            "ProgName": "BlitzRecorder"
        ]
        guard sendPlist(request, tag: 2, fd: fd),
              let reply = receivePlist(fd: fd),
              (reply["MessageType"] as? String) == "Result",
              let number = reply["Number"] as? Int,
              number == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    // MARK: - Packet framing (internal for tests)

    static func encodePacket(payload: Data, tag: UInt32) -> Data {
        var header = Data(capacity: headerSize + payload.count)
        let length = UInt32(headerSize + payload.count)
        appendLittleEndian(length, to: &header)
        appendLittleEndian(protocolVersion, to: &header)
        appendLittleEndian(plistMessageType, to: &header)
        appendLittleEndian(tag, to: &header)
        header.append(payload)
        return header
    }

    static func decodeHeader(_ data: Data) -> (length: Int, version: UInt32, type: UInt32, tag: UInt32)? {
        guard data.count == headerSize else { return nil }
        let length = readLittleEndianUInt32(data, offset: 0)
        let version = readLittleEndianUInt32(data, offset: 4)
        let type = readLittleEndianUInt32(data, offset: 8)
        let tag = readLittleEndianUInt32(data, offset: 12)
        guard length >= UInt32(headerSize), length <= UInt32(maxPacketSize) else { return nil }
        return (Int(length), version, type, tag)
    }

    // MARK: - Low-level socket helpers

    private static func openDaemonSocket(timeoutSeconds: Int) -> Int32? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in pathBytes.enumerated() {
                raw[index] = UInt8(bitPattern: byte)
            }
        }

        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func sendPlist(_ dictionary: [String: Any], tag: UInt32, fd: Int32) -> Bool {
        guard let payload = try? PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .xml,
            options: 0
        ) else {
            return false
        }
        let packet = encodePacket(payload: payload, tag: tag)
        return writeAll(packet, to: fd)
    }

    private static func receivePlist(fd: Int32) -> [String: Any]? {
        guard let headerData = readExact(headerSize, from: fd),
              let header = decodeHeader(headerData) else {
            return nil
        }
        let payloadLength = header.length - headerSize
        guard payloadLength > 0,
              let payloadData = readExact(payloadLength, from: fd),
              let object = try? PropertyListSerialization.propertyList(
                from: payloadData,
                options: [],
                format: nil
              ) as? [String: Any] else {
            return nil
        }
        return object
    }

    static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var remaining = rawBuffer.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.send(fd, base.advanced(by: offset), remaining, 0)
                if written > 0 {
                    offset += written
                    remaining -= written
                    continue
                }
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let ready = Darwin.poll(&pfd, 1, 2_000)
                        if ready > 0 { continue }
                    }
                }
                return false
            }
            return true
        }
    }

    private static func readExact(_ count: Int, from fd: Int32) -> Data? {
        var data = Data(count: count)
        let ok = data.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            var remaining = count
            var offset = 0
            while remaining > 0 {
                let received = Darwin.recv(fd, base.advanced(by: offset), remaining, 0)
                if received <= 0 {
                    if received < 0 && errno == EINTR { continue }
                    return false
                }
                offset += received
                remaining -= received
            }
            return true
        }
        return ok ? data : nil
    }

    private static func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func readLittleEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        let start = data.index(data.startIndex, offsetBy: offset)
        var value: UInt32 = 0
        withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest.bindMemory(to: UInt8.self), from: start..<(start + 4))
        }
        return UInt32(littleEndian: value)
    }
}
#endif
