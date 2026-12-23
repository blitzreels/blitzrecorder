import BlitzRecorderCore
import BlitzRecorderDesign
import SwiftUI
import UIKit

enum CameraCompanionTab: Hashable {
    case recordings
    case library

    init?(url: URL) {
        guard url.scheme == RemoteCameraConstants.companionURLScheme else {
            return nil
        }

        switch url.host?.lowercased() {
        case "library":
            self = .library
        default:
            self = .recordings
        }
    }
}

struct CameraCompanionView: View {
    @Bindable var store: CameraCompanionStore
    @Binding var selectedTab: CameraCompanionTab
    @Environment(\.openURL) private var openURL
    @State private var showsDiagnostics = false
    @State private var showsTeleprompterEditor = false
    @State private var showsCameraControls = false
    @AppStorage("onboarding.completed") private var hasCompletedOnboarding = false

    var body: some View {
        let presentation = store.cameraPresentation
        TabView(selection: $selectedTab) {
            Tab("Camera", systemImage: "camera", value: CameraCompanionTab.recordings) {
                cameraTab(presentation)
            }
            Tab("Clips", systemImage: BlitzSymbols.library, value: CameraCompanionTab.library) {
                CameraMediaLibraryView(
                    store: store,
                    onOpenCamera: { selectedTab = .recordings },
                    onShowMacPairing: { showsDiagnostics = true }
                )
            }
        }
        .tint(BlitzUI.accent)
        .preferredColorScheme(selectedTab == .recordings ? .dark : nil)
        .sheet(isPresented: $showsDiagnostics) {
            ConnectionDiagnosticsView(store: store)
        }
        .sheet(isPresented: $showsTeleprompterEditor) {
            StandaloneTeleprompterEditorSheet(store: store)
        }
        .sheet(isPresented: $showsCameraControls) {
            StandaloneCameraControlsSheet(store: store)
        }
        .fullScreenCover(isPresented: Binding(
            get: { !hasCompletedOnboarding && !store.hasPairedMac && store.pairingStep == .waitingForMac },
            set: {
                if !$0 {
                    completeOnboarding()
                }
            }
        )) {
            CompanionOnboardingView(finish: completeOnboarding)
        }
        .onChange(of: selectedTab) { _, nextTab in
            store.setCameraTabVisible(nextTab == .recordings)
        }
        .onChange(of: presentation.isRecording) { _, isRecording in
            if isRecording { selectedTab = .recordings }
        }
    }

    private func completeOnboarding() {
        hasCompletedOnboarding = true
        Task { await store.activateStandaloneCameraIfNeeded() }
    }

    private func cameraTab(_ presentation: CompanionCameraPresentation) -> some View {
        CompanionCameraOverlay(presentation: presentation, actions: .init(
            startRecording: { Task { await store.startStandaloneRecording() } },
            stop: { store.stopFromPhone() },
            togglePause: { store.togglePauseFromPhone() },
            markMoment: { store.markMomentFromPhone() },
            selectLens: { lens in store.selectStandaloneLens(lens) },
            flipLens: { store.flipFrontRearLens() },
            toggleTorch: { store.toggleStandaloneTorch() },
            openTeleprompter: {
                if store.teleprompter.trimmedText.isEmpty {
                    showsTeleprompterEditor = true
                } else if !store.teleprompter.isEnabled {
                    store.teleprompter.isEnabled = true
                } else {
                    showsTeleprompterEditor = true
                }
            },
            toggleTeleprompterScroll: {
                store.isTeleprompterScrolling.toggle()
            },
            resetTeleprompterScroll: {
                store.isTeleprompterScrolling = false
                store.teleprompterResetToken += 1
            },
            openCameraControls: { showsCameraControls = true },
            openClips: { selectedTab = .library },
            saveLastClipToPhotos: {
                guard let clip = store.lastSavedStandaloneClip else { return }
                Task {
                    do {
                        try await CameraPhotoLibraryExporter.saveVideoToPhotos(at: clip.url)
                        store.lastSavedStandaloneClip = nil
                        store.standaloneStatusBanner = "Saved clip to Photos"
                    } catch {
                        store.standaloneStatusBanner = error.localizedDescription
                    }
                }
            },
            dismissLastClipBanner: {
                store.lastSavedStandaloneClip = nil
                store.standaloneStatusBanner = nil
            },
            openSystemSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            },
            approveMac: { store.approvePendingMac() },
            useCode: { store.pairPendingMacWithCode() },
            declineMac: { store.declinePendingMac() },
            findMac: { store.retryConnection() },
            showDetails: { showsDiagnostics = true }
        ))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { cameraBackground }
        .toolbarVisibility(presentation.isRecording ? .hidden : .automatic, for: .tabBar)
        .statusBarHidden(presentation.isRecording)
    }

    @ViewBuilder
    private var cameraBackground: some View {
        if store.isLiveCameraPreviewEnabled {
            CameraPreview(
                session: store.camera.session,
                focusCandidates: store.camera.cinematicFocusCandidates,
                onTap: { point in
                    store.focusCinematic(at: point, lockFocus: false)
                },
                onLongPress: { point in
                    store.focusCinematic(at: point, lockFocus: true)
                }
            )
            .ignoresSafeArea()
        } else {
            StudioViewfinderBackdrop()
                .ignoresSafeArea()
        }
    }
}

private struct StudioViewfinderBackdrop: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: [
                        BlitzUI.panelBackground,
                        BlitzUI.canvasBackground
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [
                        BlitzUI.accent.opacity(0.22),
                        BlitzUI.trackCamera.opacity(0.10),
                        .clear
                    ],
                    center: .center,
                    startRadius: 24,
                    endRadius: 340
                )
                #if targetEnvironment(simulator)
                let ratio = proxy.size.width / max(1, proxy.size.height)
                let simName: String = if ratio > 1.05 {
                    "creator_landscape.jpg"
                } else if ratio > 0.66 {
                    "creator_ipad.jpg"
                } else {
                    "creator_vertical.jpg"
                }
                if let uiImage = UIImage(contentsOfFile: "/private/tmp/blitz-sim-studio/\(simName)")
                    ?? UIImage(contentsOfFile: "/tmp/blitz-sim-studio/\(simName)") {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
                #endif
            }
        }
    }
}

#Preview("App") {
    @Previewable @State var tab = CameraCompanionTab.recordings
    CameraCompanionView(store: CameraCompanionStore(), selectedTab: $tab)
}
