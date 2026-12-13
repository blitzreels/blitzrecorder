import CCompanion
import Foundation

struct ReelsRefresh: Codable, Equatable {
    let clientID: String
    let token: String
}

protocol ReelsSecrets {
    func restore() -> ReelsRefresh?
    func store(_ access: ReelsRefresh) -> Bool
    func clear() -> Bool
}

struct SystemReelsSecrets: ReelsSecrets {
    #if os(Linux)
    private func keyring(_ verb: String, data: Data? = nil) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/secret-tool")
        let label = verb == "store" ? ["--label=BlitzRecorder – BlitzReels"] : []
        process.arguments = [verb] + label + ["application", "com.blitzreels.blitzrecorder", "service", "BlitzReels"]
        let output = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if data != nil { process.standardInput = input } else { process.standardInput = FileHandle.nullDevice }
        do {
            try process.run()
            if let data {
                try input.fileHandleForWriting.write(contentsOf: data)
                try input.fileHandleForWriting.close()
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 45
            while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning { process.terminate(); return nil }
            guard process.terminationStatus == 0 else { return nil }
            return try output.fileHandleForReading.readToEnd() ?? Data()
        } catch { return nil }
    }
    #endif

    func restore() -> ReelsRefresh? {
        #if os(Windows)
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = br_reels_restore(&buffer, 4096)
        guard count > 0 else { return nil }
        return try? JSONDecoder().decode(ReelsRefresh.self, from: Data(buffer.prefix(Int(count))))
        #elseif os(Linux)
        guard let data = keyring("lookup") else { return nil }
        return try? JSONDecoder().decode(ReelsRefresh.self, from: data)
        #else
        return nil
        #endif
    }

    func store(_ access: ReelsRefresh) -> Bool {
        guard let data = try? JSONEncoder().encode(access), data.count < 2500 else { return false }
        #if os(Windows)
        return br_reels_store(Array(data), Int32(data.count)) == 1
        #elseif os(Linux)
        return keyring("store", data: data) != nil
        #else
        return false
        #endif
    }

    func clear() -> Bool {
        #if os(Windows)
        return br_reels_forget() == 1
        #elseif os(Linux)
        return keyring("clear") != nil
        #else
        return true
        #endif
    }
}
