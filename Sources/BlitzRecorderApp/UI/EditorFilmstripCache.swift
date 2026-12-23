import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

actor EditorFilmstripCache {
    typealias Configuration = DiskCacheConfiguration

    struct Key: Sendable {
        let file: MediaFileFingerprint

        var id: String { file.cacheKey }
    }

    struct SaveRequest: Sendable {
        let key: Key
        let frames: [Int: CGImage]
    }

    static let shared = EditorFilmstripCache(.init(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BlitzRecorder/EditorFilmstrips-v1", isDirectory: true),
        byteLimit: 128 * 1_024 * 1_024
    ))

    private static let maximumCells = 512
    private static let maximumEntryBytes = 512 * 1_024
    private static let maximumFileBytes = 8 * 1_024 * 1_024
    private let configuration: Configuration
    private let header = Data("BRFS0001".utf8)

    init(_ configuration: Configuration) {
        self.configuration = configuration
    }

    func load(_ key: Key) -> [Int: CGImage]? {
        let url = fileURL(key)
        guard !Task.isCancelled,
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size >= 12, size <= Self.maximumFileBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count == size, data.prefix(8) == header else { return nil }
        let count = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) })
        guard count > 0, count <= Self.maximumCells else { return nil }
        var offset = 12
        var decoded: [Int: CGImage] = [:]
        decoded.reserveCapacity(count)
        for _ in 0..<count {
            guard !Task.isCancelled, offset + 8 <= data.count else { return nil }
            let cell = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
            let length = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)) })
            offset += 8
            guard cell >= 0, cell < Self.maximumCells,
                  length > 0, length <= Self.maximumEntryBytes,
                  offset + length <= data.count else { return nil }
            let slice = data.subdata(in: offset..<(offset + length))
            offset += length
            guard let source = CGImageSourceCreateWithData(slice as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            decoded[cell] = image
        }
        guard offset == data.count, !decoded.isEmpty else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return decoded
    }

    func save(_ request: SaveRequest) {
        guard !Task.isCancelled, !request.frames.isEmpty, request.frames.count <= Self.maximumCells else { return }
        var encoded: [(cell: UInt32, data: Data)] = []
        encoded.reserveCapacity(request.frames.count)
        for cell in request.frames.keys.sorted() {
            guard !Task.isCancelled, cell >= 0, cell < Self.maximumCells,
                  let image = request.frames[cell],
                  let jpeg = Self.encodeJPEG(image),
                  jpeg.count <= Self.maximumEntryBytes else { continue }
            encoded.append((UInt32(cell), jpeg))
        }
        guard !encoded.isEmpty else { return }
        let payloadBytes = encoded.reduce(12) { $0 + 8 + $1.data.count }
        guard payloadBytes <= Self.maximumFileBytes else { return }
        var data = header
        data.reserveCapacity(payloadBytes)
        var count = UInt32(encoded.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        for entry in encoded {
            var cell = entry.cell.littleEndian
            var length = UInt32(entry.data.count).littleEndian
            withUnsafeBytes(of: &cell) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(entry.data)
        }
        configuration.write(.init(data: data, url: fileURL(request.key)))
    }

    private func fileURL(_ key: Key) -> URL {
        configuration.directory.appendingPathComponent("\(key.id).brfs")
    }

    private static func encodeJPEG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.72]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
