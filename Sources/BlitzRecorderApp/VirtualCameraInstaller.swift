import Foundation
import os
import SystemExtensions

private let installerLog = Logger(subsystem: "dev.blitzreels.blitzrecorder", category: "virtual-camera")

/// BlitzRecorder Camera as this build carries it. Builds signed without the camera extension have none.
struct VirtualCameraIdentity: Equatable {
    let extensionBundleIdentifier: String
    let deviceID: UUID
    let verticalDeviceID: UUID?

    init(extensionBundleIdentifier: String, deviceID: UUID, verticalDeviceID: UUID? = nil) {
        self.extensionBundleIdentifier = extensionBundleIdentifier
        self.deviceID = deviceID
        self.verticalDeviceID = verticalDeviceID
    }

    func signalLive(_ isLive: Bool) {
        let name = "dev.blitzreels.camera.\(deviceID).live" + (isLive ? "" : ".stop")
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true
        )
    }

    var supportsDualOrientation: Bool { verticalDeviceID != nil }

    static func embedded(in bundle: Bundle) -> VirtualCameraIdentity? {
        let folder = bundle.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
        guard let url = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                .first(where: { $0.pathExtension == "systemextension" }),
              let extensionBundle = Bundle(url: url),
              let identifier = extensionBundle.bundleIdentifier,
              let text = extensionBundle.object(forInfoDictionaryKey: "BlitzRecorderCameraDeviceID") as? String,
              let deviceID = UUID(uuidString: text) else { return nil }
        let verticalDeviceID = (extensionBundle.object(forInfoDictionaryKey: "BlitzRecorderVerticalCameraDeviceID") as? String)
            .flatMap(UUID.init(uuidString:))
        return VirtualCameraIdentity(
            extensionBundleIdentifier: identifier,
            deviceID: deviceID,
            verticalDeviceID: verticalDeviceID
        )
    }
}

/// Asks macOS to install or update BlitzRecorder Camera. The first install waits for the user to allow it in
/// System Settings > General > Login Items & Extensions > Camera Extensions.
final class VirtualCameraInstaller: NSObject, OSSystemExtensionRequestDelegate {
    enum Status: Equatable {
        case notRequested
        case installing
        case needsApproval
        case installed
        case restartRequired
        case failed(String)
    }

    private(set) var status = Status.notRequested
    var onStatusChange: (@MainActor (Status) -> Void)?

    func activate(_ identity: VirtualCameraIdentity) {
        guard status != .installing else { return }
        update(.installing)
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: identity.extensionBundleIdentifier,
            queue: .main
        )
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        installerLog.notice("replacing camera extension \(existing.bundleVersion, privacy: .public) with \(ext.bundleVersion, privacy: .public)")
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        installerLog.notice("camera extension waits for approval in System Settings")
        update(.needsApproval)
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        installerLog.notice("camera extension request finished result=\(result.rawValue)")
        update(result == .willCompleteAfterReboot ? .restartRequired : .installed)
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let nsError = error as NSError
        installerLog.error("camera extension request failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code) \(nsError.localizedDescription, privacy: .public)")
        CaptureLog.failure(.init(what: "Installing the virtual camera", error: error))
        update(.failed(Self.message(for: nsError)))
    }

    private func update(_ status: Status) {
        self.status = status
        let handler = onStatusChange
        Task { @MainActor in handler?(status) }
    }

    private static func message(for error: NSError) -> String {
        guard error.domain == OSSystemExtensionErrorDomain,
              let code = OSSystemExtensionError.Code(rawValue: error.code) else { return error.localizedDescription }
        switch code {
        case .unsupportedParentBundleLocation:
            return "Move BlitzRecorder to the Applications folder to install BlitzRecorder Camera."
        case .codeSignatureInvalid, .validationFailed:
            return "macOS refused BlitzRecorder Camera's signature. This build needs to be notarized."
        case .requestCanceled, .authorizationRequired:
            return "BlitzRecorder Camera was not allowed. Allow it in System Settings > General > Login Items & Extensions."
        default:
            return error.localizedDescription
        }
    }
}
