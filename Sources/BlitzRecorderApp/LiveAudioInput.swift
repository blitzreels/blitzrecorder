import AVFoundation
import ScreenCaptureKit
import os

final class LiveAudioInput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Configuration {
        let source: LiveAudioSource
        let mixer: LiveAudioMixer
        let failure: @Sendable (String) -> Void
    }

    private let config: Configuration
    private let queue = DispatchQueue(label: "blitzrecorder.live-audio.input", qos: .userInitiated)
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private var converter: AVAudioConverter?
    private var session: AVCaptureSession?
    private var musicTimer: DispatchSourceTimer?
    @MainActor private var stream: SCStream?

    init(_ configuration: Configuration) {
        config = configuration
    }

    func startMicrophone(_ device: AVCaptureDevice) {
        queue.async { [self] in
            guard !isStopped else { return }
            let capture = AVCaptureSession()
            let output = AVCaptureAudioDataOutput()
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  let input = try? AVCaptureDeviceInput(device: device), capture.canAddInput(input) else {
                config.failure("Allow microphone access and check the selected input.")
                return
            }
            capture.addInput(input)
            guard capture.canAddOutput(output) else { config.failure("Microphone output unavailable."); return }
            output.setSampleBufferDelegate(self, queue: queue)
            capture.addOutput(output)
            session = capture
            capture.startRunning()
            if !capture.isRunning { config.failure("Microphone capture failed.") }
        }
    }

    @MainActor func startSystem() async {
        do {
            let content = try await SCShareableContent.current
            guard !isStopped, let display = content.displays.first else { throw RecorderError.screenCapturePermissionRequired }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let settings = SystemAudioStreamConfiguration.configuration(.init(
                streamName: "BlitzRecorder Microphone · Mac audio", includesRecorderUI: false
            ))
            let next = SCStream(filter: filter, configuration: settings, delegate: self)
            try next.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try await next.startCapture()
            if isStopped { try? await next.stopCapture() } else { stream = next }
        } catch {
            if !isStopped { config.failure("Mac audio unavailable. Check Screen & System Audio Recording permissions.") }
        }
    }

    func startMusic(_ url: URL) {
        queue.async { [self] in
            guard !isStopped else { return }
            guard let file = try? AVAudioFile(forReading: url), file.length > 0 else {
                config.failure("Cannot open this music file.")
                return
            }
            let frames = AVAudioFrameCount(max(1, file.processingFormat.sampleRate * 0.02))
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in
                guard let self, !self.isStopped, let ticket = self.config.mixer.ticket(.music) else { return }
                if file.framePosition >= file.length { file.framePosition = 0 }
                do {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
                        throw RecorderError.microphoneUnavailable
                    }
                    try file.read(into: buffer, frameCount: frames)
                    guard buffer.frameLength > 0 else { file.framePosition = 0; return }
                    self.convert(.init(ticket: ticket, buffer: buffer))
                } catch {
                    self.config.failure("Music playback failed.")
                    self.musicTimer?.cancel()
                }
            }
            musicTimer = timer
            timer.schedule(deadline: .now(), repeating: .milliseconds(10))
            timer.resume()
        }
    }

    @MainActor func stop() {
        cancelled.withLock { $0 = true }
        if let stream {
            self.stream = nil
            Task { try? await stream.stopCapture() }
        }
        queue.async { [self] in
            musicTimer?.cancel()
            musicTimer = nil
            session?.stopRunning()
            session = nil
        }
    }

    private var isStopped: Bool { cancelled.withLock { $0 } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        receive(sampleBuffer)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio { receive(sampleBuffer) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        if !isStopped { config.failure("Mac audio stopped. Enable it again to reconnect.") }
    }

    private func receive(_ sample: CMSampleBuffer) {
        guard !isStopped, let ticket = config.mixer.ticket(config.source),
              let buffer = AudioRecoverySegmentWriter.pcmBuffer(from: sample) else { return }
        convert(.init(ticket: ticket, buffer: buffer))
    }

    func convert(_ chunk: LiveAudioMixer.Chunk) {
        let input = chunk.buffer
        let format = LiveAudioMixer.format
        if input.format == format {
            if !isStopped { config.mixer.append(chunk) }
            return
        }
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: format)
            converter?.primeMethod = .none
            if input.format.channelCount == 1 { converter?.channelMap = [0, 0] }
        }
        let count = ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate)
        guard let converter, let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count) + 32) else {
            config.failure("Unsupported audio format.")
            return
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: result, error: &error) { _, flag in
            guard !supplied else { flag.pointee = .noDataNow; return nil }
            supplied = true
            flag.pointee = .haveData
            return input
        }
        if status == .error { config.failure("Unable to convert audio."); return }
        guard !isStopped, result.frameLength > 0 else { return }
        config.mixer.append(.init(ticket: chunk.ticket, buffer: result))
    }
}
