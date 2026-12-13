import CCompanion
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

enum ReelsDigest {
    static func sha256(_ data: Data) throws -> Data {
        #if canImport(CryptoKit)
        return Data(SHA256.hash(data: data))
        #else
        var output = [UInt8](repeating: 0, count: 32)
        guard data.withUnsafeBytes({ br_desktop_sha256($0.bindMemory(to: UInt8.self).baseAddress, data.count, &output) }) == 1
        else { throw DesktopError.invalid("Could not verify the BlitzReels request.") }
        return Data(output)
        #endif
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return encode(Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) }))
    }
}

struct ReelsProof {
    let state: String
    let verifier: String
    let port: UInt16

    var redirect: String { "http://127.0.0.1:\(port)/oauth/callback" }

    func authorizationURL(endpoint: URL, clientID: String) throws -> URL {
        guard endpoint.scheme == "https", endpoint.host?.isEmpty == false, endpoint.user == nil,
              endpoint.password == nil, endpoint.fragment == nil,
              var request = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw DesktopError.invalid("BlitzReels did not provide a secure sign-in page.")
        }
        let challenge = ReelsDigest.encode(try ReelsDigest.sha256(Data(verifier.utf8)))
        request.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: "openid email profile"),
            .init(name: "state", value: state), .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256")
        ]
        guard let url = request.url else { throw DesktopError.invalid("Could not start BlitzReels sign-in.") }
        return url
    }

    enum Answer: Equatable { case code(String), rejected, unrelated }

    func parse(_ raw: String) -> Answer {
        let lines = raw.components(separatedBy: "\r\n")
        guard let line = lines.first, line.hasPrefix("GET /oauth/callback?"),
              lines.filter({ $0.lowercased().hasPrefix("host:") }).map({
                  $0.dropFirst(5).trimmingCharacters(in: .whitespaces)
              }) == ["127.0.0.1:\(port)"] else { return .unrelated }
        let parts = line.components(separatedBy: " ")
        guard parts.count == 3, ["HTTP/1.1", "HTTP/1.0"].contains(parts[2]),
              let path = URLComponents(string: parts[1]), path.fragment == nil,
              let items = path.queryItems else { return .unrelated }
        func values(_ key: String) -> [String] {
            items.filter { $0.name == key }.map { $0.value ?? "" }
        }
        guard values("state") == [state] else { return .unrelated }
        guard values("error").isEmpty else { return .rejected }
        let codes = values("code")
        guard codes.count == 1, let code = codes.first, !code.isEmpty, code.utf8.count <= 4096 else {
            return .unrelated
        }
        return .code(code)
    }
}

final class ReelsCallback {
    private let listener: OpaquePointer
    let proof: ReelsProof

    init() throws {
        var port: UInt16 = 0
        guard let channel = br_reels_listener(&port) else {
            throw DesktopError.invalid("Could not start local sign-in. Close other sign-in windows and try again.")
        }
        listener = channel
        proof = .init(state: ReelsDigest.random(), verifier: ReelsDigest.random(), port: port)
    }

    deinit { br_phone_close(listener) }

    private func receive(_ client: OpaquePointer) -> ReelsProof.Answer {
        defer { br_phone_close(client) }
        var input = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        let end = Data("\r\n\r\n".utf8)
        while input.count < 16384, ProcessInfo.processInfo.systemUptime < deadline {
            let count = br_phone_read(client, &buffer, 2048, 300)
            if count <= 0 { return .unrelated }
            input.append(contentsOf: buffer.prefix(Int(count)))
            guard let stop = input.range(of: end) else { continue }
            let answer = proof.parse(String(decoding: input[..<stop.lowerBound], as: UTF8.self))
            let status = answer == .unrelated ? "400 Bad Request" : "200 OK"
            let message = answer == .unrelated ? "This sign-in link has expired. Return to BlitzRecorder." :
                "Return to BlitzRecorder to finish signing in. You may close this tab."
            let headers = ["HTTP/1.1 " + status, "Content-Type: text/plain; charset=utf-8",
                           "Cache-Control: no-store", "Connection: close", "Content-Length: \(message.utf8.count)"]
            let response = Array((headers.joined(separator: "\r\n") + "\r\n\r\n" + message).utf8)
            _ = br_phone_send(client, response, response.count)
            return answer
        }
        return .unrelated
    }

    func wait(isCancelled: () -> Bool) throws -> String {
        let deadline = ProcessInfo.processInfo.systemUptime + 240
        while ProcessInfo.processInfo.systemUptime < deadline {
            if isCancelled() { throw CancellationError() }
            guard let client = br_reels_client(listener, 200) else { continue }
            switch receive(client) {
            case .unrelated: continue
            case .rejected: throw DesktopError.invalid("Sign-in was declined in the browser.")
            case .code(let value): return value
            }
        }
        throw DesktopError.invalid("The sign-in window expired. Connect to BlitzReels again.")
    }

    static func open(_ url: URL) throws {
        let error = DesktopError.invalid("Could not open your default browser.")
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { throw error }
        #if os(Windows)
        guard url.absoluteString.withCString(br_reels_browser) == 1 else { throw error }
        #else
        let process = Process()
        #if os(macOS)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xdg-open")
        #endif
        process.arguments = [url.absoluteString]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        #endif
    }
}
