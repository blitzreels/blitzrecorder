import BlitzRecorderCore
import CoreGraphics
import CoreMedia
import Foundation

struct RecordingStorageLocation: Codable, Equatable {
    let url: URL
    let bookmarkData: Data?
}

struct SceneArtwork: Codable, Equatable {
    let style: CanvasBackgroundStyle
    var includesPauseTitle: Bool
}

struct RecordingSettings {
    var voiceCleanup: VoiceCleanupSettings = .disabled
    var audioVolumeRegions: [EditorAudioVolumeRegion] = []
    static let supportedFrameRates = [24, 30, 60]
    static let minExportVideoBitrate = 400_000
    static let minCustomVideoBitrate = 2_000_000
    static let maxCustomVideoBitrate = 80_000_000

    var layout: CaptureLayout = .vertical
    var outputResolution: OutputResolution = .p1080
    var outputVideoFormat: OutputVideoFormat = .mov
    var framesPerSecond: Int = 30
    var customVideoBitrate: Int?
    var exportEncoding: ExportEncodingProfile?
    var audioQuality: AudioQuality = .standard
    var sourceAudioFormat: SourceAudioFormat = .aac
    var microphoneGain: Double = 1.0
    var systemAudioGain: Double = 1.0
    var removesCameraBackgroundAfterRecording: Bool = false
    var cameraGrade = CameraColorGrade.neutral
    var savesSourceFiles: Bool = true
    var showsRuleOfThirdsOverlay: Bool = false
    var socialSafeZoneOverlay: SocialVideoSafeZone = .none
    var chromePrivacy = ChromePrivacy.Options()
    var includeCursor: Bool = true
    var includesRecorderUI: Bool = false
    var enabledSources: Set<CaptureSource> = [.screen, .camera, .microphone]
    var hiddenSources: Set<CaptureSource> = []
    var usesPickedScreenContent: Bool = false
    var screenSourceBinding: ScreenSourceBinding? = .display(id: nil)
    var selectedDisplayID: String?
    var selectedCameraID: String?
    /// Mac cameras recorded next to the main camera, each to its own file, in the order they were added.
    var extraCameraAngleIDs: [String] = []
    /// Microphones recorded next to the main microphone, mixed into one track after the take, in the order they were added.
    var extraMicrophoneIDs: [String] = []
    var selectedMicrophoneID: String?
    /// Name of the preferred microphone, kept so it can be named while it is unplugged.
    var selectedMicrophoneName: String?
    var trustedRemoteCameraServiceIDs: Set<String> = []
    var remoteCameraSettingsByServiceID: [String: RemoteCameraSettings] = [:]
    var screenCrop: CGRect?
    var screenSourceAspectRatio: CGFloat?
    var screenWindowZoom: CGFloat = 1
    var cameraCropAmount: CGPoint = .zero
    var cameraCropPosition: CGPoint = .zero
    /// Camera 2's own crop in two-camera scenes.
    var secondCameraCropAmount: CGPoint = .zero
    var secondCameraCropPosition: CGPoint = .zero
    var isLaunchScene = false
    var launchOverlay = LaunchOverlay()
    var sceneArtwork: SceneArtwork?
    var sharedBackgroundStyle: CanvasBackgroundStyle = .black
    var sharedBackgroundAnimated = false
    var canvasBackgroundStyle: CanvasBackgroundStyle {
        get { sceneArtwork?.style ?? sharedBackgroundStyle }
        set {
            sceneArtwork = nil
            sharedBackgroundStyle = newValue
        }
    }
    var canvasBackgroundAnimated: Bool {
        get { sceneArtwork.map { $0.style.loopVideoURL != nil } ?? sharedBackgroundAnimated }
        set { sharedBackgroundAnimated = newValue }
    }
    var canvasPadding: CGFloat = 0
    var screenCornerRadius: CGFloat = 0
    var screenShadowEnabled: Bool = false
    var screenContentMode: CameraContentMode = .fill
    var cameraContentMode: CameraContentMode = .fill
    /// Flips local Mac cameras left to right at capture, so preview, recording and export all match.
    var mirrorsCamera = false
    var cameraFramePadding: CGFloat = 0
    var cameraShadowEnabled: Bool = false
    var cameraCornerRadius: CGFloat = SceneLayoutProjection.defaultCameraCornerRadius
    var sceneLayout = SceneLayout()
    var cameraFeeds = CameraFeeds.main
    var selectedScenePreset: ScenePreset?
    /// What the "Be right back" scene says.
    var pauseMessage = PauseCard.defaultMessage
    var projectLibrary: RecordingStorageLocation?
    var additionalProjectLibraries: [RecordingStorageLocation] = []
    var outputDirectoryBookmarkData: Data?
    var outputDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Movies", isDirectory: true)
        .appendingPathComponent("BlitzRecorder", isDirectory: true)

    var sourceStorage: RecordingStorageLocation {
        projectLibrary ?? RecordingStorageLocation(url: outputDirectory, bookmarkData: outputDirectoryBookmarkData)
    }

    var projectLibraries: [RecordingStorageLocation] {
        var seen: Set<URL> = []
        return ([sourceStorage] + additionalProjectLibraries).filter {
            seen.insert($0.url.standardizedFileURL.resolvingSymlinksInPath()).inserted
        }
    }

    var autoVideoBitrate: Int {
        SocialVideoEncoding.videoBitrate(
            resolution: outputResolution,
            fps: framesPerSecond
        )
    }

    var screenBitrate: Int {
        let base = SocialVideoEncoding.screenIntermediateBitrate(
            resolution: outputResolution,
            layout: layout,
            fps: framesPerSecond
        )
        return Int(Double(base) * intermediateVideoBoost)
    }

    var cameraBitrate: Int {
        let base = SocialVideoEncoding.cameraIntermediateBitrate(
            resolution: outputResolution,
            fps: framesPerSecond
        )
        return Int(Double(base) * intermediateVideoBoost)
    }

    func cameraBitrate(pictureSize: CGSize) -> Int {
        let pictureBitrate = SocialVideoEncoding.cameraIntermediateBitrate(.init(pictureSize: pictureSize, fps: framesPerSecond))
        return max(cameraBitrate, Int(Double(pictureBitrate) * intermediateVideoBoost))
    }

    var finalVideoBitrate: Int {
        if let exportEncoding {
            return exportEncoding.bitrate
        }
        guard let customVideoBitrate else { return autoVideoBitrate }
        return min(
            RecordingSettings.maxCustomVideoBitrate,
            max(RecordingSettings.minCustomVideoBitrate, customVideoBitrate)
        )
    }

    var finalAudioBitrate: Int {
        exportEncoding?.audioBitrate ?? audioQuality.bitrate
    }

    var effectiveSourceAudioFormat: SourceAudioFormat {
        savesSourceFiles ? sourceAudioFormat : .aac
    }

    var sourceVideoFormat: OutputVideoFormat {
        savesSourceFiles ? .mov : outputVideoFormat
    }

    private var intermediateVideoBoost: Double {
        guard customVideoBitrate != nil else { return 1.0 }
        let boost = Double(finalVideoBitrate) / Double(autoVideoBitrate)
        return min(2.5, max(0.5, boost))
    }

    var visibleSources: Set<CaptureSource> {
        enabledSources.subtracting(hiddenSources)
    }
}

struct RecordingTake {
    let scratchDirectory: URL
    let screenURL: URL
    let cameraURL: URL
    let audioURL: URL
    let systemAudioURL: URL
    let transcriptURL: URL
    let finalVideoURL: URL
    let outputVideoFormat: OutputVideoFormat
    var titleSlug: String?
    var chromePrivacy: ChromePrivacy?
    var timelineTrimOffset: CMTime = .zero
    var sourceTimelineOffsets: [CaptureSource: CMTime] = [:]
    var sourceReferences: [RecordingProject.SourceFile] = []
    var cameraAngleFiles: [SourceTrackFile] = []
    /// Where each angle of a multicam project sits on the timeline; empty for recorded takes.
    var cameraAngles: [CameraAngleRecord] = []
    /// The angle whose sound `audioURL` holds in a multicam project.
    var programAudioRole: String?
    /// Each microphone's own file when a take records more than one; `audioURL` then holds their mix.
    var microphoneTrackFiles: [SourceTrackFile] = []

    /// Where the main microphone records: its own numbered file when other microphones record with it.
    var microphoneCaptureURL: URL {
        microphoneTrackFiles.first?.url ?? audioURL
    }

    var sourceManifestURL: URL {
        scratchDirectory.appendingPathComponent("take.json")
    }

    var projectURL: URL {
        scratchDirectory.appendingPathComponent("project.blitzrecorder.json")
    }
}
