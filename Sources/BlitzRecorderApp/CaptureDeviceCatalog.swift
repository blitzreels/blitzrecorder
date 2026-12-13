import AVFoundation
import Foundation

enum CaptureDeviceCatalog {
    static func isCameraInput(_ device: AVCaptureDevice) -> Bool {
        device.modelID != "BlitzRecorder Camera" && device.isConnected && !device.isSuspended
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
        ).devices.map { SourceOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func microphoneName(settings: RecordingSettings) -> String {
        MicrophoneDeviceSelection.selectedMicrophone(settings: settings)?.localizedName ?? "No microphone available"
    }
}
