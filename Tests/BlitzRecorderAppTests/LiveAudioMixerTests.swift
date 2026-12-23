import AVFoundation
import XCTest
@testable import BlitzRecorderApp

final class LiveAudioMixerTests: XCTestCase {
    let mixer = LiveAudioMixer()

    private func render(_ frames: Int) -> [Float] {
        var samples = [Float](repeating: 9, count: frames * 2)
        samples.withUnsafeMutableBufferPointer { mixer.render($0) }
        return samples
    }

    private func samples(_ value: Float) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: LiveAudioMixer.format, frameCapacity: 32))
        buffer.frameLength = 32
        for channel in 0..<2 { buffer.floatChannelData![channel].update(repeating: value, count: 32) }
        return buffer
    }

    func testDefaultSilentAndNoFallbackAudio() {
        mixer.apply(.init())
        for source in LiveAudioSource.allCases { XCTAssertNil(mixer.ticket(source)) }
        XCTAssertEqual(render(2), [0, 0, 0, 0])
    }

    func testMuteAndBreakDiscardOldFramesEvenAfterResume() throws {
        var mix = LiveAudioMix(muted: false, microphone: 1, system: 0.5, music: 0.25)
        mixer.apply(mix)
        let outstanding = try LiveAudioSource.allCases.map { source in
            LiveAudioMixer.Chunk(ticket: try XCTUnwrap(mixer.ticket(source)), buffer: try samples(0.5))
        }
        outstanding.forEach(mixer.append)
        XCTAssertEqual(render(1), [0.875, 0.875])
        mix.onBreak = true
        mixer.apply(mix)
        XCTAssertEqual(render(1), [0, 0])
        mix.onBreak = false
        mixer.apply(mix)
        outstanding.forEach(mixer.append)
        XCTAssertEqual(render(1), [0, 0])
        mixer.append(.init(ticket: try XCTUnwrap(mixer.ticket(.music)), buffer: try samples(0.5)))
        XCTAssertEqual(render(1), [0.125, 0.125])
        mix.muted = true
        mixer.apply(mix)
        XCTAssertEqual(render(1), [0, 0])
    }

    func testPerSourceMuteAndClipping() throws {
        var mix = LiveAudioMix(muted: false, microphone: 1, system: 1, music: 0)
        mixer.apply(mix)
        XCTAssertNil(mixer.ticket(.music))
        for source in [LiveAudioSource.microphone, .system] {
            mixer.append(.init(ticket: try XCTUnwrap(mixer.ticket(source)), buffer: try samples(-0.75)))
        }
        XCTAssertEqual(render(1), [-1, -1])
        mix.microphone = 0
        mixer.apply(mix)
        XCTAssertEqual(render(1), [-0.75, -0.75])
        XCTAssertEqual(render(31).suffix(2), [0, 0])
    }

    func testConversionFromMono44100ToStereo48000() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441))
        buffer.frameLength = 441
        buffer.floatChannelData![0].update(repeating: 0.25, count: 441)
        let input = LiveAudioInput(.init(source: .microphone, mixer: mixer) { message in XCTFail(message) })
        mixer.apply(.init(muted: false))
        for _ in 0..<3 {
            input.convert(.init(ticket: try XCTUnwrap(mixer.ticket(.microphone)), buffer: buffer))
        }
        let audio = render(1600)
        XCTAssertEqual(audio[800], 0.25, accuracy: 0.005)
        XCTAssertEqual(audio[801], 0.25, accuracy: 0.005)
        XCTAssertEqual(audio[2740], 0.25, accuracy: 0.005)
        XCTAssertEqual(audio.last, 0)
    }

    @MainActor
    func testBRBPreservesManualMuteAndIndependentLevels() throws {
        let suite = "LiveAudio.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let studio = RecorderStudioConfiguration(defaults: defaults)
        studio.recordingState = { .recording }
        let scenes = studio.scenesForCurrentLayout()
        let pause = try XCTUnwrap(scenes.first { $0.snapshot.selectedScenePreset == .pause })
        let screen = try XCTUnwrap(scenes.first { $0.snapshot.selectedScenePreset == .screenFullscreen })
        let mic = studio.liveMicrophone
        mic.setLevel(.init(source: .music, gain: 0.4))
        mic.setLevel(.init(source: .system, gain: 0.75))
        studio.selectScene(id: pause.id)
        XCTAssertTrue(mic.mix.onBreak)
        XCTAssertEqual(mic.mix.gain(.music), 0)
        studio.selectScene(id: screen.id)
        XCTAssertFalse(mic.mix.onBreak)
        XCTAssertTrue(mic.mix.muted)
        XCTAssertEqual(mic.mix.music, 0.4)
        XCTAssertEqual(mic.mix.system, 0.75)
    }

    func testReplacedSourceCannotSendOldSamples() throws {
        mixer.apply(.init(muted: false))
        let ticket = try XCTUnwrap(mixer.ticket(.microphone))
        let old = LiveAudioMixer.Chunk(ticket: ticket, buffer: try samples(0.7))
        mixer.append(old)
        mixer.flush(.microphone)
        mixer.append(old)
        XCTAssertEqual(render(1), [0, 0])
        let next = try XCTUnwrap(mixer.ticket(.microphone))
        let stereo = try samples(0.25)
        stereo.floatChannelData![1][0] = -0.75
        mixer.append(.init(ticket: next, buffer: stereo))
        XCTAssertEqual(render(1), [0.25, -0.75])
    }
}
