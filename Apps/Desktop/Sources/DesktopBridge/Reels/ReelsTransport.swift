import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ReelsRequest {
    let path: String
    let token: String?
    let body: Fields?
    let key: String?
}

struct ReelsUpload {
    let url: URL
    let source: URL
    let size: Int
    let type: String
    let progress: (Double) -> Void
    let cancelled: () -> Bool
}

protocol ReelsTransport {
    func fetch(_ request: ReelsRequest) throws -> Fields
    func upload(_ file: ReelsUpload) throws
}

struct ReelsServiceError: LocalizedError {
    let code: String
    let status: Int
    let message: String

    var errorDescription: String? { message }
    var expired: Bool {
        status == 401 || ["invalid_grant", "invalid_client", "invalid_token", "unauthorized_client"].contains(code)
    }
}

final class ReelsNetwork: ReelsTransport {
    static let origin = URL(string: "https://blitzreels.com/")!

    private final class Pending: @unchecked Sendable {
        let signal = DispatchSemaphore(value: 0)
        var response: HostingResponse?
        func complete(data: Data?, response: URLResponse?, error: Error?) {
            defer { signal.signal() }
            guard error == nil, let response = response as? HTTPURLResponse else { return }
            self.response = HostingResponse(data: data ?? Data(), status: response.statusCode)
        }
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 3600
        config.timeoutIntervalForRequest = 120
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    deinit { session.invalidateAndCancel() }

    static func validate(_ reply: HostingResponse) throws -> Fields {
        let fields = (try? JSONSerialization.jsonObject(with: reply.data)) as? Fields
        if !(200..<300).contains(reply.status) {
            let code = (fields?["error_code"] as? String) ?? (fields?["error"] as? String) ?? ""
            let fallback: String
            switch reply.status {
            case 401: fallback = "Connect to BlitzReels again."
            case 402: fallback = "Check your plan in BlitzReels before sending."
            case 403: fallback = "Choose a workspace where you can create projects."
            case 413: fallback = "This video is too large. Export a smaller file."
            case 429: fallback = "BlitzReels is busy. Wait a minute before trying again."
            default: fallback = "BlitzReels could not complete this request. Try again."
            }
            let message = (fields?["message"] as? String).map { String($0.prefix(280)) } ?? fallback
            throw ReelsServiceError(code: code, status: reply.status, message: message)
        }
        guard let fields else { throw DesktopError.invalid("Could not read the BlitzReels response.") }
        return fields
    }

    func fetch(_ request: ReelsRequest) throws -> Fields {
        guard let url = URL(string: request.path, relativeTo: Self.origin)?.absoluteURL, url.scheme == "https",
              url.host == Self.origin.host, url.user == nil, url.password == nil, url.port == nil,
              (url.path.hasPrefix("/api/") || url.path == "/.well-known/oauth-authorization-server")
        else { throw DesktopError.invalid("Choose a BlitzReels destination.") }
        var http = URLRequest(url: url)
        http.timeoutInterval = 30
        if let body = request.body {
            http.httpMethod = "POST"
            http.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token = request.token { http.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let key = request.key { http.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        let pending = Pending()
        let task = session.dataTask(with: http) { pending.complete(data: $0, response: $1, error: $2) }
        task.resume()
        guard pending.signal.wait(timeout: .now() + 40) == .success, let reply = pending.response else {
            task.cancel()
            throw DesktopError.invalid("Could not reach BlitzReels. Check your connection and try again.")
        }
        return try Self.validate(reply)
    }

    static func canUpload(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil else { return false }
        return host.hasSuffix(".r2.cloudflarestorage.com") || host.hasSuffix(".blitzreels.com")
    }

    func upload(_ file: ReelsUpload) throws {
        guard Self.canUpload(file.url) else { throw DesktopError.invalid("BlitzReels returned an unknown upload address.") }
        if file.cancelled() { throw CancellationError() }
        var http = URLRequest(url: file.url)
        http.httpMethod = "PUT"
        http.timeoutInterval = 3600
        http.setValue(file.type, forHTTPHeaderField: "Content-Type")
        http.setValue(String(file.size), forHTTPHeaderField: "Content-Length")
        let pending = Pending()
        let task = session.uploadTask(with: http, fromFile: file.source) {
            pending.complete(data: $0, response: $1, error: $2)
        }
        task.resume()
        while pending.signal.wait(timeout: .now() + 0.2) == .timedOut {
            if file.cancelled() { task.cancel(); throw CancellationError() }
            file.progress(min(1, max(0, Double(task.countOfBytesSent) / Double(file.size))))
        }
        guard let result = pending.response, (200..<300).contains(result.status) else {
            throw DesktopError.invalid("Upload interrupted. Retry to finish sending this file.")
        }
        file.progress(1)
    }
}
