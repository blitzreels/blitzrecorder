import AppKit
import Foundation

/// Capture events kept in Library/Logs/BlitzRecorder/capture.log (inside the app container), so a take that went
/// wrong can be explained afterwards. The system log drops most of them within hours.
enum CaptureLog {
    private static let queue = DispatchQueue(label: "blitzrecorder.capture-log", qos: .utility)
    private static let maximumBytes: UInt64 = 5 << 20

    /// Tests write to a log of their own, so their made-up takes never mix into the log of a real take.
    static let url: URL = {
        guard NSClassFromString("XCTestCase") == nil else {
            return FileManager.default.temporaryDirectory.appendingPathComponent("BlitzRecorderTests/capture.log")
        }
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return library.appendingPathComponent("Logs/BlitzRecorder/capture.log")
    }()

    static var directory: URL { url.deletingLastPathComponent() }

    private static let timeStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
    private static let maximumNotedOnce = 500
    private static var notedOnce = Set<String>()

    static func note(_ message: String) {
        NSLog("%@", message)
        let line = "\(Date().formatted(timeStyle)) \(message)\n"
        queue.async { append(line) }
    }

    struct Failure {
        let what: String
        let error: any Error
    }

    /// A failure the app carried on from, written once: see `noteOnce`.
    static func failure(_ failure: Failure) {
        let error = failure.error as NSError
        noteOnce("\(failure.what) failed: \(error.localizedDescription) [\(error.domain) \(error.code)]")
    }

    /// Writes a line the first time it comes up while the app runs. A check that repeats, such as a folder read
    /// on every library refresh, would otherwise fill the log with the same line.
    static func noteOnce(_ message: String) {
        let time = Date().formatted(timeStyle)
        queue.async {
            if notedOnce.count >= maximumNotedOnce { notedOnce.removeAll() }
            guard notedOnce.insert(message).inserted else { return }
            NSLog("%@", message)
            append("\(time) \(message)\n")
        }
    }

    /// Shows the log in Finder, or its folder while nothing has been logged yet.
    static func reveal() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(directory)
        }
    }

    private static func append(_ line: String) {
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > maximumBytes {
            let previous = url.deletingLastPathComponent().appendingPathComponent("capture.previous.log")
            try? manager.removeItem(at: previous)
            try? manager.moveItem(at: url, to: previous)
        }
        let data = Data(line.utf8)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? data.write(to: url)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}

extension Result where Failure == any Error {
    /// The value, or nil once the failure is in the capture log: for a step the app carries on without.
    @discardableResult
    func noted(as what: String) -> Success? {
        switch self {
        case .success(let value):
            return value
        case .failure(let error):
            CaptureLog.failure(.init(what: what, error: error))
            return nil
        }
    }
}
