import AVFoundation
import CoreAudio
import os

enum LiveAudioSource: Int, CaseIterable {
    case microphone, system, music
}

struct LiveAudioMix: Equatable {
    var muted = true
    var onBreak = false
    var microphone: Float = 1
    var system: Float = 0
    var music: Float = 0

    func gain(_ source: LiveAudioSource) -> Float {
        guard !muted, !onBreak else { return 0 }
        switch source {
        case .microphone: return microphone
        case .system: return system
        case .music: return music
        }
    }
}

final class LiveAudioMixer: @unchecked Sendable {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private struct Track {
        static let capacity = 8192
        var left = [Float](repeating: 0, count: capacity)
        var right = [Float](repeating: 0, count: capacity)
        var read = 0
        var count = 0
        var revision: UInt64 = 0
        var gain: Float = 0

        mutating func clear() {
            count = 0
            read = 0
            revision &+= 1
        }

        mutating func append(_ buffer: AVAudioPCMBuffer) {
            guard let channels = buffer.floatChannelData else { return }
            let n = min(Self.capacity, Int(buffer.frameLength))
            let skipped = max(0, count + n - Self.capacity)
            read = (read + skipped) % Self.capacity
            count -= skipped
            let offset = Int(buffer.frameLength) - n
            for i in 0..<n {
                let index = (read + count + i) % Self.capacity
                left[index] = channels[0][offset + i]
                right[index] = channels[1][offset + i]
            }
            count += n
        }

        mutating func mix(_ output: UnsafeMutableBufferPointer<Float>) {
            let n = min(count, output.count / 2)
            for i in 0..<n {
                output[2 * i] += gain * left[read]
                output[2 * i + 1] += gain * right[read]
                read = (read + 1) % Self.capacity
            }
            count -= n
        }
    }

    private let tracks = OSAllocatedUnfairLock(initialState: LiveAudioSource.allCases.map { _ in Track() })

    func apply(_ mix: LiveAudioMix) {
        tracks.withLock { state in
            for source in LiveAudioSource.allCases {
                let gain = mix.gain(source)
                if gain == 0, state[source.rawValue].gain != 0 { state[source.rawValue].clear() }
                state[source.rawValue].gain = gain
            }
        }
    }

    func flush(_ source: LiveAudioSource) {
        tracks.withLock { $0[source.rawValue].clear() }
    }

    struct Ticket {
        let source: LiveAudioSource
        let revision: UInt64
    }

    func ticket(_ source: LiveAudioSource) -> Ticket? {
        tracks.withLock { state in
            let index = source.rawValue
            guard state[index].gain > 0, source != .music || state[index].count < 4096 else { return nil }
            return Ticket(source: source, revision: state[index].revision)
        }
    }

    struct Chunk {
        let ticket: Ticket
        let buffer: AVAudioPCMBuffer
    }

    func append(_ chunk: Chunk) {
        guard chunk.buffer.format == Self.format else { return }
        tracks.withLock { state in
            let index = chunk.ticket.source.rawValue
            guard state[index].revision == chunk.ticket.revision, state[index].gain > 0 else { return }
            state[index].append(chunk.buffer)
        }
    }

    func render(_ output: UnsafeMutableBufferPointer<Float>) {
        output.update(repeating: 0)
        _ = tracks.withLockIfAvailableUnchecked { state in
            for index in state.indices { state[index].mix(output) }
        }
        for i in output.indices {
            let sample = output[i]
            output[i] = sample.isFinite ? min(1, max(-1, sample)) : 0
        }
    }
}

final class VirtualMicrophoneOutput {
    static let uid = "dev.blitzreels.blitzrecorder.microphone"
    private static let mixUID = uid + ".mix"

    static func isOutputID(_ id: String) -> Bool {
        id == uid || id == mixUID
    }

    private let device: AudioDeviceID
    private var callback: AudioDeviceIOProcID?

    static func findDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        let qualifier = mixUID as CFString
        let status = withUnsafePointer(to: qualifier) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), pointer, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    var isConnected: Bool { Self.findDevice() == device }

    init?(mixer: LiveAudioMixer) {
        guard let id = Self.findDevice() else { return nil }
        device = id
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &format) == noErr,
              format.mSampleRate == 48_000, format.mChannelsPerFrame == 2,
              format.mBytesPerFrame == 8, format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return nil }
        let status = AudioDeviceCreateIOProcIDWithBlock(&callback, id, nil) { _, _, _, output, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(output)
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                if buffers.count == 1, buffer.mNumberChannels == 2 {
                    mixer.render(.init(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4))
                } else {
                    memset(data, 0, Int(buffer.mDataByteSize))
                }
            }
        }
        guard status == noErr, let callback, AudioDeviceStart(id, callback) == noErr else { return nil }
    }

    deinit {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
    }
}
