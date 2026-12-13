import BlitzRecorderDomain
import Foundation

enum LibraryMetrics {
    static func recording(in folder: URL) -> Fields {
        let manager = FileManager.default
        let paths = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
        var size: Int64 = 0
        var duration = 0.0
        for path in paths where !path.hasPrefix(".") {
            let file = folder.appendingPathComponent(path)
            guard let attrs = try? manager.attributesOfItem(atPath: file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attrs[.size] as? NSNumber else { continue }
            size += bytes.int64Value
            if ["camera.mp4", "screen.mp4", "camera.mov", "screen.mov"].contains(path),
               let seconds = try? movieSeconds(at: file) {
                duration = max(duration, seconds)
            }
        }
        let assets = ProjectBackgroundImage.projectFolder(folder)
        if ProjectBackgroundImage.isFolder(assets) {
            for name in (try? manager.contentsOfDirectory(atPath: assets.path)) ?? [] {
                guard let image = ProjectBackgroundImage("image:" + name), let file = image.file(in: assets),
                      let attrs = try? manager.attributesOfItem(atPath: file.path),
                      let bytes = attrs[.size] as? NSNumber else { continue }
                size += bytes.int64Value
            }
        }
        return ["directory": folder.path, "bytes": size, "duration": duration]
    }

    static func movieSeconds(at file: URL) throws -> Double? {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var end = try reader.seekToEnd()
        var start: UInt64 = 0
        var inMovie = false
        for _ in 0..<1024 {
            guard start <= end, end - start >= 8 else { return nil }
            try reader.seek(toOffset: start)
            let data = try reader.read(upToCount: Int(min(end - start, 48))) ?? Data()
            guard data.count >= 8 else { return nil }
            func number(_ range: Range<Int>) -> UInt64 {
                data[range].reduce(0) { ($0 << 8) | UInt64($1) }
            }
            let size = number(0..<4)
            let header = size == 1 ? 16 : 8
            guard data.count >= header else { return nil }
            let length = size == 1 ? number(8..<16) : size == 0 ? end - start : size
            guard length >= UInt64(header), length <= end - start else { return nil }
            let type = String(decoding: data[4..<8], as: UTF8.self)
            if !inMovie && type == "moov" {
                end = start + length
                start += UInt64(header)
                inMovie = true
                continue
            }
            if inMovie && type == "mvhd" {
                let available = min(data.count, Int(min(length, 48)))
                guard available > header, data[header] < 2 else { return nil }
                let wide = data[header] == 1
                let offset = header + (wide ? 20 : 12)
                let last = offset + (wide ? 12 : 8)
                guard available >= last else { return nil }
                let timescale = number(offset..<offset + 4)
                let ticks = number(offset + 4..<last)
                guard timescale > 0, ticks > 0, ticks != (wide ? UInt64.max : UInt64(UInt32.max)) else { return nil }
                return Double(ticks) / Double(timescale)
            }
            start += length
        }
        return nil
    }
}
