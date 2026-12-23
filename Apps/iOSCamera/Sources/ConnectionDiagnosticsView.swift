import BlitzRecorderCore
import BlitzRecorderDesign
import SwiftUI

struct ConnectionDiagnosticsView: View {
    @Bindable var store: CameraCompanionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Optional Mac Studio Pairing") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("BlitzRecorder Camera works standalone on your iPhone or iPad, and can also pair with BlitzRecorder on Mac over Wi‑Fi or USB‑C.")
                            .font(BlitzType.body)
                            .foregroundStyle(BlitzUI.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(store.pairingCode)
                            .font(BlitzType.largeTitle.monospacedDigit())
                            .tracking(6)
                            .foregroundStyle(BlitzUI.primaryText)
                            .textSelection(.enabled)
                        Text("Open BlitzRecorder on Mac, choose this device as the camera, and approve connection or enter this 6‑digit code.")
                            .font(BlitzType.caption)
                            .foregroundStyle(BlitzUI.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)

                    DiagnosticRow(title: "Status", value: store.connectionTitle)
                    DiagnosticRow(title: "Message", value: store.statusMessage)
                    DiagnosticRow(title: "Port", value: store.listeningPortLabel)
                }

                Section("Device") {
                    DiagnosticRow(title: "Camera format", value: store.captureFacts ?? "Auto")
                    DiagnosticRow(title: "Free space", value: store.freeStorageLabel)
                    DiagnosticRow(title: "Device temp", value: store.thermalStateLabel)
                    DiagnosticRow(title: "Saved clips", value: "\(store.pendingRecordingCount)")
                }

                Section {
                    Button("Find Mac on Local Network", systemImage: "arrow.clockwise") {
                        store.retryConnection()
                    }
                    .blitzButton(.secondary)
                    .listRowBackground(Color.clear)

                    Link(destination: BlitzRecorderProductIdentity.macInstallURL) {
                        Label("Learn about BlitzRecorder for Mac", systemImage: BlitzSymbols.openLink)
                    }
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.accent)
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(BlitzUI.panelBackground)
            .navigationTitle("Mac Studio")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct DiagnosticRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(BlitzType.captionEmphasis)
                .foregroundStyle(BlitzUI.secondaryText)
            Text(value)
                .font(BlitzType.body)
                .foregroundStyle(BlitzUI.primaryText)
                .textSelection(.enabled)
        }
    }
}
