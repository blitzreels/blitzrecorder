import Foundation
import MetricKit

/// What the running app is doing, kept on disk while it runs. A clean quit removes it, so finding one at launch
/// means the last session crashed, was force quit or lost power, and the capture log says so.
enum AppSession {
    private struct Record: Codable {
        let processID: Int32
        let version: String
        let startedAt: Date
        var isRecording: Bool
    }

    private static let queue = DispatchQueue(label: "blitzrecorder.app-session", qos: .utility)
    private static var current: Record?

    private static var url: URL {
        let name = Bundle.main.bundleIdentifier ?? "BlitzRecorder"
        return CaptureLog.directory.appendingPathComponent("session-\(name).json")
    }

    static func begin() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let record = Record(processID: getpid(), version: "\(version) (\(build))", startedAt: Date(), isRecording: false)
        queue.async {
            noteUnexpectedEnd()
            current = record
            write(record)
        }
    }

    static func setRecording(_ isRecording: Bool) {
        queue.async {
            guard var record = current, record.isRecording != isRecording else { return }
            record.isRecording = isRecording
            current = record
            write(record)
        }
    }

    static func end() {
        queue.sync {
            current = nil
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func noteUnexpectedEnd() {
        guard let data = try? Data(contentsOf: url),
              let last = try? decoder.decode(Record.self, from: data),
              last.processID == getpid() || kill(last.processID, 0) != 0 else { return }
        let started = last.startedAt.formatted(.iso8601)
        CaptureLog.note("The last session (version \(last.version), started \(started)) ended without quitting"
            + (last.isRecording ? " while a take was being recorded" : "")
            + ": a crash, a force quit or a power loss.")
    }

    private static func write(_ record: Record) {
        try? FileManager.default.createDirectory(at: CaptureLog.directory, withIntermediateDirectories: true)
        Result { try encoder.encode(record).write(to: url, options: .atomic) }
            .noted(as: "Saving the session record")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// Crash and hang reports macOS collects for the app and hands over on a later launch. Each is saved next to the
/// capture log, so a problem report carries the stack of a crash nobody was watching.
final class SystemProblemReports: NSObject, MXMetricManagerSubscriber {
    static let shared = SystemProblemReports()
    private static let maximumKept = 20

    private var directory: URL {
        CaptureLog.directory.appendingPathComponent("system-reports", isDirectory: true)
    }

    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        for payload in payloads {
            let name = "\(Int(payload.timeStampEnd.timeIntervalSince1970)).json"
            guard Result(catching: { try payload.jsonRepresentation().write(to: directory.appendingPathComponent(name)) })
                .noted(as: "Saving a system problem report") != nil else { continue }
            let counts = [
                ("crash", payload.crashDiagnostics?.count ?? 0),
                ("hang", payload.hangDiagnostics?.count ?? 0),
                ("CPU overuse", payload.cpuExceptionDiagnostics?.count ?? 0),
                ("disk overuse", payload.diskWriteExceptionDiagnostics?.count ?? 0)
            ].filter { $0.1 > 0 }.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
            CaptureLog.note("macOS reported \(counts.isEmpty ? "a problem" : counts): system-reports/\(name)")
        }
        let reports = ((try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in reports.dropFirst(Self.maximumKept) { try? manager.removeItem(at: old) }
    }
}
