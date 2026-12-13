import BlitzRecorderEngine
import Foundation
import CProjectLock

struct LiveDocument: Codable, Sendable {
    struct Line: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var source: TranscriptWord.Source
        var start: Double
        var end: Double
        var text: String
        var speaker: String { source == .microphone ? "You" : "Call" }
        var plain: String { "[\(stamp(start))] \(speaker): \(text)" }
    }

    struct Notes: Codable, Equatable, Sendable {
        var summary = ""
        var decisions = [String]()
        var actionItems = [String]()
        var openQuestions = [String]()
        var followUpEmail: String?

        var markdown: String {
            var text = summary.isEmpty ? [] : ["## Summary\n\n" + summary]
            for (name, lines) in [("Decisions", decisions), ("To-dos", actionItems), ("Open questions", openQuestions)] where !lines.isEmpty {
                text.append("## " + name + "\n\n" + lines.map { "- " + $0 }.joined(separator: "\n"))
            }
            if let email = followUpEmail, !email.isEmpty { text.append("## Follow-up email\n\n" + email) }
            return text.joined(separator: "\n\n")
        }
    }

    struct Mark: Codable, Sendable {
        var id = UUID()
        let time: Double
        var title: String?
        var summary: String?
        var screenshot: String?

        var plain: String { "[\(stamp(time))] \(title ?? "Marked moment")" + (summary.map { ": " + $0 } ?? "") }
    }

    struct Screen: Codable, Sendable {
        var id = UUID()
        let time: Double
        let app: String
        let window: String?
        let text: String
        var links: [String]
        var plain: String {
            let name = [app, window].compactMap { $0 }.joined(separator: " · ")
            return "[\(stamp(time))] " + name + (text.isEmpty ? "" : ": " + text)
        }
    }

    var recording = false
    var language: String?
    var takeDirectory: String?
    var lines = [Line]()
    var notes = Notes()
    var screenMoments = [Screen]()
    var marks = [Mark]()
    var recap: Notes?

    static let filename = "live-notes.json"

    static func stamp(_ value: Double) -> String {
        let n = Int(min(1e9, max(0, value.isFinite ? value : 0)))
        if n >= 3600 { return String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) }
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    func transcript(_ minutes: Double?) -> String {
        let earliest = max(0, (lines.last?.end ?? 0) - (minutes ?? .infinity) * 60)
        return lines.lazy.filter { $0.end >= earliest }.map(\.plain).joined(separator: "\n")
    }

    var markdown: String {
        var parts = ["# Call notes", (recap ?? notes).markdown]
        for (name, items) in [("Marked moments", marks.map(\.plain)), ("On screen", screenMoments.map(\.plain))] where !items.isEmpty {
            parts.append("## " + name + "\n\n" + items.map { "- " + $0 }.joined(separator: "\n"))
        }
        parts += ["## Transcript", transcript(nil)]
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }

    static func hasRecordingMarker(_ directory: URL) -> Bool {
        let marker = directory.appendingPathComponent(".blitzrecorder-recording")
        #if os(Windows)
        return br_live_session_marker(marker.path) == 1
        #else
        return FileManager.default.fileExists(atPath: marker.path)
        #endif
    }

    static func available(_ directory: URL) -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    static func read(_ directory: URL) throws -> LiveDocument? {
        let path = directory.appendingPathComponent(filename)
        guard available(directory), FileManager.default.fileExists(atPath: path.path) else { return nil }
        let info = try path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 64000000 else {
            throw DesktopError.invalid("This recording’s notes cannot be opened.")
        }
        var value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
        value.takeDirectory = directory.path
        return value
    }

    func save(_ directory: URL) throws {
        guard Self.available(directory), directory.path == takeDirectory else {
            throw DesktopError.invalid("The recording moved. Its live notes could not be saved.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try Self.replace((encoder.encode(self), directory.appendingPathComponent(Self.filename)))
        try Self.replace((Data(markdown.utf8), directory.appendingPathComponent("live-notes.md")))
    }

    private static func replace(_ file: (data: Data, url: URL)) throws {
        #if os(Windows)
        guard let count = UInt32(exactly: file.data.count) else { throw DesktopError.invalid("The notes are too large.") }
        let scratch = file.url.deletingLastPathComponent().appendingPathComponent(".notes-\(UUID().uuidString).tmp")
        let result = file.data.withUnsafeBytes { bytes in
            br_save_project_file(scratch.path, file.url.path, bytes.baseAddress, count)
        }
        guard result == 1 else {
            throw DesktopError.invalid("Could not save \(file.url.lastPathComponent) (Windows \(-result)).")
        }
        #else
        try file.data.write(to: file.url, options: .atomic)
        #endif
    }

    mutating func addMark(_ time: Double) -> Bool {
        guard time.isFinite, time >= 0, !marks.contains(where: { abs($0.time - time) < 3 }) else { return false }
        marks.append(Mark(time: time))
        return true
    }

    mutating func nameMarks() {
        for index in marks.indices where marks[index].title == nil {
            let time = marks[index].time
            let nearby = lines.filter { $0.start <= time + 7 && $0.end >= time - 12 }
            let text = nearby.min { abs($0.end - time) < abs($1.end - time) }?.text
            marks[index].title = text.map { $0.split(whereSeparator: \.isWhitespace).prefix(9).joined(separator: " ") }
            if text == nil {
                marks[index].title = screenMoments.last { abs($0.time - time) < 5 }?.window
            }
        }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    mutating func append(_ incoming: [Line]) {
        for item in incoming where !item.text.isEmpty && item.start >= 0 && item.end >= item.start {
            let tokens = Self.words(item.text)
            guard !tokens.isEmpty else { continue }
            let matches = lines.indices.reversed().prefix(32).first { index in
                let current = lines[index]
                guard current.end + 1.2 >= item.start, item.end + 1.2 >= current.start else { return false }
                let previous = Self.words(current.text)
                if tokens == previous && abs(current.start - item.start) < 1 { return true }
                guard current.source != item.source, min(previous.count, tokens.count) >= 4 else { return false }
                let common = Set(previous).intersection(tokens).count
                return Double(common) / Double(max(Set(tokens).count, Set(previous).count)) > 0.8
            }
            if let matches {
                if item.source == .systemAudio && lines[matches].source == .microphone { lines[matches] = item }
                continue
            }
            if let index = lines.lastIndex(where: { $0.source == item.source }),
               lines[index].end > item.start - 1.5, lines[index].end <= item.start + 0.1,
               item.end - lines[index].start < 30, lines[index].text.count + item.text.count < 310,
               !".!?。！？".contains(lines[index].text.last ?? ".") {
                lines[index].text += " " + item.text
                lines[index].end = item.end
            } else {
                lines.append(item)
            }
        }
        if !incoming.isEmpty { lines.sort { $0.start < $1.start } }
    }
}
