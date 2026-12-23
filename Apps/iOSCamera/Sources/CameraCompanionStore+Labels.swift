import BlitzRecorderCore
import Foundation

extension CameraCompanionStore {
    var canRetryConnection: Bool {
        switch connectionState {
        case .degraded, .disconnected, .unavailable:
            return true
        case .discovering, .pairing, .connected:
            return false
        }
    }

    var connectionTitle: String {
        switch connectionState {
        case .discovering: return "Ready to pair"
        case .pairing: return "Connecting"
        case .connected: return pairedMacName.map { "Connected to \($0)" } ?? "Connected"
        case .degraded: return "Weak connection"
        case .disconnected: return "Not connected"
        case .unavailable: return "Local network off"
        }
    }

    var elapsedLabel: String {
        let activeSeconds = isStandaloneRecording ? standaloneElapsedSeconds : elapsedSeconds
        let minutes = activeSeconds / 60
        let seconds = activeSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var cameraPresentation: CompanionCameraPresentation {
        let activePairing: CompanionCameraPresentation.Pairing? = {
            switch pairingStep {
            case .approval, .code, .updateNeeded:
                return .init(
                    code: pairingCode,
                    connection: connectionState,
                    step: pairingStep,
                    macName: pairedMacName
                )
            case .waitingForMac:
                return nil
            }
        }()

        return CompanionCameraPresentation(
            isMacConnected: hasCompletedPairing,
            isStandaloneRecording: isStandaloneRecording,
            isStandalonePaused: isStandalonePaused,
            standaloneMomentCount: standaloneMarkedMoments.count,
            cameraAuthorizationDenied: cameraAuthorizationDenied,
            stage: cameraStage(activePairing: activePairing),
            macName: pairedMacName,
            captureFacts: captureFacts,
            warning: activeWarning,
            statusBanner: standaloneStatusBanner,
            waitingClipCount: pendingRecordingCount,
            lastSavedClip: lastSavedStandaloneClip,
            availableLenses: availableLenses,
            selectedLens: activeSettings.lens,
            framingGuide: framingGuide,
            supportsTorch: supportsTorchOnCurrentLens,
            isTorchOn: activeSettings.torchEnabled,
            teleprompter: teleprompter,
            isTeleprompterScrolling: isTeleprompterScrolling,
            teleprompterResetToken: teleprompterResetToken,
            studioHUD: hasCompletedPairing ? studioHUD : nil
        )
    }

    private var activeWarning: String? {
        if let warning = camera.captureWarning, !warning.isEmpty {
            return warning
        }
        if !hasCompletedPairing, recordingPhase == .recording {
            return "Mac disconnected. Recording continues on this device."
        }
        return nil
    }

    private func cameraStage(activePairing: CompanionCameraPresentation.Pairing?) -> CompanionCameraPresentation.Stage {
        if isStandaloneRecording {
            return .recording(elapsed: elapsedLabel)
        }
        if let activePairing, !isTakeInProgress {
            return .pairing(activePairing)
        }
        if !hasCompletedPairing, !isTakeInProgress {
            return .ready
        }
        switch recordingPhase {
        case .idle: return .ready
        case .preparing: return .preparing
        case .recording: return .recording(elapsed: elapsedLabel)
        case .stopping: return .stopping
        case .transferring: return .sending(fraction: transferFraction)
        case .pendingImport: return .saved
        case .failed: return .failed(message: statusMessage)
        }
    }

    var captureFacts: String? {
        let settings = activeSettings
        let resolution = settings.formatID.flatMap(Self.resolutionLabel) ?? activeResolutionPreset.displayName
        let colorBadge = settings.colorMode == .standard ? nil : settings.colorMode.displayName
        let codecBadge = settings.captureProfileID == .proRes422 ? "ProRes" : nil
        return [
            settings.lens.displayName,
            resolution,
            "\(settings.frameRate) fps",
            colorBadge,
            codecBadge,
            settings.cinematicVideoEnabled ? "Cinematic" : nil
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private static func resolutionLabel(_ formatID: String) -> String? {
        let sides = formatID.split(separator: "x").compactMap { Int($0) }
        guard sides.count == 2, let shortSide = sides.min() else { return nil }
        switch shortSide {
        case 2160...: return "4K"
        case 1080: return "1080p"
        case 720: return "720p"
        default: return "\(shortSide)p"
        }
    }
}
