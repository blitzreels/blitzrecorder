import BlitzRecorderDesign
import StoreKit
import SwiftUI
import UIKit

@MainActor
enum BlitzReelsCompanionHandoff {
    static let appStoreItemID = 6_759_109_382
    static let appStoreFallbackURL = URL(string: "https://apps.apple.com/app/id6759109382")!
    static let probeURL = URL(string: "blitzreels-mobile://")!
    static let clipStudioURL = URL(string: "blitzreels-mobile://clip?source=asset")!
    static let shortFormThresholdSeconds: Double = 5 * 60

    struct Request {
        let clipURL: URL?
        let alreadySavedToPhotos: Bool

        init(clipURL: URL? = nil, alreadySavedToPhotos: Bool = false) {
            self.clipURL = clipURL
            self.alreadySavedToPhotos = alreadySavedToPhotos
        }
    }

    enum Outcome: Equatable {
        case openedInstalledApp(savedToPhotos: Bool)
        case presentedAppStore(savedToPhotos: Bool)
    }

    static var isInstalled: Bool {
        UIApplication.shared.canOpenURL(probeURL)
    }

    static func headline(forDurationSeconds duration: Double) -> String {
        if duration > shortFormThresholdSeconds {
            return "Turn this take into short clips"
        }
        return "Add captions & B‑roll in BlitzReels"
    }

    static func detail(isInstalled: Bool) -> String {
        if isInstalled {
            return "Optional — saves this take to Photos and opens BlitzReels Clip Studio."
        }
        return "Optional companion app — auto-caption takes, add B‑roll, and schedule Shorts, Reels & TikToks."
    }

    static func ctaTitle(isInstalled: Bool) -> String {
        isInstalled ? "Open in BlitzReels" : "Try BlitzReels"
    }

    static func perform(_ request: Request) async -> Outcome {
        var didSave = request.alreadySavedToPhotos
        if let clipURL = request.clipURL, !request.alreadySavedToPhotos {
            if (try? await CameraPhotoLibraryExporter.saveVideoToPhotos(at: clipURL)) != nil {
                didSave = true
            }
        }

        if isInstalled {
            _ = await UIApplication.shared.open(clipStudioURL)
            return .openedInstalledApp(savedToPhotos: didSave)
        }

        await presentAppStoreSheet()
        return .presentedAppStore(savedToPhotos: didSave)
    }

    static func presentAppStoreSheet() async {
        guard let host = topViewController() else {
            _ = await UIApplication.shared.open(appStoreFallbackURL)
            return
        }

        let storeVC = SKStoreProductViewController()
        let coordinator = StoreSheetCoordinator.shared
        storeVC.delegate = coordinator
        let parameters: [String: Any] = [
            SKStoreProductParameterITunesItemIdentifier: NSNumber(value: appStoreItemID)
        ]

        let loaded = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            storeVC.loadProduct(withParameters: parameters) { result, _ in
                continuation.resume(returning: result)
            }
        }

        if loaded, host.presentedViewController == nil {
            host.present(storeVC, animated: true)
        } else {
            _ = await UIApplication.shared.open(appStoreFallbackURL)
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        guard let root = scenes.first?.keyWindow?.rootViewController
            ?? scenes.first?.windows.first(where: \.isKeyWindow)?.rootViewController else {
            return nil
        }
        var current = root
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }
}

private final class StoreSheetCoordinator: NSObject, SKStoreProductViewControllerDelegate {
    static let shared = StoreSheetCoordinator()

    func productViewControllerDidFinish(_ viewController: SKStoreProductViewController) {
        viewController.dismiss(animated: true)
    }
}

struct BlitzReelsPlaybackHandoffCard: View {
    struct Configuration {
        let durationSeconds: Double
        let isBusy: Bool
        let onOpen: () -> Void
        let onDismiss: () -> Void
    }

    let configuration: Configuration

    var body: some View {
        let installed = BlitzReelsCompanionHandoff.isInstalled
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image("BlitzReelsIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(BlitzReelsCompanionHandoff.headline(forDurationSeconds: configuration.durationSeconds))
                        .font(BlitzType.navigation)
                        .foregroundStyle(BlitzUI.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(BlitzReelsCompanionHandoff.detail(isInstalled: installed))
                        .font(BlitzType.caption)
                        .foregroundStyle(BlitzUI.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button(action: configuration.onDismiss) {
                    Image(systemName: "xmark")
                }
                .blitzButton(.quiet)
                .controlSize(.mini)
                .accessibilityLabel("Hide BlitzReels suggestion")
            }

            Button(action: configuration.onOpen) {
                Label(
                    configuration.isBusy ? "Opening BlitzReels..." : BlitzReelsCompanionHandoff.ctaTitle(isInstalled: installed),
                    systemImage: "sparkles"
                )
                .frame(maxWidth: .infinity)
            }
            .blitzButton(.secondary)
            .controlSize(.regular)
            .disabled(configuration.isBusy)
        }
        .padding()
        .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
        .accessibilityElement(children: .contain)
    }
}

struct BlitzReelsLibraryCompanionRow: View {
    let action: () -> Void

    var body: some View {
        let installed = BlitzReelsCompanionHandoff.isInstalled
        Button(action: action) {
            HStack(spacing: 12) {
                Image("BlitzReelsIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(installed ? "Open BlitzReels Clip Studio" : "Caption & Clip in BlitzReels")
                        .font(BlitzType.navigation)
                        .foregroundStyle(BlitzUI.primaryText)
                    Text("Optional iOS companion to auto-caption takes, add B‑roll, and schedule Shorts, Reels & TikToks.")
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
    }
}
