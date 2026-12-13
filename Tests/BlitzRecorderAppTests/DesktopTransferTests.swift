import AVFoundation
import CoreImage
import XCTest
@testable import BlitzRecorderApp

final class DesktopTransferTests: XCTestCase {
    func testMicrophoneProcessingMatchesMac() throws {
        guard let executable = ProcessInfo.processInfo.environment["BR_VOICE_CLI"] else {
            throw XCTSkip("Set BR_VOICE_CLI to the desktop voice processor.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Desktop audio \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("microphone.wav")
        let frames = 48_000 * 3 + 73
        var data = Data("RIFF".utf8)
        func integer(_ number: Int) {
            var word = UInt32(number).littleEndian
            withUnsafeBytes(of: &word) { data.append(contentsOf: $0) }
        }
        integer(frames * 4 + 36)
        data.append(Data("WAVEfmt ".utf8))
        integer(16)
        integer(0x00020001)
        integer(48_000)
        integer(192_000)
        integer(0x00100004)
        data.append(Data("data".utf8))
        integer(frames * 4)
        for i in 0..<frames {
            let time = Double(i) / 48_000
            let phase = time * 2 * Double.pi
            let noise = 0.008 * sin(phase * 136)
            let voice = 0.07 * sin(phase * 220) + 0.06 * sin(phase * 2770)
            let breath = 0.025 * sin(phase * 6700)
            let volume = time < 0.7 ? 0 : (time < 1.8 ? 0.35 : 1.2)
            let left = noise + volume * (voice + breath)
            let right = noise + volume * (voice - breath * 0.2)
            for value in [left, right] {
                var sample = Int16(value * 32767).littleEndian
                withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
            }
        }
        try data.write(to: path)
        func samples(_ url: URL) throws -> [Float] {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
            try file.read(into: buffer)
            XCTAssertEqual(Int(buffer.frameLength), frames)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            return (0..<2).flatMap { Array(UnsafeBufferPointer(start: channels[$0], count: frames)) }
        }
        for (index, level) in [VoiceCleanupLevel.light, .medium, .strong].enumerated() {
            var settings = level.applied(to: .disabled)
            settings.isEnabled = true
            settings.normalizesSpeech = index != 0
            settings.enhancesVoice = index == 2
            let clean = root.appendingPathComponent("clean\(index).caf")
            let enhanced = root.appendingPathComponent("studio\(index).caf")
            try VoiceCleanupProcessor.processPCM(.init(source: path, destination: clean, settings: settings, progress: { _ in }))
            if settings.enhancesVoice {
                try VoiceEnhancer.process(.init(source: clean, destination: enhanced, progress: { _ in }))
            }
            let expected = try samples(settings.enhancesVoice ? enhanced : clean)
            let output = root.appendingPathComponent("desktop\(index).wav")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: executable)
            task.arguments = [path.path, output.path, String(settings.strength),
                              settings.normalizesSpeech ? "1" : "0", settings.enhancesVoice ? "1" : "0"]
            task.standardOutput = FileHandle.nullDevice
            try task.run()
            task.waitUntilExit()
            XCTAssertEqual(task.terminationStatus, 0)
            let actual = try samples(output)
            let squaredError = zip(expected, actual).reduce(0.0) { total, pair in
                let delta = Double(pair.0 - pair.1)
                return total + delta * delta
            }
            let rms = sqrt(squaredError / Double(expected.count))
            print("Desktop \(level.title) RMS difference from native Mac audio \(rms)")
            XCTAssertLessThan(rms, 0.0001)
        }
    }

    func testPortableOrientationNameAndRelativeSources() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(TakeFolderLayout.projectName)
        try Data().write(to: directory.appendingPathComponent("screen.mp4"))
        for (height, layout) in [(1920, CaptureLayout.vertical), (1080, .square), (608, .horizontal)] {
            var portable = PortableProject.screenAndAudio(hasMicrophone: false, hasSystemAudio: false)
            portable.scene.canvasWidth = 1080
            portable.scene.canvasHeight = height
            portable.scene.screen = NormalizedRect(x: 0.1, y: 0.05, width: 0.7, height: 0.25)
            portable.scene.camera = NormalizedRect(x: 0.65, y: 0.6, width: 0.25, height: 0.3)
            var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: TakeJSON.encode(portable)) as? [String: Any])
            object["title"] = "Desktop recording"
            object["editRevision"] = 17
            let data = try JSONSerialization.data(withJSONObject: object)
            let project = try RecordingProject.importedPortable(from: data, projectURL: url)
            XCTAssertEqual(project.settings.layout, layout.rawValue)
            let native = try XCTUnwrap(project.sceneEvents.first?.scene.sceneLayout)
            XCTAssertEqual(native.screenFrame.rect.minY, 0.7, accuracy: 1e-8)
            XCTAssertEqual(native.cameraFrame.rect.minY, 0.1, accuracy: 1e-8)
            let returned = project.portableSceneLayout
            XCTAssertEqual(returned.screen.y, 0.05, accuracy: 1e-8)
            XCTAssertEqual(returned.canvasWidth == returned.canvasHeight, layout == .square)
            XCTAssertEqual(returned.canvasHeight > returned.canvasWidth, layout == .vertical)
            XCTAssertEqual(project.title, "Desktop recording")
            XCTAssertEqual(project.editRevision, 17)
            XCTAssertEqual(project.sources.first?.path, directory.appendingPathComponent("screen.mp4").path)
            XCTAssertEqual(project.sources.first?.exists, true)
        }
    }

    func testPortableMaskCannotDisappearAndTracksStayInProject() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(TakeFolderLayout.projectName)
        for data in [
            #"{"sources":[{"role":"screen","path":"screen.mp4"}],"desktopEditor":{"masks":[{"source":"canvas"}]}}"#,
            #"{"sources":[{"role":"screen","path":"../screen.mp4"}]}"#,
            #"{"sources":[{"role":"screen","path":"a.mp4"},{"role":"screen","path":"b.mp4"}]}"#
        ] {
            XCTAssertThrowsError(try RecordingProject.importedPortable(from: Data(data.utf8), projectURL: url))
        }
    }

    func testCameraCutoutIsPreservedByTheNativeProjectLoader() throws {
        var layout = SceneLayout()
        layout.cameraMask = .popout
        layout.cameraCutoutEnabled = true
        let restored = RecordingProject.SceneLayoutSnapshot(layout)
        XCTAssertEqual(restored.cameraCutoutEnabled, true)
        XCTAssertEqual(layout.cameraPopoutHeadroom, 1)
        let frame = CGRect(x: 0, y: 0, width: 128, height: 72)
        let camera = CIImage(color: .white).cropped(to: frame)
        let mask = CIImage(color: .black).cropped(to: frame)
        let style = CameraPopoutStyle(.init(
            target: frame, cropAmount: .zero, cropPosition: .zero, fitsSource: false,
            cornerRadius: 0, headroom: layout.cameraPopoutHeadroom
        ))
        let result = CameraPopoutRenderer.composite(.init(image: camera, personMask: mask, style: style))
        var bytes = [UInt8](repeating: 255, count: 4)
        CIContext().render(result, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 60, y: 11, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertEqual(bytes[3], 0)
    }

    func testNativeOpenAndRenderSavedDesktopEdits() async throws {
        guard let parent = ProcessInfo.processInfo.environment["BR_DESKTOP_TRANSFERS"] else {
            throw XCTSkip("Runs with the packaged Windows and Linux test recordings.")
        }
        let root = URL(fileURLWithPath: parent, isDirectory: true)
        for os in ["Windows", "Linux"] {
            let folder = root.appendingPathComponent(os, isDirectory: true)
            let store = TakeFileStore()
            let paths = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            log("\(os) opening projects")
            let projects = try loadProjects(store: store, paths: paths)
            let phoneDirectory = folder.appendingPathComponent("Phone", isDirectory: true)
            let replay = ProcessInfo.processInfo.environment["BR_REPLAY_TRANSFER"] ?? ""
            if replay.isEmpty || FileManager.default.fileExists(atPath: phoneDirectory.path) {
                let phone = try store.loadRecordingProject(at: phoneDirectory.appendingPathComponent(TakeFolderLayout.projectName))
                let camera = try XCTUnwrap(phone.sources.first { $0.role == "camera" && $0.exists }, os)
                let source = AVURLAsset(url: URL(fileURLWithPath: camera.path))
                let phoneTracks = try await source.loadTracks(withMediaType: .video)
                let phoneTrack = try XCTUnwrap(phoneTracks.first)
                let phoneSize = try await phoneTrack.load(.naturalSize)
                XCTAssertEqual(phoneSize, CGSize(width: 640, height: 360), os)
                let copies = try FileManager.default.contentsOfDirectory(
                    at: phoneDirectory.appendingPathComponent("iPhone"), includingPropertiesForKeys: nil)
                XCTAssertTrue(copies.contains { $0.lastPathComponent.hasSuffix("-preview.mp4") }, os)
                XCTAssertTrue(copies.contains { $0.pathExtension == "mov" }, os)
            }
            let portrait = try XCTUnwrap(projects.first { $0.title == "Camera background" }, os)
            let scenes = try portrait.sceneEvents.map { try XCTUnwrap(RecordingScene(snapshot: $0.scene)) }
            XCTAssertEqual(scenes.map { $0.sceneLayout.cameraPopoutHeadroom }, [0.2, 1])
            XCTAssertEqual(scenes.map { $0.sceneLayout.cameraMask }, [.popout, .popout])
            try await inspectCaptureAndBackgrounds(folder: folder, projects: projects, os: os)
            try await checkRendering(folder: folder, store: store, projects: projects, os: os)
        }
    }

    private func loadProjects(store: TakeFileStore, paths: [URL]) throws -> [RecordingProject] {
        try paths.compactMap { path -> RecordingProject? in
            let url = path.appendingPathComponent(TakeFolderLayout.projectName)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try store.loadRecordingProject(at: url)
        }
    }

    private func inspectCaptureAndBackgrounds(folder: URL, projects: [RecordingProject], os: String) async throws {
        let vertical = try XCTUnwrap(projects.first { $0.settings.layout == CaptureLayout.vertical.rawValue }, os)
        let screen = try XCTUnwrap(vertical.sources.first { $0.role == "screen" && $0.exists })
        let recorded = AVURLAsset(url: URL(fileURLWithPath: screen.path))
        let tracks = try await recorded.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let recordedSize = try await track.load(.naturalSize)
        XCTAssertEqual(recordedSize, CGSize(width: 320, height: 180))
        let directory = recorded.url.deletingLastPathComponent()
        let call = directory.appendingPathComponent("live-notes.json")
        let replay = ProcessInfo.processInfo.environment["BR_REPLAY_TRANSFER"] ?? ""
        if replay.isEmpty || FileManager.default.fileExists(atPath: call.path) {
            let saved = try JSONDecoder().decode(LiveCallSession.Snapshot.self, from: Data(contentsOf: call))
            XCTAssertFalse(saved.recording)
            XCTAssertEqual(saved.marks.count, 1)
            let mark = try XCTUnwrap(saved.marks.first)
            XCTAssertGreaterThan(mark.time, 0.6)
            let thumbnail = directory.appendingPathComponent(try XCTUnwrap(mark.screenshot))
            let size = try XCTUnwrap(CIImage(contentsOf: thumbnail)?.extent.size)
            XCTAssertEqual(size, CGSize(width: 320, height: 180), os)
            let notes = try String(contentsOf: directory.appendingPathComponent("live-notes.md"), encoding: .utf8)
            XCTAssertTrue(notes.contains("Marked moments"), os)
        }
        log("\(os) checking background copy")
        let photo = try XCTUnwrap(projects.first { !$0.backgroundFiles.isEmpty }, os)
        let background = try XCTUnwrap(photo.backgroundFiles.first)
        XCTAssertEqual(background.blur, 0.035, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(photo.sceneEvents.first?.scene.canvasPadding), 0.09, accuracy: 1e-8)
        let library = folder.appendingPathComponent("User/Backgrounds")
        photo.restoreBackgrounds(in: library)
        let originalImage = try XCTUnwrap(background.file(in: library))
        let newProject = folder.appendingPathComponent("Reopened/project.blitzrecorder.json")
        try photo.attachBackgrounds(to: newProject, library: library)
        let reopened = try XCTUnwrap(background.file(in: ProjectBackgroundImage.projectFolder(newProject.deletingLastPathComponent())))
        XCTAssertEqual(try Data(contentsOf: originalImage), try Data(contentsOf: reopened))
        let export = try XCTUnwrap(photo.exports.first { URL(fileURLWithPath: $0.path).lastPathComponent == "export.mp4" })
        log("\(os) checking the photo export")
        let movie = AVURLAsset(url: URL(fileURLWithPath: export.path))
        let (poster, _) = try await AVAssetImageGenerator(asset: movie).image(at: .zero)
        let cyan = try sample(poster.cropping(to: CGRect(x: 8, y: 6, width: 10, height: 8)))
        let pink = try sample(poster.cropping(to: CGRect(x: 610, y: 6, width: 10, height: 8)))
        let middle = try sample(poster.cropping(to: CGRect(x: 308, y: 6, width: 4, height: 8)))
        XCTAssertGreaterThan(min(cyan[1], cyan[2]), 150)
        XCTAssertLessThan(cyan[0], 95)
        XCTAssertGreaterThan(pink[0], 155)
        XCTAssertLessThan(pink[1], 120)
        XCTAssertGreaterThan(middle[0], cyan[0] + 14)
        XCTAssertLessThan(middle[0], pink[0] - 14)
        let animated = try XCTUnwrap(photo.exports.first { URL(fileURLWithPath: $0.path).lastPathComponent == "export-2.mp4" })
        log("\(os) checking the motion export")
        let animation = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: animated.path)))
        animation.requestedTimeToleranceBefore = .zero
        animation.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 24)
        let (start, _) = try await animation.image(at: .zero)
        let (later, _) = try await animation.image(at: CMTime(value: 36, timescale: 24))
        let area = CGRect(x: 280, y: 7, width: 30, height: 10)
        let startColor = try sample(start.cropping(to: area))
        let endColor = try sample(later.cropping(to: area))
        XCTAssertGreaterThan(startColor[0] - endColor[0] + startColor[2] - endColor[2], 12)
    }

    private func checkRendering(folder: URL, store: TakeFileStore, projects: [RecordingProject], os: String) async throws {
        log("\(os) reconstructing edits")
        let saved = try XCTUnwrap(projects.first { $0.edits.textOverlays.first?.text == "Test title" }, os)
        XCTAssertEqual(saved.settings.layout, CaptureLayout.horizontal.rawValue)
        XCTAssertEqual(Set(saved.edits.outputVariants.map(\.layout)), [.vertical, .square])
        let portrait = saved.outputProject(for: .vertical)
        XCTAssertEqual(portrait.edits.textOverlays.first?.text, "Vertical title")
        XCTAssertEqual(portrait.edits.cuts, saved.edits.cuts)
        XCTAssertEqual(portrait.sceneEvents.map(\.time), saved.sceneEvents.map(\.time))
        let panel = try XCTUnwrap(portrait.sceneEvents.last?.scene)
        XCTAssertEqual(panel.cameraFeed, "camera-2")
        XCTAssertEqual(panel.secondCameraFeed, "camera")
        XCTAssertEqual(try XCTUnwrap(panel.screenCropAmount).x, 0.25, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(panel.secondCameraCropAmount).x, 0.25, accuracy: 0.02)
        XCTAssertEqual(panel.cameraCropAmount.x, 0, accuracy: 0.0001)
        let layout = panel.sceneLayout
        XCTAssertGreaterThan(layout.screenFrame.rect.midY, layout.cameraFrame.rect.midY)
        XCTAssertGreaterThan(layout.cameraFrame.rect.midY, try XCTUnwrap(layout.secondCameraFrame).rect.midY)
        let square = saved.outputProject(for: .square)
        XCTAssertEqual(square.edits.textOverlays.first?.text, "Square title")
        XCTAssertEqual(square.edits.captions, saved.edits.captions)
        XCTAssertEqual(saved.sceneEvents.map(\.time), [0, 1.75, 2.45])
        XCTAssertEqual(saved.sceneEvents[1].scene.pauseMessage, "Be right back")
        XCTAssertEqual(saved.sceneEvents.map(\.transition.duration), [0, 0.2, 0.35])
        XCTAssertEqual(saved.sceneEvents.map(\.transition.curve), ["linear", "quick", "easeInOut"])
        XCTAssertTrue(saved.sources.contains { $0.role == "camera-2" && $0.exists })
        let pair = try XCTUnwrap(saved.sceneEvents.last?.scene)
        XCTAssertEqual(pair.cameraFeed, "camera-2")
        XCTAssertEqual(pair.secondCameraFeed, "camera")
        XCTAssertGreaterThan(try XCTUnwrap(pair.sceneLayout.secondCameraFrame).rect.minX, 0.5)
        XCTAssertEqual(saved.sceneEvents.first?.scene.canvasBackgroundStyle, "electric")
        XCTAssertEqual(saved.edits.cuts.map(\.start), [0.5])
        XCTAssertEqual(saved.edits.cuts.map(\.end), [1.5])
        XCTAssertEqual(saved.edits.captions.cues.map(\.text), ["BlitzRecorder"])
        XCTAssertEqual(saved.edits.captions.cues.first?.end, 2.75)
        XCTAssertFalse(saved.edits.captions.isEnabled)
        XCTAssertEqual(saved.edits.zoom.keyframes.count, 4)
        let zoom = try XCTUnwrap(saved.edits.zoom.keyframes.first { $0.time == 1.75 })
        XCTAssertEqual(zoom.position.x, 0.65, accuracy: 0.0001)
        XCTAssertEqual(zoom.easing.rawValue, "linear")
        XCTAssertTrue(saved.editorState.mutedAudioSources.contains("Microphone"))
        XCTAssertEqual(saved.editorState.backgroundMusicVolume, 0.6)
        let musicPath = try XCTUnwrap(saved.editorState.backgroundMusicPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: musicPath))
        XCTAssertEqual(saved.exports.map(\.format), ["mp4", "mp4", "mp4", "mov", "m4v"])
        XCTAssertEqual(saved.settings.outputVideoFormat, "m4v")
        XCTAssertEqual(saved.settings.audioQuality, "studio")
        XCTAssertEqual(saved.editorState.exportRecipe?.format, "m4v")
        XCTAssertTrue(saved.timelineEdits.voiceCleanup.isEnabled)
        XCTAssertTrue(saved.timelineEdits.voiceCleanup.enhancesVoice)
        XCTAssertEqual(saved.timelineEdits.voiceCleanup.strength, 0.65)
        XCTAssertTrue(saved.exports.allSatisfy { $0.width == 640 && $0.height == 360 })
        let grade = try XCTUnwrap(saved.edits.cameraGrades["camera"])
        let lut = try XCTUnwrap(grade.lut)
        XCTAssertEqual(lut.lookID, "mono")
        XCTAssertEqual(lut.dimension, 33)
        XCTAssertEqual(CameraColorLUTStore.rgba(lut)?.count, 33 * 33 * 33 * 16)
        XCTAssertNil(saved.edits.cameraGrades["camera-2"])
        let data = try TakeJSON.encode(saved)
        let roundTrip = try TakeFileStore.projectDecoder().decode(RecordingProject.self, from: data)
        XCTAssertEqual(saved.edits, roundTrip.edits)
        XCTAssertEqual(saved.sceneEvents, roundTrip.sceneEvents)
        try data.write(to: folder.appendingPathComponent("mac-project.blitzrecorder.json"))
        var base = RecordingSettings()
        base.outputDirectory = folder
        var settings = store.recordingSettings(from: saved, baseSettings: base, outputFormat: .mp4)
        XCTAssertEqual(settings.audioQuality, .studio)
        settings.enabledSources.remove(.microphone)
        settings.outputResolution = .p1080
        let take = store.recordingTake(from: saved, settings: settings, outputFormat: .mp4)
        let output = folder.appendingPathComponent("mac-render.mp4")
        log("\(os) rendering with the Mac compositor")
        let result = try await Merger.exportFinalVideo(.init(
            take: take, settings: settings, sceneEvents: store.sceneEvents(from: saved),
            backgroundMusic: .init(url: URL(fileURLWithPath: musicPath), volume: 0.6),
            destinationURL: output, progressHandler: nil, timelineEdits: saved.edits
        ))
        log("\(os) reading the Mac export")
        let asset = AVURLAsset(url: result)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.12)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let video = try XCTUnwrap(videos.first)
        let size = try await video.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 1920, height: 1080))
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertFalse(audio.isEmpty)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 24)
        let (image, _) = try await generator.image(at: CMTime(seconds: 1.8, preferredTimescale: 600))
        let left = try sample(image.cropping(to: CGRect(x: 435, y: 510, width: 60, height: 60)))
        let right = try sample(image.cropping(to: CGRect(x: 1400, y: 510, width: 60, height: 60)))
        XCTAssertGreaterThan(left[2], 175)
        XCTAssertLessThan(max(left[0], left[1]), 70)
        XCTAssertLessThan((right.max() ?? 255) - (right.min() ?? 0), 16)
        XCTAssertGreaterThan(right.min() ?? 0, 20)
        XCTAssertGreaterThan(zip(left, right).reduce(0) { $0 + abs($1.0 - $1.1) }, 100)
        try await checkVerticalExport(.init(folder: folder, store: store, project: portrait, base: base))
    }

    private struct PortraitExport {
        let folder: URL
        let store: TakeFileStore
        let project: RecordingProject
        let base: RecordingSettings
    }

    private func checkVerticalExport(_ input: PortraitExport) async throws {
        log("rendering the vertical project")
        var settings = input.store.recordingSettings(from: input.project, baseSettings: input.base, outputFormat: .mp4)
        settings.enabledSources.remove(.microphone)
        settings.outputResolution = .p1080
        let take = input.store.recordingTake(from: input.project, settings: settings, outputFormat: .mp4)
        let url = try await Merger.exportFinalVideo(.init(
            take: take, settings: settings, sceneEvents: input.store.sceneEvents(from: input.project),
            backgroundMusic: nil, destinationURL: input.folder.appendingPathComponent("mac-vertical.mp4"),
            progressHandler: nil, timelineEdits: input.project.edits
        ))
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 24)
        let (image, _) = try await generator.image(at: CMTime(seconds: 1.86, preferredTimescale: 600))
        XCTAssertEqual(image.width, 1080)
        XCTAssertEqual(image.height, 1920)
        let center = try sample(image.cropping(to: CGRect(x: 510, y: 905, width: 60, height: 60)))
        let bottom = try sample(image.cropping(to: CGRect(x: 510, y: 1535, width: 60, height: 60)))
        XCTAssertGreaterThan(center[2], 175)
        XCTAssertLessThan(max(center[0], center[1]), 70)
        XCTAssertLessThan((bottom.max() ?? 255) - (bottom.min() ?? 0), 16)
        XCTAssertGreaterThan(bottom.min() ?? 0, 20)
        XCTAssertGreaterThan(zip(center, bottom).reduce(0) { $0 + abs($1.0 - $1.1) }, 100)
    }

    private func log(_ text: String) {
        FileHandle.standardError.write(Data("Desktop transfer \(text)\n".utf8))
    }

    private func sample(_ image: CGImage?) throws -> [Int] {
        let crop = try XCTUnwrap(image)
        var pixel = [UInt8](repeating: 0, count: 4)
        return try pixel.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return bytes.prefix(3).map(Int.init)
        }
    }
}
