import BlitzRecorderCore
import CCompanion
import Foundation

final class PhoneMonitor: @unchecked Sendable {
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    var id: String { "iphone:" + token }
    private let guardLock = NSLock()
    private let decoding = DispatchQueue(label: "blitzrecorder.phone.video", qos: .userInitiated)
    private let queueSlots = DispatchSemaphore(value: 6)
    private let executable: URL
    private var frame = Data()
    private var sequence = 0
    private var lastFrame: Date?
    private var dimensions = (width: 0, height: 0)
    private var lastInput: Int64?
    private var needsKey = true
    private var running = true
    private var warning = ""
    private var process: Process?
    private var input: FileHandle?
    #if os(Windows)
    private let writer: OpaquePointer
    #else
    private let folder: URL
    #endif

    static var decoder: URL {
        #if os(Windows)
        return Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("muxer/ffmpeg.exe")
        #elseif os(macOS)
        return URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        #else
        return URL(fileURLWithPath: "/usr/bin/ffmpeg")
        #endif
    }

    init(executable: URL) throws {
        self.executable = executable
        #if os(Windows)
        guard let writer = br_phone_writer(token) else {
            throw DesktopError.invalid("Could not start the iPhone camera preview.")
        }
        self.writer = writer
        #else
        #if os(Linux)
        let root = URL(fileURLWithPath: "/dev/shm", isDirectory: true)
        #else
        let root = FileManager.default.temporaryDirectory
        #endif
        folder = root.appendingPathComponent("blitzrecorder-" + token, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        #endif
    }

    deinit {
        stopDecoder()
        #if os(Windows)
        br_phone_release(writer)
        #else
        try? FileManager.default.removeItem(at: folder)
        #endif
    }

    func close() {
        guardLock.lock()
        running = false
        guardLock.unlock()
        decoding.async { [weak self] in self?.stopDecoder() }
    }

    private func stopDecoder() {
        try? input?.close()
        input = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    func state(after version: Int) -> Fields {
        guardLock.lock()
        defer { guardLock.unlock() }
        let current = running && (lastFrame?.timeIntervalSinceNow ?? -100) > -5
        var info: Fields = ["id": id, "width": dimensions.width, "height": dimensions.height, "sequence": sequence,
                            "ready": current, "warning": warning]
        if current && version >= 0 && version != sequence {
            info["image"] = "data:image/jpeg;base64," + frame.base64EncodedString()
        }
        return info
    }

    func publish(_ jpeg: Data) {
        guard jpeg.count <= 2097152, let size = Self.dimensions(jpeg) else { return }
        guardLock.lock()
        defer { guardLock.unlock() }
        guard running else { return }
        #if os(Windows)
        jpeg.withUnsafeBytes {
            br_phone_publish(writer, $0.bindMemory(to: UInt8.self).baseAddress, Int32(jpeg.count))
        }
        #else
        do {
            try jpeg.write(to: folder.appendingPathComponent("monitor.jpg"), options: .atomic)
        } catch {
            warning = "Unable to update the iPhone camera. Check available memory."
            return
        }
        #endif
        warning = ""
        sequence += 1
        dimensions = size
        lastFrame = Date()
        frame = jpeg
    }

    private static func dimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard data.starts(with: [255, 216]), data.count > 16 else { return nil }
        return data.withUnsafeBytes { bytes in
            let raw = bytes.bindMemory(to: UInt8.self)
            func value(_ index: Int) -> Int { Int(raw[index]) * 256 + Int(raw[index + 1]) }
            var cursor = 2
            while cursor + 9 < raw.count, raw[cursor] == 255 {
                let tag = raw[cursor + 1]
                cursor += 2
                let length = value(cursor)
                guard length >= 2, length <= raw.count - cursor else { return nil }
                if (192...194).contains(tag), length >= 8 {
                    let width = value(cursor + 5), height = value(cursor + 3)
                    guard (2...2048).contains(width), (2...2048).contains(height) else { return nil }
                    return (width, height)
                }
                if tag == 218 { return nil }
                cursor += length
            }
            return nil
        }
    }

    static func annexB(_ packet: RemoteCameraMonitorVideoFrame) throws -> Data {
        guard (2...4096).contains(packet.width), (2...4096).contains(packet.height), !packet.data.isEmpty else {
            throw DesktopError.invalid("Invalid camera preview dimensions.")
        }
        let marker: [UInt8] = [0, 0, 0, 1]
        var result = Data()
        if packet.isKeyFrame {
            for parameter in [packet.h264SPS, packet.h264PPS].compactMap({ $0 }) {
                result.append(contentsOf: marker)
                result.append(parameter)
            }
        }
        var remaining = packet.data[...]
        while !remaining.isEmpty {
            let length = remaining.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length <= remaining.count - 4 else {
                throw DesktopError.invalid("Invalid camera preview packet.")
            }
            remaining = remaining.dropFirst(4)
            result.append(contentsOf: marker)
            result.append(remaining.prefix(length))
            remaining = remaining.dropFirst(length)
        }
        return result
    }

    func submit(_ packet: RemoteCameraMonitorVideoFrame) {
        guardLock.lock()
        if let previous = lastInput, packet.sequenceNumber != previous &+ 1 { needsKey = true }
        lastInput = packet.sequenceNumber
        guard running, (!needsKey || packet.isKeyFrame), queueSlots.wait(timeout: .now()) == .success else {
            needsKey = true
            guardLock.unlock()
            return
        }
        needsKey = false
        guardLock.unlock()
        decoding.async { [weak self] in
            guard let self else { return }
            defer { self.queueSlots.signal() }
            do {
                if self.input == nil { try self.startDecoder() }
                try self.input?.write(contentsOf: PhoneMonitor.annexB(packet))
            } catch {
                self.stopDecoder()
                self.guardLock.lock()
                self.needsKey = true
                self.warning = "The iPhone preview stopped. Reconnect to restore it."
                self.guardLock.unlock()
            }
        }
    }

    private func startDecoder() throws {
        let task = Process()
        let stdin = Pipe(), stdout = Pipe()
        task.executableURL = executable
        task.arguments = ["-nostdin", "-v", "error", "-probesize", "64", "-analyzeduration", "0",
            "-threads", "1", "-flags", "low_delay", "-f", "h264", "-i", "pipe:0",
            "-vf", "scale='min(960,iw)':'min(960,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
            "-threads", "1", "-q:v", "3", "-c:v", "mjpeg", "-pix_fmt", "yuvj420p", "-f", "image2pipe", "pipe:1"]
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice
        try task.run()
        input = stdin.fileHandleForWriting
        process = task
        let reader = stdout.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { try? reader.close() }
            let start = Data([255, 216]), end = Data([255, 217])
            var bytes = Data()
            while self != nil, let next = try? reader.read(upToCount: 32768), !next.isEmpty {
                bytes.append(next)
                while let stop = bytes.range(of: end) {
                    if let begin = bytes.range(of: start, in: bytes.startIndex..<stop.lowerBound) {
                        self?.publish(bytes.subdata(in: begin.lowerBound..<stop.upperBound))
                    }
                    bytes.removeSubrange(bytes.startIndex..<stop.upperBound)
                }
                if bytes.count > 2097152 { bytes.removeAll() }
            }
        }
    }
}
