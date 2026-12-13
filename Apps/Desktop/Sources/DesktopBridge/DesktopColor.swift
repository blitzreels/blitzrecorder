import Foundation

final class DesktopColor {
    static let shared = DesktopColor()
    private let lock = NSLock()
    private var cache: [DesktopGrade: URL] = [:]
    private let folder: URL

    private init() {
        let manager = FileManager.default
        folder = manager.temporaryDirectory.appendingPathComponent("BlitzRecorder-Color-" + UUID().uuidString, isDirectory: true)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        let previous = try? manager.contentsOfDirectory(at: manager.temporaryDirectory, includingPropertiesForKeys: Array(keys))
        for item in previous ?? [] {
            let prefix = "BlitzRecorder-Color-"
            guard item.lastPathComponent.hasPrefix(prefix),
                  UUID(uuidString: String(item.lastPathComponent.dropFirst(prefix.count))) != nil,
                  let values = try? item.resourceValues(forKeys: keys), values.isDirectory == true, values.isSymbolicLink == false,
                  let date = values.contentModificationDate, date.timeIntervalSinceNow < -86400 else { continue }
            let files = try? manager.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)
            for path in files ?? [] where ["cube", "brlut"].contains(path.pathExtension) {
                guard UUID(uuidString: path.deletingPathExtension().lastPathComponent) != nil,
                      (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                try? manager.removeItem(at: path)
            }
            if (try? manager.contentsOfDirectory(atPath: item.path))?.isEmpty == true {
                try? manager.removeItem(at: item)
            }
        }
    }

    static func texture(_ colors: [SIMD3<Float>]) -> Data {
        func code(_ value: Float) -> UInt16 { UInt16((max(0, min(1, value)) * 65535).rounded()) }
        let pixels = colors.map { SIMD4(code($0.x), code($0.y), code($0.z), UInt16.max) }
        return pixels.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    func paths(_ extras: Fields) throws -> [String: String] {
        let grades = try DesktopGrade.settings(extras)
        guard !grades.isEmpty else { return [:] }
        lock.lock()
        defer { lock.unlock() }
        var result: [String: String] = [:]
        for (role, grade) in grades {
            if let file = cache[grade], FileManager.default.fileExists(atPath: file.path) {
                result[role] = file.path
                continue
            }
            let colors = try grade.colors(DesktopLUT.resources)
            let manager = FileManager.default
            #if os(Windows)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            #else
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            #endif
            #if os(Windows)
            let file = folder.appendingPathComponent(UUID().uuidString + ".brlut")
            let data = Self.texture(colors)
            #else
            let file = folder.appendingPathComponent(UUID().uuidString + ".cube")
            var text = "LUT_3D_SIZE 33\n"
            text.reserveCapacity(1200000)
            for pixel in colors { text += "\(pixel.x) \(pixel.y) \(pixel.z)\n" }
            let data = Data(text.utf8)
            #endif
            try data.write(to: file, options: .atomic)
            if cache.count > 96 { cache.removeAll(keepingCapacity: true) }
            cache[grade] = file
            result[role] = file.path
        }
        return result
    }
}
