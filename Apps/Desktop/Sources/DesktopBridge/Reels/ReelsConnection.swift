import Foundation

struct ReelsAccount {
    struct Workspace {
        let id: String
        let name: String
        let plan: String
    }

    let id: String
    let email: String
    let workspaces: [Workspace]
    var selected: String?

    init(_ response: Fields, preferred: String?) throws {
        guard let user = response["user"] as? Fields, let id = user["id"] as? String, UUID(uuidString: id) != nil,
              let email = user["email"] as? String, let entries = response["workspaces"] as? [Fields] else {
            throw DesktopError.invalid("Could not read the BlitzReels account.")
        }
        let candidates = entries.compactMap { row -> Workspace? in
            guard let key = row["id"] as? String, UUID(uuidString: key) != nil, let name = row["name"] as? String else { return nil }
            return Workspace(id: key, name: name, plan: row["plan"] as? String ?? "")
        }
        self.id = id
        self.email = email
        workspaces = candidates
        let requested = preferred ?? response["default_workspace_id"] as? String
        selected = candidates.first { $0.id == requested }?.id ?? candidates.first?.id
    }

    var publicFields: Fields {
        let values = workspaces.map { ["id": $0.id, "name": $0.name, "plan": $0.plan] }
        return ["email": email, "workspaces": values, "selected": selected ?? ""]
    }
}

final class ReelsConnection {
    let service: ReelsTransport
    let vault: ReelsSecrets
    let openURL: (URL) throws -> Void
    private var refresh: ReelsRefresh?
    var clientID: String? { refresh?.clientID }
    private var access: String?
    private var deadline = Date.distantPast
    private(set) var account: ReelsAccount?
    private(set) var remembered = false

    init(service: ReelsTransport, vault: ReelsSecrets, openURL: @escaping (URL) throws -> Void) {
        self.service = service
        self.vault = vault
        self.openURL = openURL
    }

    private func authorize(cancelled: () -> Bool) throws {
        let discovery = try service.fetch(.init(path: ".well-known/oauth-authorization-server", token: nil, body: nil, key: nil))
        guard let raw = discovery["authorization_endpoint"] as? String,
              let endpoint = URL(string: raw), endpoint.scheme == "https",
              let host = endpoint.host?.lowercased(), host == "blitzreels.com" || host.hasSuffix(".blitzreels.com") || host.hasSuffix(".supabase.co")
        else { throw DesktopError.invalid("BlitzReels sign-in is unavailable.") }
        if cancelled() { throw CancellationError() }
        let callback = try ReelsCallback()
        let proof = callback.proof
        let registration: Fields = [
            "client_name": "BlitzRecorder", "client_uri": "https://blitzreels.com/blitzrecorder",
            "redirect_uris": [proof.redirect], "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"], "token_endpoint_auth_method": "none", "scope": "openid email profile"
        ]
        let registered = try service.fetch(.init(path: "api/oauth/register", token: nil, body: registration, key: nil))
        guard let client = registered["client_id"] as? String, UUID(uuidString: client) != nil else {
            throw DesktopError.invalid("BlitzReels could not register this device.")
        }
        if cancelled() { throw CancellationError() }
        try openURL(proof.authorizationURL(endpoint: endpoint, clientID: client))
        let code = try callback.wait(isCancelled: cancelled)
        if cancelled() { throw CancellationError() }
        let body: Fields = ["client_id": client, "code_verifier": proof.verifier, "code": code,
                            "redirect_uri": proof.redirect, "grant_type": "authorization_code"]
        try exchange(body: body, client: client, previous: nil)
    }

    private func exchange(body: Fields, client: String, previous: String?) throws {
        let reply = try service.fetch(.init(path: "api/oauth/token", token: nil, body: body, key: nil))
        guard let token = reply["access_token"] as? String, !token.isEmpty, !token.contains("\n"), !token.contains("\r"),
              let seconds = reply["expires_in"] as? Double, seconds > 0,
              let renewed = reply["refresh_token"] as? String ?? previous, !renewed.isEmpty else {
            throw DesktopError.invalid("Sign in to BlitzReels again to continue.")
        }
        let credential = ReelsRefresh(clientID: client, token: renewed)
        access = token
        deadline = Date().addingTimeInterval(seconds)
        refresh = credential
        let saved = vault.store(credential)
        if !saved && remembered { _ = vault.clear() }
        remembered = saved
    }

    private func token(force: Bool) throws -> String {
        if let access, !force, deadline.timeIntervalSinceNow > 60 { return access }
        guard let previous = refresh else { throw DesktopError.invalid("Connect to BlitzReels first.") }
        let body: Fields = ["grant_type": "refresh_token", "client_id": previous.clientID, "refresh_token": previous.token]
        do {
            try exchange(body: body, client: previous.clientID, previous: previous.token)
        } catch let error as ReelsServiceError where error.expired {
            clear()
            throw error
        }
        guard let access else { throw DesktopError.invalid("Connect to BlitzReels again.") }
        return access
    }

    func send(path: String, body: Fields? = nil, key: String? = nil) throws -> Fields {
        func perform(_ force: Bool) throws -> Fields {
            let bearer = try token(force: force)
            return try service.fetch(.init(path: "api/blitzrecorder/" + path, token: bearer, body: body, key: key))
        }
        do { return try perform(false) }
        catch let error as ReelsServiceError where error.expired && refresh != nil { return try perform(true) }
    }

    func connect(interactive: Bool, preferred: String?, cancelled: () -> Bool) throws {
        if refresh == nil {
            refresh = vault.restore()
            remembered = refresh != nil
        }
        if refresh == nil {
            if !interactive { return }
            try authorize(cancelled: cancelled)
        }
        if cancelled() { throw CancellationError() }
        do {
            account = try ReelsAccount(send(path: "connection"), preferred: preferred)
        } catch let error as ReelsServiceError where error.expired {
            clear()
            if !interactive { return }
            try authorize(cancelled: cancelled)
            account = try ReelsAccount(send(path: "connection"), preferred: preferred)
        }
    }

    func choose(_ id: String) throws {
        guard account?.workspaces.contains(where: { $0.id == id }) == true else {
            throw DesktopError.invalid("Choose a workspace from your BlitzReels account.")
        }
        account?.selected = id
    }

    private func clear() {
        account = nil
        access = nil
        refresh = nil
        deadline = .distantPast
        if remembered { _ = vault.clear() }
        remembered = false
    }

    func disconnect() throws {
        defer { clear() }
        guard let client = refresh?.clientID else { return }
        do { _ = try send(path: "connection/revoke", body: ["client_id": client]) }
        catch let error as ReelsServiceError where error.expired { return }
        catch { throw DesktopError.invalid("Disconnected on this computer. Check the app connection in BlitzReels when you’re online.") }
    }
}
