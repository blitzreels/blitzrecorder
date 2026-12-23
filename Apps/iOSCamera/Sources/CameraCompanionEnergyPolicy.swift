import BlitzRecorderCore

struct CameraCompanionEnergyPolicy: Equatable {
    var isSceneActive: Bool
    var isPairedWithMac: Bool
    var isCameraRecording: Bool
    var recordingPhase: RemoteCameraRecordingPhase
    var isCameraTabActive: Bool = true
    var isTeleprompterScrolling: Bool = false
    var isCameraWarm: Bool = false
    /// The person is reading a script on the phone, or the screen lights their face for the front camera.
    var isScreenInUse: Bool = false

    var keepsDeviceAwake: Bool {
        isSceneActive && needsHighEnergyMode
    }

    var shouldSuspendCameraSession: Bool {
        (!isSceneActive || (!isCameraTabActive && !isPairedWithMac))
            && !isCameraRecording
            && !recordingPhase.needsCameraSession
    }

    /// While the Mac runs the take nobody has to look at the phone, and its screen is heat it can do without.
    var dimsScreen: Bool {
        isSceneActive && isPairedWithMac && isCameraWarm && !isScreenInUse && recordingPhase == .recording
    }

    private var needsHighEnergyMode: Bool {
        isPairedWithMac || isCameraRecording || isTeleprompterScrolling || recordingPhase.usesActiveDeviceResources
    }
}

private extension RemoteCameraRecordingPhase {
    var usesActiveDeviceResources: Bool {
        switch self {
        case .preparing, .recording, .stopping, .transferring:
            return true
        case .idle, .pendingImport, .failed:
            return false
        }
    }

    var needsCameraSession: Bool {
        switch self {
        case .preparing, .recording, .stopping:
            return true
        case .idle, .transferring, .pendingImport, .failed:
            return false
        }
    }
}
