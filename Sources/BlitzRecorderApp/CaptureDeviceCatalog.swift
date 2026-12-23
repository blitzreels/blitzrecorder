import AVFoundation
import Foundation

enum CaptureDeviceCatalog {
    private static let cameraIdentity = VirtualCameraIdentity.embedded(in: .main)
    private static let cameraNames: Set<String> = [
        "BlitzRecorder Camera", "BlitzRecorder Camera (16:9)", "BlitzRecorder Camera (9:16)"
    ]

    static func isCameraOutputID(_ id: String) -> Bool {
        guard let uuid = UUID(uuidString: id), let cameraIdentity else { return false }
        return uuid == cameraIdentity.deviceID || uuid == cameraIdentity.verticalDeviceID
    }

    static func isRecorderOutput(_ device: AVCaptureDevice) -> Bool {
        isRecorderOutput((device.uniqueID, device.modelID, device.localizedName))
    }

    static func isRecorderOutput(_ info: (id: String, model: String, name: String)) -> Bool {
        isCameraOutputID(info.id) || cameraNames.contains(info.model) || cameraNames.contains(info.name)
            || VirtualMicrophoneOutput.isOutputID(info.id) || info.name == "BlitzRecorder Microphone"
    }

    static func isCameraInput(_ device: AVCaptureDevice) -> Bool {
        device.isConnected && !device.isSuspended && device.hasMediaType(.video) && !isRecorderOutput(device)
    }

    static func isMicrophoneInput(_ device: AVCaptureDevice) -> Bool {
        device.isConnected && !device.isSuspended && device.hasMediaType(.audio) && !isRecorderOutput(device)
    }

    static func defaultCamera() -> AVCaptureDevice? {
        if let device = AVCaptureDevice.default(for: .video), isCameraInput(device) {
            return device
        }
        return connectedCameras().first
    }

    static func connectedCameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .deskViewCamera, .external],
            mediaType: .video,
            position: .unspecified
        ).devices
        .filter(isCameraInput)
        .sorted {
            LocalCameraSessionConfiguration.cameraSortKey($0)
                < LocalCameraSessionConfiguration.cameraSortKey($1)
        }
    }

    static func localCameraOptions() -> [SourceOption] {
        connectedCameras().map { device in
            let kind: CameraSourceKind
            if device.deviceType == .deskViewCamera { kind = .deskView }
            else if device.isContinuityCamera || device.deviceType == .continuityCamera { kind = .continuity }
            else if device.deviceType == .builtInWideAngleCamera { kind = .builtIn }
            else { kind = .external }
            return SourceOption(id: device.uniqueID, name: displayName(for: device), cameraKind: kind)
        }
    }

    static func displayName(for device: AVCaptureDevice) -> String {
        if device.deviceType == .deskViewCamera {
            return "\(device.localizedName) (Desk View)"
        }
        if device.isContinuityCamera || device.deviceType == .continuityCamera {
            return "\(device.localizedName) (Continuity)"
        }
        return device.localizedName
    }

    static func microphoneOptions() -> [SourceOption] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices.filter(isMicrophoneInput).map { SourceOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func microphoneName(settings: RecordingSettings) -> String {
        MicrophoneDeviceSelection.selectedMicrophone(settings: settings)?.localizedName ?? "No microphone available"
    }
}
