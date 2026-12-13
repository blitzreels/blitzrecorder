import BlitzRecorderCore
import CCompanion
import Foundation

struct PhoneDiscovery {
    private static let service = (RemoteCameraConstants.bonjourServiceType + ".local").components(separatedBy: ".")

    static var query: [UInt8] {
        var bytes: [UInt8] = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in service {
            bytes.append(UInt8(label.utf8.count))
            bytes.append(contentsOf: label.utf8)
        }
        bytes += [0, 0, 12, 0, 1]
        return bytes
    }

    private final class Replies {
        var devices = [String: PhoneEndpoint]()
    }

    static func nearby() -> [PhoneEndpoint] {
        let answers = Replies()
        let bytes = query
        let box = Unmanaged.passUnretained(answers).toOpaque()
        _ = br_phone_browse(bytes, Int32(bytes.count), 1450, { buffer, count, source, pointer in
            guard let buffer, let source, let pointer else { return }
            let replies = Unmanaged<Replies>.fromOpaque(pointer).takeUnretainedValue()
            let packet = [UInt8](UnsafeBufferPointer(start: buffer, count: Int(count)))
            let address = String(cString: source)
            for item in (try? PhoneDiscovery.decode(.init(bytes: packet, address: address))) ?? [] {
                replies.devices[item.id] = item
            }
        }, box)
        let network = answers.devices.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return PhoneSocket.wired() + network
    }

    struct Packet {
        let bytes: [UInt8]
        let address: String
    }

    private enum Parse: Error { case malformed }

    static func decode(_ packet: Packet) throws -> [PhoneEndpoint] {
        let bytes = packet.bytes
        func number(_ offset: Int) throws -> Int {
            guard offset + 1 < bytes.count else { throw Parse.malformed }
            return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        }
        func name(_ offset: inout Int) throws -> [String] {
            var labels = [String]()
            var next = offset
            var tail: Int?
            var length = 0
            for _ in 0..<128 {
                guard next < bytes.count else { throw Parse.malformed }
                let size = Int(bytes[next])
                if size == 0 {
                    offset = tail ?? next + 1
                    return labels
                }
                if size & 0xC0 == 0xC0 {
                    let pointer = try number(next) & 0x3fff
                    guard pointer < next, pointer >= 12 else { throw Parse.malformed }
                    if tail == nil { tail = next + 2 }
                    next = pointer
                    continue
                }
                length += size + 1
                guard size <= 63, next + size < bytes.count, length <= 255,
                      let label = String(bytes: bytes[(next + 1)...(next + size)], encoding: .utf8),
                      label.rangeOfCharacter(from: .controlCharacters) == nil else { throw Parse.malformed }
                labels.append(label)
                next += size + 1
            }
            throw Parse.malformed
        }
        func instance(_ labels: [String]) -> String? {
            guard labels.count == service.count + 1, labels.dropFirst().map({ $0.lowercased() }) == service else {
                return nil
            }
            return labels.first
        }
        guard bytes.count >= 12, try number(2) & 0xf80f == 0x8000 else { return [] }
        let queries = try number(4)
        let count = try number(6) + number(8) + number(10)
        guard count <= 256, queries <= 32 else { throw Parse.malformed }
        var cursor = 12
        for _ in 0..<queries {
            _ = try name(&cursor)
            cursor += 4
        }
        var matches = [String: Int]()
        for _ in 0..<count {
            let owner = try name(&cursor)
            let type = try number(cursor)
            let domain = try number(cursor + 2) & 0x7fff
            let lifetime = try number(cursor + 4) | number(cursor + 6)
            let length = try number(cursor + 8)
            cursor += 10
            guard cursor + length <= bytes.count else { throw Parse.malformed }
            defer { cursor += length }
            guard lifetime > 0, domain == 1 else { continue }
            if type == 12, owner.map({ $0.lowercased() }) == service {
                var value = cursor
                if let title = instance(try name(&value)), value <= cursor + length, matches[title] == nil {
                    matches[title] = Int(RemoteCameraConstants.defaultControlPort)
                }
            } else if type == 33, length >= 7, let title = instance(owner) {
                matches[title] = try number(cursor + 4)
            }
        }
        return matches.compactMap { title, port in
            guard var endpoint = try? PhoneEndpoint.direct(["host": packet.address, "port": port]) else { return nil }
            endpoint.name = title
            return endpoint
        }
    }
}
