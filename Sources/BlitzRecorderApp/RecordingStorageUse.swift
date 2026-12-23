import Foundation

/// The disk space the library's recordings take, and the audio backups among it that can go: a take whose audio
/// file was rebuilt keeps the backup it was rebuilt from, which can be larger than the recording's own sound.
struct RecordingStorageUse: Equatable, Sendable {
    struct SpareBackup: Equatable, Sendable {
        let audioURL: URL
        let bytes: Int64

        var directory: URL { TakeRecoveryFiles.audioSegments(audioURL: audioURL) }
    }

    struct Request: Sendable {
        let takeDirectories: [URL]
        let libraries: [RecordingStorageLocation]
    }

    struct TrashRequest: Sendable {
        let backups: [SpareBackup]
        let libraries: [RecordingStorageLocation]
    }

    struct TrashOutcome: Equatable, Sendable {
        var movedBytes: Int64 = 0
        var failures = 0
    }

    let recordingCount: Int
    let totalBytes: Int64
    let spareBackups: [SpareBackup]

    var spareBytes: Int64 { spareBackups.reduce(0) { $0 + $1.bytes } }

    static func measure(_ request: Request) async -> Self {
        let access = OutputDirectoryAccess(locations: request.libraries)
        defer { access.stop() }
        var count = 0
        var total: Int64 = 0
        var spare: [SpareBackup] = []
        for take in Set(request.takeDirectories.map(\.standardizedFileURL)) {
            guard !Task.isCancelled else { break }
            guard FileManager.default.fileExists(atPath: take.path) else { continue }
            count += 1
            total += allocatedBytes(in: take)
            spare += await spareBackups(in: take)
        }
        return .init(recordingCount: count, totalBytes: total, spareBackups: spare)
    }

    /// Moves the backups to the Trash. Each one is checked again first: the recording may have changed since.
    static func trash(_ request: TrashRequest) async -> TrashOutcome {
        let access = OutputDirectoryAccess(locations: request.libraries)
        defer { access.stop() }
        var outcome = TrashOutcome()
        for backup in request.backups {
            let take = backup.audioURL.deletingLastPathComponent()
            guard await isSpare(backup.audioURL) else {
                outcome.failures += 1
                continue
            }
            do {
                try FileManager.default.trashItem(at: backup.directory, resultingItemURL: nil)
                TakeRecoveryFiles.removeEmptyFolders(
                    takeRecoveryDirectory: TakeRecoveryFiles.directory(takeDirectory: take)
                )
                outcome.movedBytes += backup.bytes
            } catch {
                CaptureLog.failure(.init(what: "Moving the audio backup of \(take.lastPathComponent) to the Trash",
                                         error: error))
                outcome.failures += 1
            }
        }
        return outcome
    }

    private static func spareBackups(in take: URL) async -> [SpareBackup] {
        let recovery = TakeRecoveryFiles.directory(takeDirectory: take)
        let kept = TakeRecoveryFiles.keptAudioSegments(takeRecoveryDirectory: recovery)
        guard !kept.isEmpty else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: take, includingPropertiesForKeys: nil)) ?? []
        var spare: [SpareBackup] = []
        for backup in kept {
            let track = files.first {
                TakeRecoveryFiles.audioSegments(audioURL: $0).lastPathComponent == backup.lastPathComponent
                    && audioExtensions.contains($0.pathExtension.lowercased())
            }
            guard let track, await isSpare(track) else { continue }
            spare.append(.init(audioURL: track, bytes: allocatedBytes(in: backup)))
        }
        return spare
    }

    /// A take that still has its journal or a recovered copy is being saved or was interrupted: its backup stays.
    private static func isSpare(_ audioURL: URL) async -> Bool {
        let take = audioURL.deletingLastPathComponent()
        let isUnsettled = [TakeRecoveryFiles.journal(takeDirectory: take),
                           TakeRecoveryFiles.recoveredMarker(takeDirectory: take)]
            .contains { FileManager.default.fileExists(atPath: $0.path) }
        guard !isUnsettled, TakeRecoveryFiles.isKept(audioSegments: TakeRecoveryFiles.audioSegments(audioURL: audioURL))
        else { return false }
        let lastBuild = TakeSyncJournal.events(in: take).last {
            $0.track == audioURL.lastPathComponent
                && [.audioBuilt, .audioRebuilt, .audioKept, .audioRebuildFailed].contains($0.kind)
        }
        guard lastBuild?.kind == .audioRebuilt else { return false }
        return await AudioBackupCheck.fileCoversBackup(audioURL)
    }

    private static let audioExtensions: Set<String> = ["m4a", "wav", "caf", "aac", "mov"]

    private static func allocatedBytes(in directory: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else {
            return 0
        }
        var total: Int64 = 0
        while let file = files.nextObject() as? URL {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}
