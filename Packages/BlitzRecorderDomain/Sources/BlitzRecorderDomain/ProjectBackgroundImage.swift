import Foundation

public struct ProjectBackgroundImage: Sendable, Hashable {
    public let name: String
    public let blur: Double

    public init?(_ style: String) {
        let parts = style.components(separatedBy: "|")
        guard let raw = parts.first, raw.hasPrefix("image:"), parts.count <= 2 else { return nil }
        let name = String(raw.dropFirst(6))
        let elements = name.components(separatedBy: ".")
        guard elements.count == 2, elements[0].utf8.count == 36, UUID(uuidString: elements[0]) != nil,
              ["jpg", "jpeg", "png"].contains(elements[1].lowercased()) else { return nil }
        switch parts.dropFirst().first {
        case nil, "blur=none": blur = 0
        case "blur=light": blur = 0.012
        case "blur=strong": blur = 0.035
        default: return nil
        }
        self.name = name
    }

    public static let maxBytes = 32 * 1024 * 1024

    public static func isFolder(_ url: URL) -> Bool {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return info[.type] as? FileAttributeType == .typeDirectory
    }

    public static func projectFolder(_ directory: URL) -> URL {
        directory.appendingPathComponent("Backgrounds", isDirectory: true)
    }

    public func file(in folder: URL) -> URL? {
        let url = folder.appendingPathComponent(name)
        guard #available(macOS 10.15.4, iOS 13.4, *), Self.isFolder(folder),
              let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let bytes = info[.size] as? NSNumber, bytes.int64Value > 8, bytes.int64Value <= Self.maxBytes,
              let reader = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? reader.close() }
        guard let header = try? reader.read(upToCount: 8) else { return nil }
        let png = name.lowercased().hasSuffix(".png")
        guard png ? header.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) : header.starts(with: [255, 216, 255]) else {
            return nil
        }
        return url
    }

    @discardableResult
    public func copyIfNeeded(from source: URL, to destination: URL) throws -> URL? {
        if let existing = file(in: destination) { return existing }
        guard let original = file(in: source) else { return nil }
        let manager = FileManager.default
        if !manager.fileExists(atPath: destination.path) {
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        guard Self.isFolder(destination) else { throw CocoaError(.fileWriteInvalidFileName) }
        let target = destination.appendingPathComponent(name)
        let temporary = destination.appendingPathComponent(".\(UUID().uuidString).tmp")
        try manager.copyItem(at: original, to: temporary)
        defer { try? manager.removeItem(at: temporary) }
        do {
            try manager.moveItem(at: temporary, to: target)
        } catch {
            if let existing = file(in: destination) { return existing }
            throw error
        }
        return target
    }
}
