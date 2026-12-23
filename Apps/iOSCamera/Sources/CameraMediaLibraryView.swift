import BlitzRecorderCore
import BlitzRecorderDesign
import SwiftUI

struct CameraMediaLibraryView: View {
    @Bindable var store: CameraCompanionStore
    var onOpenCamera: () -> Void = {}
    var onShowMacPairing: () -> Void = {}
    @State private var confirmsDeleteAll = false
    @State private var feedbackMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if let feedbackMessage {
                    Section {
                        Label(feedbackMessage, systemImage: "checkmark.circle.fill")
                            .font(BlitzType.label)
                            .foregroundStyle(BlitzUI.accent)
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                if store.pendingRecordings.isEmpty {
                    BlitzEmptyState(configuration: .init(
                        symbol: BlitzSymbols.library,
                        title: "No clips yet",
                        detail: "Record a 4K creator take on the Camera tab, or pair wirelessly with BlitzRecorder on your Mac.",
                        action: .init(title: "Record a Take", run: onOpenCamera)
                    ))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(store.pendingRecordings) { recording in
                            clipRow(recording)
                        }
                    } header: {
                        Text(summary)
                            .font(BlitzType.captionEmphasis)
                            .foregroundStyle(BlitzUI.secondaryText)
                            .textCase(nil)
                    }
                }

                Section {
                    Button(action: onShowMacPairing) {
                        HStack(spacing: 12) {
                            Image(systemName: "laptopcomputer.and.iphone")
                                .font(BlitzType.headline)
                                .foregroundStyle(BlitzUI.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(store.hasCompletedPairing ? store.connectionTitle : "Pair with BlitzRecorder on Mac")
                                    .font(BlitzType.navigation)
                                    .foregroundStyle(BlitzUI.primaryText)
                                Text("Optional wireless or USB‑C multi-cam studio preview and automatic master transfer.")
                                    .font(BlitzType.caption)
                                    .foregroundStyle(BlitzUI.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(BlitzType.caption)
                                .foregroundStyle(BlitzUI.tertiaryText)
                        }
                        .padding(14)
                        .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
                    }
                    .buttonStyle(BlitzPressButtonStyle())

                    Toggle("Keep Mac takes on device after transfer", isOn: $store.keepsRecordingsAfterMacImport)
                        .toggleStyle(.blitzSwitch)

                    BlitzReelsLibraryCompanionRow {
                        Task {
                            _ = await BlitzReelsCompanionHandoff.perform(.init())
                        }
                    }

                    if !store.pendingRecordings.isEmpty {
                        Button("Delete All Clips", systemImage: BlitzSymbols.delete, role: .destructive) {
                            confirmsDeleteAll = true
                        }
                        .blitzButton(.quiet)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(BlitzUI.projectLibraryBackground)
            .navigationTitle("Clips")
            .confirmationDialog(
                "Delete all clips?",
                isPresented: $confirmsDeleteAll,
                titleVisibility: .visible
            ) {
                Button("Delete All", role: .destructive) {
                    store.deleteAllPendingRecordings()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes \(clipCount) from this device. Clips already saved to Photos or imported on your Mac stay untouched.")
            }
        }
        .modifier(MinimizesTabBarOnScroll())
    }

    private var clipCount: String {
        store.pendingRecordingCount == 1 ? "1 clip" : "\(store.pendingRecordingCount) clips"
    }

    private var summary: String {
        let freeSpace = store.freeStorageLabel == "Checking space" ? nil : "\(store.freeStorageLabel) free"
        return [clipCount, freeSpace].compactMap { $0 }.joined(separator: " · ")
    }

    private func clipRow(_ recording: CameraPendingRecording) -> some View {
        NavigationLink {
            CameraRecordingPlaybackView(
                recording: recording,
                retryImport: { store.retryPendingImport(recording) },
                delete: { store.deletePendingRecording(recording) },
                onClipsMutated: { message in
                    store.refreshPendingRecordings()
                    store.refreshDeviceState()
                    feedbackMessage = message
                }
            )
        } label: {
            RecordingLibraryRow(recording: recording)
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Delete", systemImage: BlitzSymbols.delete, role: .destructive) {
                store.deletePendingRecording(recording)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button("Save to Photos", systemImage: BlitzSymbols.saveToMac) {
                Task {
                    do {
                        try await CameraPhotoLibraryExporter.saveVideoToPhotos(at: recording.url)
                        feedbackMessage = "Saved clip to Photos"
                    } catch {
                        feedbackMessage = error.localizedDescription
                    }
                }
            }
            Button("Caption in BlitzReels", systemImage: "sparkles") {
                Task {
                    let outcome = await BlitzReelsCompanionHandoff.perform(.init(clipURL: recording.url))
                    switch outcome {
                    case .openedInstalledApp(let saved), .presentedAppStore(let saved):
                        if saved {
                            feedbackMessage = "Saved clip to Photos for BlitzReels"
                        }
                    }
                }
            }
            .tint(BlitzUI.accent)

            if recording.canSendToMac {
                Button("Send to Mac", systemImage: "arrow.clockwise") {
                    store.retryPendingImport(recording)
                }
            }
        }
        .contextMenu {
            ShareLink(item: recording.url) {
                Label("Share Clip", systemImage: BlitzSymbols.export)
            }
            Button("Save to Photos", systemImage: BlitzSymbols.saveToMac) {
                Task {
                    do {
                        try await CameraPhotoLibraryExporter.saveVideoToPhotos(at: recording.url)
                        feedbackMessage = "Saved clip to Photos"
                    } catch {
                        feedbackMessage = error.localizedDescription
                    }
                }
            }
            Button("Caption in BlitzReels", systemImage: "sparkles") {
                Task {
                    let outcome = await BlitzReelsCompanionHandoff.perform(.init(clipURL: recording.url))
                    switch outcome {
                    case .openedInstalledApp(let saved), .presentedAppStore(let saved):
                        if saved {
                            feedbackMessage = "Saved clip to Photos for BlitzReels"
                        }
                    }
                }
            }
            if recording.canSendToMac {
                Button("Send to Mac", systemImage: "arrow.clockwise") {
                    store.retryPendingImport(recording)
                }
            }
            Button("Delete", systemImage: BlitzSymbols.delete, role: .destructive) {
                store.deletePendingRecording(recording)
            }
        }
    }
}

private struct MinimizesTabBarOnScroll: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}

#Preview("Clips") {
    CameraMediaLibraryView(store: CameraCompanionStore())
}
