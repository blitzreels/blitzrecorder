import BlitzRecorderCore
import CCompanion
import Foundation

struct PhoneEndpoint: Equatable, Sendable {
    enum Route: Equatable, Sendable {
        case network(String)
        case usb(Int)
    }

    var route: Route
    var port: UInt16
    var name: String

    var id: String {
        switch route {
        case .network(let address): return "wifi:\(address):\(port)"
        case .usb(let number): return "usb:\(number)"
        }
    }

    var summary: Fields {
        switch route {
        case .network(let address):
            return ["id": id, "name": name, "route": "Wi-Fi", "address": address, "port": Int(port)]
        case .usb: return ["id": id, "name": name, "route": "USB", "port": Int(port)]
        }
    }

    static func direct(_ request: Fields) throws -> PhoneEndpoint {
        let address = (request["host"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let octets = address.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        let port = request["port"] as? Int ?? Int(RemoteCameraConstants.defaultControlPort)
        guard octets.count == 4, octets.map(String.init).joined(separator: ".") == address,
              octets[0] == 10 || octets[0] == 127 || (octets[0] == 192 && octets[1] == 168)
                || (octets[0] == 172 && (16...31).contains(octets[1]))
                || (octets[0] == 169 && octets[1] == 254),
              (1024...65535).contains(port) else {
            throw DesktopError.invalid("Enter your iPhone’s local Wi-Fi address and camera port.")
        }
        return .init(route: .network(address), port: UInt16(port), name: "iPhone")
    }
}

final class PhoneSocket: @unchecked Sendable {
    private let pointer: OpaquePointer
    private let writing = NSLock()
    private static let closed = DesktopError.invalid("The iPhone disconnected. Reopen BlitzRecorder Camera and reconnect.")

    init(_ endpoint: PhoneEndpoint) throws {
        switch endpoint.route {
        case .network(let address):
            guard let pointer = br_phone_network(address, endpoint.port, 4000) else {
                throw DesktopError.invalid("Could not reach the iPhone. Check the Wi-Fi network and open BlitzRecorder Camera.")
            }
            self.pointer = pointer
        case .usb(let id):
            guard let pointer = br_phone_usb() else { throw Self.usbFailure }
            self.pointer = pointer
            let response = try exchange(.init(number: 2, attributes: [
                "MessageType": "Connect", "DeviceID": id, "PortNumber": Int(endpoint.port.bigEndian)
            ]))
            guard response["MessageType"] as? String == "Result", response["Number"] as? Int == 0 else {
                throw Self.usbFailure
            }
        }
    }

    private static let usbFailure = DesktopError.invalid("Open BlitzRecorder Camera on the connected iPhone and trust this computer.")

    private init(usb: OpaquePointer) { pointer = usb }

    deinit { br_phone_close(pointer) }

    func interrupt() { br_phone_interrupt(pointer) }

    func send(_ bytes: Data) throws {
        writing.lock()
        defer { writing.unlock() }
        guard bytes.withUnsafeBytes({ br_phone_send(pointer, $0.bindMemory(to: UInt8.self).baseAddress, bytes.count) }) == 1
        else { throw Self.closed }
    }

    func command(_ value: RemoteCameraCommand) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(value)
        data.append(10)
        try send(data)
    }

    struct Read {
        let count: Int
        let timeout: Int32
    }

    func read(_ request: Read) throws -> Data? {
        var result = Data(count: request.count)
        let length = result.withUnsafeMutableBytes {
            br_phone_read(pointer, $0.bindMemory(to: UInt8.self).baseAddress, Int32(request.count), request.timeout)
        }
        if length == -2 { return nil }
        guard length > 0 else { throw Self.closed }
        result.count = Int(length)
        return result
    }

    private func exact(_ count: Int) throws -> Data {
        var bytes = Data()
        let deadline = Date().addingTimeInterval(2)
        while bytes.count < count {
            guard Date() < deadline, let block = try read(.init(count: count - bytes.count, timeout: 1250)) else {
                throw Self.usbFailure
            }
            bytes.append(block)
        }
        return bytes
    }

    private struct DaemonMessage {
        let number: UInt32
        let attributes: Fields
    }

    private func exchange(_ message: DaemonMessage) throws -> Fields {
        var properties = message.attributes
        properties["ClientVersionString"] = "BlitzRecorder"
        properties["ProgName"] = "BlitzRecorder"
        let packet = try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0)
        var bytes = Data()
        for field in [UInt32(16 + packet.count), 1, 8, message.number] {
            var value = field.littleEndian
            withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0) }
        }
        bytes.append(packet)
        try send(bytes)
        let header = try exact(16)
        let fields = header.withUnsafeBytes { raw in
            (0..<4).map { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        guard fields[0] > 16, fields[0] <= 1048576, fields[1] == 1, fields[2] == 8,
              fields[3] == message.number else { throw Self.usbFailure }
        let data = try exact(Int(fields[0]) - 16)
        guard let reply = try PropertyListSerialization.propertyList(from: data, format: nil) as? Fields else {
            throw Self.usbFailure
        }
        return reply
    }

    static func wired() -> [PhoneEndpoint] {
        guard let pointer = br_phone_usb() else { return [] }
        let socket = PhoneSocket(usb: pointer)
        guard let response = try? socket.exchange(.init(number: 1, attributes: ["MessageType": "ListDevices"])),
              let entries = response["DeviceList"] as? [Fields] else { return [] }
        let attached = entries.compactMap { item -> Int? in
            guard let properties = item["Properties"] as? Fields, properties["ConnectionType"] as? String == "USB"
            else { return nil }
            return item["DeviceID"] as? Int
        }
        return attached.enumerated().map { index, id in
            PhoneEndpoint(route: .usb(id), port: RemoteCameraConstants.defaultControlPort,
                          name: attached.count == 1 ? "iPhone via USB" : "iPhone \(index + 1) via USB")
        }
    }
}

struct PhoneFramer {
    private var bytes = Data()
    private var searched = 0
    private static let maximum = 1048576

    mutating func receive(_ data: Data) throws -> [RemoteCameraEvent] {
        bytes.append(data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var result = [RemoteCameraEvent]()
        while let first = bytes.first {
            let start = bytes.startIndex
            if first == 2 {
                guard bytes.count >= 5 else { break }
                let length = bytes[(start + 1)..<(start + 5)].reduce(0) { ($0 << 8) | Int($1) }
                guard length > 0, length <= Self.maximum else { throw Self.invalid }
                guard bytes.count >= length + 5 else { break }
                let packet = bytes[(start + 5)..<(start + 5 + length)]
                guard let frame = RemoteCameraMonitorVideoFrameBinaryCodec.decode(packet) else { throw Self.invalid }
                result.append(.monitorVideoFrame(frame))
                bytes.removeFirst(5 + length)
            } else {
                guard let newline = bytes.dropFirst(searched).firstIndex(of: 10) else {
                    if bytes.count > Self.maximum { throw Self.invalid }
                    searched = bytes.count
                    break
                }
                guard newline - start <= Self.maximum else { throw Self.invalid }
                if newline > start {
                    result.append(try decoder.decode(RemoteCameraEvent.self, from: bytes[start..<newline]))
                }
                bytes.removeFirst(newline - start + 1)
            }
            searched = 0
        }
        return result
    }

    private static let invalid = DesktopError.invalid("The iPhone sent an invalid camera message.")
}
