import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: Sign-up, account deletion and synced subscriptions

extension NtfyClient {
    /// Create an account (`POST /v1/account`).
    ///
    /// Without credentials this is a sign-up, which the server has to allow (`enable-signup`,
    /// ``ServerConfig/enableSignup``). A client logged in as an admin can create users even when sign-up is off.
    /// Either way the new user gets the `user` role and no tier. Log in with the new name and password afterwards.
    ///
    /// ```swift
    /// let config = try await NtfyClient(baseURL: server).serverConfig()
    /// try await NtfyClient(baseURL: server).signUp(
    ///     username: "kim", password: password, acceptTerms: config.termsURL != nil)
    /// ```
    ///
    /// - Parameters:
    ///   - username: the new user name.
    ///   - password: the new password.
    ///   - email: optional address. The server checks its format either way. One with e-mail set up mails a
    ///     verification link, and the address becomes the primary one once it's verified.
    ///   - acceptTerms: set it when the user accepted the terms at ``ServerConfig/termsURL``. A server with
    ///     `terms-url` set (ntfy 2.39+) rejects a sign-up without it and stores when they were accepted. Not needed
    ///     when an admin creates the user.
    /// - Throws: ``NtfyError/server(status:code:message:link:)`` with status 400 when sign-up is off and the client
    ///   isn't an admin (code 40022), the user name isn't allowed (40046), the e-mail address isn't valid (40050), or
    ///   the terms weren't accepted (40073); 401 when sign-up is on but the client is logged in as a user who isn't
    ///   an admin; 404 from a server without user accounts (no auth file); 409 when the user name is taken (40901);
    ///   429 after too many sign-ups from one address (6 a day by default).
    ///
    /// Doesn't follow redirects, because the body carries the password: a redirect throws
    /// ``NtfyError/invalidResponse(_:)`` naming the new location, as with ``changePassword(current:new:)``.
    public func signUp(username: String, password: String, email: String? = nil, acceptTerms: Bool = false)
        async throws
    {
        let body = SignUpRequest(
            username: username, password: password, email: email.flatMap { $0.isEmpty ? nil : $0 },
            acceptTerms: acceptTerms ? true : nil)
        var req = request("POST", ["v1", "account"], body: try JSONEncoder().encode(body))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await send(req, followRedirects: false)
    }

    /// Delete the logged-in user's account (`DELETE /v1/account`).
    ///
    /// The server asks for the current password even on a token login. It removes the user's reservations and
    /// their topics' cached messages and cancels a paid subscription. The password and the user's tokens stop
    /// working right away. The user name stays taken until the server purges deleted users.
    ///
    /// - Parameter password: the user's current password.
    /// - Throws: ``NtfyError/server(status:code:message:link:)`` with status 400 when the password is empty (code
    ///   40000) or wrong (40026), 401 when not logged in, 409 for a user set in the server's config file (40905), 429
    ///   after too many wrong passwords (42909). Doesn't follow redirects, because the body carries the password.
    public func deleteAccount(password: String) async throws {
        let body = PasswordConfirmation(password: password)
        var req = request("DELETE", ["v1", "account"], body: try JSONEncoder().encode(body))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await send(req, followRedirects: false)
    }

    /// Accept the server's current terms of service for the logged-in user (`POST /v1/account/terms`, ntfy 2.41+).
    ///
    /// A server that changed its terms (``ServerConfig/termsLastUpdated``) asks users to accept them again, and after
    /// ``ServerConfig/termsAcceptDeadline`` it refuses their topic requests with code 40303
    /// (``NtfyError/isTermsNotAccepted``). Show the user ``ServerConfig/termsURL`` first: calling this is the
    /// acceptance. Afterwards ``Account/termsAccepted`` is set and topics work again. A subscription that threw
    /// 40303 has stopped, so start it again.
    ///
    /// ```swift
    /// let config = try await ntfy.serverConfig()
    /// if try await ntfy.account().mustAcceptTerms(config) {
    ///     // show config.termsURL, then on "Accept":
    ///     try await ntfy.acceptTerms()
    /// }
    /// ```
    ///
    /// - Throws: ``NtfyError/server(status:code:message:link:)`` with status 401 when not logged in, or 404 from a
    ///   server without terms of service (`terms-url` not set) or older than 2.41.
    public func acceptTerms() async throws {
        _ = try await send(request("POST", ["v1", "account", "terms"]))
    }

    /// Add a topic to the subscriptions stored with the account (`POST /v1/account/subscription`), the list the web
    /// app and the Android app keep in sync across devices. ``Account/syncedSubscriptions`` reads it back.
    ///
    /// This only stores the entry. To get messages, use ``subscribe(topics:since:filter:options:)``.
    ///
    /// ```swift
    /// try await ntfy.addSyncedSubscription(topic: "backups", displayName: "Backups")
    /// ```
    ///
    /// - Parameters:
    ///   - topic: the topic.
    ///   - baseURL: server the topic lives on, stored as given. Defaults to this client's server without a trailing
    ///     slash, the way the apps store it. It must be an http or https URL without a user, password, query or
    ///     fragment, since it syncs to every device.
    ///   - displayName: name the apps show instead of the topic.
    /// - Returns: the stored entry.
    /// - Throws: ``NtfyError/invalidTopic(_:)`` for a bad name and ``NtfyError/invalidBaseURL(_:)`` for a bad
    ///   `baseURL`, before anything is sent. ``NtfyError/server(status:code:message:link:)`` with status 401 when not
    ///   logged in, 409 when the account already has this topic on this server (code 40903).
    @discardableResult
    public func addSyncedSubscription(topic: String, baseURL: URL? = nil, displayName: String? = nil)
        async throws -> SyncedSubscription
    {
        try checkName(topic)
        let entry = SyncedSubscription(baseURL: try syncBaseURL(baseURL), topic: topic, displayName: displayName)
        var req = request("POST", ["v1", "account", "subscription"], body: try JSONEncoder().encode(entry))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try decode(SyncedSubscription.self, from: try await send(req), what: "a subscription")
    }

    /// Change the display name of a synced subscription (`PATCH /v1/account/subscription`). Nil clears it.
    ///
    /// `topic` and `baseURL` have to match the stored entry exactly. Topics stored by other apps aren't checked
    /// against the topic name rules here, so any entry ``Account/syncedSubscriptions`` lists can be renamed.
    ///
    /// - Returns: the stored entry.
    /// - Throws: ``NtfyError/invalidTopic(_:)`` for an empty topic and ``NtfyError/invalidBaseURL(_:)`` for a bad
    ///   `baseURL`. ``NtfyError/server(status:code:message:link:)`` with status 401 when not logged in, 404 when the
    ///   account has no such subscription.
    @discardableResult
    public func renameSyncedSubscription(topic: String, baseURL: URL? = nil, displayName: String?)
        async throws -> SyncedSubscription
    {
        guard !topic.isEmpty else { throw NtfyError.invalidTopic(topic) }
        let entry = SyncedSubscription(baseURL: try syncBaseURL(baseURL), topic: topic, displayName: displayName)
        var req = request("PATCH", ["v1", "account", "subscription"], body: try JSONEncoder().encode(entry))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try decode(SyncedSubscription.self, from: try await send(req), what: "a subscription")
    }

    /// Remove a topic from the account's synced subscriptions (`DELETE /v1/account/subscription`). Removing one
    /// that isn't there succeeds too. `topic` and `baseURL` have to match the stored entry exactly.
    ///
    /// - Throws: ``NtfyError/invalidTopic(_:)`` for an empty topic or one that can't go in a header,
    ///   ``NtfyError/invalidBaseURL(_:)`` for a bad `baseURL`. ``NtfyError/server(status:code:message:link:)`` with
    ///   status 401 when not logged in.
    public func removeSyncedSubscription(topic: String, baseURL: URL? = nil) async throws {
        let base = try syncBaseURL(baseURL)
        guard headerSafe(topic) else { throw NtfyError.invalidTopic(topic) }
        var req = request("DELETE", ["v1", "account", "subscription"])
        // The server reads these from headers, since a DELETE has no body.
        req.setValue(base, forHTTPHeaderField: "X-BaseURL")
        req.setValue(topic, forHTTPHeaderField: "X-Topic")
        _ = try await send(req)
    }

    /// The server URL for a synced subscription. An explicit one is checked and used as given; the default is the
    /// client's server without a trailing slash, the way the apps write it.
    func syncBaseURL(_ url: URL?) throws -> String {
        guard let url else {
            var s = baseURL.absoluteString
            while s.hasSuffix("/") { s.removeLast() }
            return s
        }
        // Errors don't repeat the URL, since it may hold a password or a token.
        let c = URLComponents(url: url, resolvingAgainstBaseURL: true)
        guard ["http", "https"].contains(c?.scheme?.lowercased() ?? ""), c?.host?.isEmpty == false else {
            throw NtfyError.invalidBaseURL("not an http or https URL")
        }
        guard c?.user == nil, c?.password == nil, c?.query == nil, c?.fragment == nil else {
            throw NtfyError.invalidBaseURL("a synced subscription's URL must not have a user, password, query or fragment")
        }
        let s = url.absoluteString
        guard headerSafe(s) else { throw NtfyError.invalidBaseURL("the URL must be plain ASCII") }
        return s
    }

    /// Printable ASCII and not empty, so it can go in a header as is.
    func headerSafe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }
}

struct SignUpRequest: Encodable {
    var username: String
    var password: String
    var email: String?
    var acceptTerms: Bool?

    enum CodingKeys: String, CodingKey {
        case username, password, email
        case acceptTerms = "accept_terms"
    }
}

struct PasswordConfirmation: Encodable {
    var password: String
}

/// A topic stored in the account's subscription list, which the ntfy web app and Android app sync across devices.
/// See ``NtfyClient/addSyncedSubscription(topic:baseURL:displayName:)``.
public struct SyncedSubscription: Sendable, Equatable, Codable {
    /// Server the topic lives on, as stored, such as `https://ntfy.sh`.
    public var baseURL: String
    public var topic: String
    /// Name the apps show instead of the topic. Nil if not set.
    public var displayName: String?

    enum CodingKeys: String, CodingKey {
        case topic
        case baseURL = "base_url"
        case displayName = "display_name"
    }

    public init(baseURL: String, topic: String, displayName: String? = nil) {
        self.baseURL = baseURL
        self.topic = topic
        self.displayName = displayName
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        topic = try c.decode(String.self, forKey: .topic)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(topic, forKey: .topic)
        // Always sent, as null when there's no name, so a rename to nil reads as a clear.
        try c.encode(displayName, forKey: .displayName)
    }
}
