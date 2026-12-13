import Foundation

extension LiveDocument {
    mutating func observe(_ event: (fields: Fields, allowed: Bool)) throws -> Bool {
        guard let time = event.fields["time"] as? Double, time.isFinite, time >= 0, time < 1e9 else {
            throw DesktopError.invalid("Choose a moment in the recording.")
        }
        let marked = event.fields["action"] as? String == "mark" && addMark(time)
        guard event.allowed else { return marked }
        var changed = marked
        let text = String((event.fields["text"] as? String ?? "").prefix(2048)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, text != screenMoments.last?.text, screenMoments.count < 3600 {
            let links = text.split(whereSeparator: \.isWhitespace).compactMap { part -> String? in
                guard part.hasPrefix("https://"), let link = URL(string: String(part)), link.host != nil else { return nil }
                return link.absoluteString
            }
            let window = (event.fields["window"] as? String).map { String($0.prefix(180)) }
            screenMoments.append(.init(time: time, app: "Screen", window: window, text: text,
                                       links: Array(links.prefix(8))))
            changed = true
        }
        if let base64 = event.fields["image"] as? String, base64.count < 2_500_000,
           let index = marks.lastIndex(where: { abs($0.time - time) < 0.25 && $0.screenshot == nil }),
           let image = Data(base64Encoded: base64), image.starts(with: [255, 216, 255]), image.suffix(2) == Data([255, 217]),
           let takeDirectory {
            let root = URL(fileURLWithPath: takeDirectory, isDirectory: true)
            let folder = root.appendingPathComponent("live-notes", isDirectory: true)
            guard Self.available(root) else { throw DesktopError.invalid("This recording moved.") }
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            guard Self.available(folder) else { throw DesktopError.invalid("Choose a local notes folder.") }
            let name = "mark-\(Int(time)).jpg"
            try image.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
            marks[index].screenshot = "live-notes/" + name
            changed = true
        }
        return changed
    }

    static func thumbnail(_ request: Fields) throws -> Fields {
        guard let path = request["directory"] as? String, !path.isEmpty,
              let name = request["image"] as? String, name.range(of: #"^live-notes/mark-[0-9]+\.jpg$"#, options: .regularExpression) != nil
        else { throw DesktopError.invalid("Choose a marked moment.") }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let file = root.appendingPathComponent(name)
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard available(root), available(file.deletingLastPathComponent()), info.isRegularFile == true,
              info.isSymbolicLink != true, let size = info.fileSize, size < 8_000_000 else {
            throw DesktopError.invalid("This screenshot is unavailable.")
        }
        return ["jpeg": try Data(contentsOf: file).base64EncodedString()]
    }
}
