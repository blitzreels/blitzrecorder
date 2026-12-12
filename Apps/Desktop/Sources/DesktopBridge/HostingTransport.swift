import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HostingRequest {
    let url: URL
    let method: String
    let token: String?
    let body: Data?
    let isPart: Bool
}

struct HostingResponse {
    let data: Data
    let status: Int
}

protocol HostingTransport {
    func send(_ request: HostingRequest) throws -> HostingResponse
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class HostingNetwork: HostingTransport {
    private final class Pending: @unchecked Sendable {
        let signal = DispatchSemaphore(value: 0)
        var response: HostingResponse?
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    func send(_ request: HostingRequest) throws -> HostingResponse {
        let pending = Pending()
        var http = URLRequest(url: request.url)
        http.httpMethod = request.method
        http.httpBody = request.body
        http.timeoutInterval = request.isPart ? 120 : 25
        if let token = request.token { http.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if !request.isPart { http.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let task = session.dataTask(with: http) { data, response, error in
            defer { pending.signal.signal() }
            guard error == nil, let response = response as? HTTPURLResponse else { return }
            pending.response = HostingResponse(data: data ?? Data(), status: response.statusCode)
        }
        task.resume()
        guard pending.signal.wait(timeout: .now() + http.timeoutInterval + 5) == .success, let result = pending.response else {
            task.cancel()
            throw DesktopError.invalid("Couldn’t reach the sharing service. Check your connection and try again.")
        }
        return result
    }
}
