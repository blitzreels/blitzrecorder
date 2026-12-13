import Foundation

struct BlitzReelsReceiptDestination: Equatable {
    let organizationID: String
    let userID: String
    let origin: String
}

struct BlitzReelsHandoffRecord: Codable {
    let fingerprint: String
    let organizationID: String
    let userID: String
    let origin: String
    let storageKey: String
    let idempotencyKey: String
    let fileName: String
    var uploaded: Bool
    var assetID: String?
    var projectID: String? = nil
    var projectURL: String? = nil
    var lookID: String? = nil
    var uploadedBytes: Int64?
    var sourcePath: String?
    var sentAt: Date?
    var editRevision: Int?

    var destination: BlitzReelsReceiptDestination {
        .init(organizationID: organizationID, userID: userID, origin: origin)
    }
}

struct BlitzReelsReceipts {
    enum Match {
        case completedExport(URL)
        case fingerprint(String)
    }

    struct Lookup {
        let destination: BlitzReelsReceiptDestination
        let match: Match
    }

    private var records: [BlitzReelsHandoffRecord] = []

    var hasCompletedUpload: Bool { records.contains { $0.assetID != nil || $0.projectID != nil } }

    var latestProjectHandoff: BlitzReelsHandoffRecord? {
        records.last { $0.projectID != nil && $0.projectURL != nil }
    }

    func latestProjectHandoff(destination: BlitzReelsReceiptDestination) -> BlitzReelsHandoffRecord? {
        records.last { $0.destination == destination && $0.projectID != nil && $0.projectURL != nil }
    }

    struct ProjectLookup {
        let destination: BlitzReelsReceiptDestination
        let revision: Int
        let lookID: String?
    }

    func completedProject(_ lookup: ProjectLookup) -> BlitzReelsHandoffRecord? {
        records.last { record in
            guard record.destination == lookup.destination, record.projectID != nil, record.projectURL != nil,
                  record.lookID == lookup.lookID else { return false }
            if let revision = record.editRevision { return revision == lookup.revision }
            return record.idempotencyKey.contains("-r\(lookup.revision)-")
        }
    }

    func latest(_ lookup: Lookup) -> BlitzReelsHandoffRecord? {
        switch lookup.match {
        case .fingerprint(let fingerprint):
            return records.last { $0.destination == lookup.destination && $0.fingerprint == fingerprint }
        case .completedExport(let url):
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let modified = attributes?[.modificationDate] as? Date
            return records.last { record in
                guard record.destination == lookup.destination, record.assetID != nil else { return false }
                if let path = record.sourcePath {
                    guard path == url.path else { return false }
                } else {
                    let legacyStem = URL(fileURLWithPath: record.fileName).deletingPathExtension().lastPathComponent
                    guard legacyStem == url.deletingPathExtension().lastPathComponent else { return false }
                }
                guard let modified, let sentAt = record.sentAt else { return true }
                return modified <= sentAt.addingTimeInterval(1)
            }
        }
    }

    struct Store {
        let url: URL

        init(takeDirectoryPath: String) {
            url = URL(fileURLWithPath: takeDirectoryPath).appendingPathComponent("blitzreels-exports.json")
        }

        func read() throws -> BlitzReelsReceipts {
            try Self.read(url)
        }

        func save(_ record: BlitzReelsHandoffRecord) throws {
            var error: NSError?
            var write: Result<Void, Error> = .success(())
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &error) { url in
                write = Result {
                    var history = try Self.read(url)
                    history.records.removeAll { $0.destination == record.destination && $0.fingerprint == record.fingerprint }
                    history.records.append(record)
                    try JSONEncoder().encode(history.records).write(to: url, options: .atomic)
                }
            }
            if let error { throw error }
            try write.get()
        }

        private static func read(_ url: URL) throws -> BlitzReelsReceipts {
            do {
                let records = try JSONDecoder().decode([BlitzReelsHandoffRecord].self, from: Data(contentsOf: url))
                return .init(records: records)
            } catch CocoaError.fileReadNoSuchFile {
                return .init()
            }
        }
    }

    init() {}

    private init(records: [BlitzReelsHandoffRecord]) {
        self.records = records
    }
}
