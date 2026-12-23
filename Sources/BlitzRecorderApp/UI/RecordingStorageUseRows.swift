import SwiftUI

/// How much disk space recordings take, with the two ways to get some back: the largest recordings, and audio
/// backups the recordings no longer need.
struct RecordingStorageUseRows: View {
    @Bindable var vm: RecorderViewModel
    let canEdit: Bool
    @State private var use: RecordingStorageUse?
    @State private var outcome: RecordingStorageUse.TrashOutcome?
    @State private var isConfirming = false
    @State private var isMoving = false

    private struct MeasureID: Equatable {
        let takes: [URL]
        let canEdit: Bool
    }

    private var takes: [URL] { vm.recentProjects.map(\.takeDirectory) }

    var body: some View {
        VStack(spacing: 0) {
            BlitzAdaptiveRow {
                SettingsRowLabel(.init(title: "Space used", detail: spaceUsed))
                Button("Show Largest") { vm.showLargestRecordings() }
                    .blitzButton(.secondary)
                    .fixedSize()
                    .help("Open your library with the largest recordings first")
            }
            .settingsRow()

            if let backups {
                SettingsRowDivider()
                BlitzAdaptiveRow {
                    SettingsRowLabel(.init(title: "Spare audio backups", detail: backups))
                    if let use, !use.spareBackups.isEmpty {
                        Button("Move to Trash…") { isConfirming = true }
                            .blitzButton(.secondary)
                            .fixedSize()
                            .disabled(!canEdit || isMoving)
                            .help("Move these backups to the Trash")
                    }
                }
                .settingsRow()
            }
        }
        .task(id: MeasureID(takes: takes, canEdit: canEdit)) { await measure() }
        .confirmationDialog(
            "Move \(Self.size(use?.spareBytes ?? 0)) of audio backups to the Trash?",
            isPresented: $isConfirming, titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) { Task { await trash() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your recordings keep all their sound. The space is free once you empty the Trash.")
        }
    }

    private var spaceUsed: String {
        guard let use else { return "Measuring…" }
        let count = "\(use.recordingCount) recording\(use.recordingCount == 1 ? "" : "s")"
        return "\(Self.size(use.totalBytes)) on disk · \(count)"
    }

    private var backups: String? {
        if isMoving { return "Moving to Trash…" }
        if let outcome {
            let moved = outcome.movedBytes > 0
                ? "\(Self.size(outcome.movedBytes)) moved. Empty the Trash to free the space." : nil
            let failed = outcome.failures > 0
                ? "\(outcome.failures) could not be moved and \(outcome.failures == 1 ? "was" : "were") left in place." : nil
            return [moved, failed].compactMap { $0 }.joined(separator: " ")
        }
        guard let use, !use.spareBackups.isEmpty else { return nil }
        let count = use.spareBackups.count
        return "\(Self.size(use.spareBytes)) in \(count) recording\(count == 1 ? "" : "s"). "
            + "Second copies of sound those recordings already have."
    }

    private func measure() async {
        guard canEdit else { return }
        let request = RecordingStorageUse.Request(takeDirectories: takes, libraries: vm.settings.projectLibraries)
        let work = Task.detached(priority: .utility) { await RecordingStorageUse.measure(request) }
        let measured = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        use = measured
    }

    private func trash() async {
        guard canEdit, !isMoving, let use else { return }
        isMoving = true
        let request = RecordingStorageUse.TrashRequest(backups: use.spareBackups, libraries: vm.settings.projectLibraries)
        outcome = await Task.detached(priority: .userInitiated) { await RecordingStorageUse.trash(request) }.value
        await measure()
        isMoving = false
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
