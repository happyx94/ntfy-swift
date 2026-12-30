import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: Account and access tokens

extension NtfyClient {
    /// The account the client is logged in as: who it is, the server's limits for it and today's usage, and its
    /// access tokens (`GET /v1/account`).
    ///
    /// Works without credentials too: an anonymous client gets ``Account/Role/anonymous`` with the limits and usage
    /// the server applies to its IP address. Wrong credentials throw ``NtfyError/server(status:code:message:link:)``
    /// with status 401.
    ///
    /// ```swift
    /// let me = try await ntfy.account()
    /// if let stats = me.stats, let limits = me.limits {
    ///     print("\(stats.messages) of \(limits.messages) messages today, \(stats.messagesRemaining) left")
    /// }
    /// ```
    public func account() async throws -> Account {
        let data = try await send(request("GET", ["v1", "account"]))
        return try decode(Account.self, from: data, what: "an account")
    }

    /// Create an access token for the logged-in user (`POST /v1/account/token`). Log in with `.basic` or an
    /// existing token first.
    ///
    /// ```swift
    /// let admin = try NtfyClient(baseURL: server, auth: .basic(username: "phil", password: password))
    /// let token = try await admin.createAccessToken(label: "backup script", expires: .never)
    /// let script = try NtfyClient(baseURL: server, auth: .token(token.token))
    /// ```
    ///
    /// - Parameters:
    ///   - label: name shown in the web app's token list.
    ///   - expires: when the token stops working. Nil uses the server's default, which is 72 hours from now.
    /// - Returns: the new token, including its secret ``AccessToken/token`` value. Treat it like a password;
    ///   ``account()`` lists it too.
    /// - Throws: ``NtfyError/server(status:code:message:link:)`` with status 401 when the client isn't logged in.
    ///
    /// The server keeps at most 60 tokens per user. Making one more removes the extras, starting with tokens that
    /// never expire and then those that expire soonest.
    ///
    /// The token calls don't follow redirects, because their bodies carry token values: a redirect throws
    /// ``NtfyError/invalidResponse(_:)`` naming the new location. That applies to the client's own session and to
    /// sessions with a ``CredentialStrippingRedirectDelegate``; any other session you pass in handles redirects its
    /// own way.
    public func createAccessToken(
        label: String? = nil, expires: AccessToken.Expiry? = nil
    ) async throws -> AccessToken {
        let body = TokenRequest(label: label, expires: expires?.unixSeconds)
        var req = request("POST", ["v1", "account", "token"], body: try JSONEncoder().encode(body))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try decode(AccessToken.self, from: try await send(req, followRedirects: false), what: "a token")
    }

    /// Change the label or expiry of one of the user's access tokens (`PATCH /v1/account/token`).
    ///
    /// With neither `label` nor `expires`, the server extends the token by its default (72 hours from now), the
    /// same way the web app keeps its session alive. With only `label`, the expiry stays as it was.
    ///
    /// - Parameters:
    ///   - token: the token to change. Nil means the token this client is logged in with, which needs `.token`
    ///     auth.
    ///   - label: new label.
    ///   - expires: new expiry.
    /// - Throws: ``NtfyError/invalidHeader(_:)`` for a `token` that's empty or has spaces or non-ASCII characters,
    ///   before anything is sent. ``NtfyError/server(status:code:message:link:)`` with status 401 when not logged
    ///   in, 409 for a token set in the server's config (those can't be changed through the API), 400 when `token`
    ///   is nil and the client doesn't use `.token` auth. Doesn't follow redirects, like
    ///   ``createAccessToken(label:expires:)``.
    @discardableResult
    public func updateAccessToken(
        _ token: String? = nil, label: String? = nil, expires: AccessToken.Expiry? = nil
    ) async throws -> AccessToken {
        if let token { try checkTokenValue(token) }
        let body = TokenRequest(token: token, label: label, expires: expires?.unixSeconds)
        var req = request("PATCH", ["v1", "account", "token"], body: try JSONEncoder().encode(body))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try decode(AccessToken.self, from: try await send(req, followRedirects: false), what: "a token")
    }

    /// Delete one of the user's access tokens (`DELETE /v1/account/token`). It stops working right away.
    ///
    /// - Parameter token: the token to delete. Nil means the token this client is logged in with (`.token` auth),
    ///   which logs the client out: later calls fail with 401.
    /// - Throws: ``NtfyError/invalidHeader(_:)`` for a `token` that's empty or has spaces or non-ASCII characters.
    ///   ``NtfyError/server(status:code:message:link:)`` with status 401 when not logged in, 409 for a token set
    ///   in the server's config, 400 when `token` is nil and the client doesn't use `.token` auth. Doesn't follow
    ///   redirects, like ``createAccessToken(label:expires:)``.
    public func deleteAccessToken(_ token: String? = nil) async throws {
        var req = request("DELETE", ["v1", "account", "token"])
        if let token {
            try checkTokenValue(token)
            // The server reads it from X-Token, so it stays out of the URL and access logs.
            req.setValue(token, forHTTPHeaderField: "X-Token")
        }
        _ = try await send(req, followRedirects: false)
    }

    /// What the server allows and has turned on (`GET /v1/config`): logins, sign-up, reservations, e-mail and
    /// phone calls, the topic names it doesn't allow, and its terms, privacy and legal links. Doesn't need credentials.
    ///
    /// A server without this endpoint answers 404.
    public func serverConfig() async throws -> ServerConfig {
        let data = try await send(request("GET", ["v1", "config"]))
        return try decode(ServerConfig.self, from: data, what: "the server config")
    }

    func checkTokenValue(_ token: String) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else {
            throw NtfyError.invalidHeader("X-Token")
        }
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data, what: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw NtfyError.invalidResponse("expected \(what), got \(data.count) bytes")
        }
    }
}

/// Body of the token create and update calls. Nil fields are left out.
struct TokenRequest: Encodable {
    var token: String?
    var label: String?
    var expires: Int64?
}

// MARK: Types

/// An ntfy account as the server reports it in ``NtfyClient/account()``.
///
/// Only the parts useful outside the web app are modelled: identity, tier, limits, usage, reserved topics,
/// tokens, synced subscriptions, e-mail addresses, phone numbers and the stored web app settings. Fields the server leaves out come back as 0, false, nil or empty.
public struct Account: Sendable, Equatable, Decodable {
    /// The user's role on the server.
    public enum Role: Sendable, Hashable {
        case admin
        case user
        /// Not logged in. ``Account/username`` is then `*`.
        case anonymous
        /// A role this library doesn't know, as the server sent it.
        case other(String)

        init(_ raw: String) {
            switch raw {
            case "admin": self = .admin
            case "user": self = .user
            case "anonymous": self = .anonymous
            default: self = .other(raw)
            }
        }
    }

    /// Paid or admin-assigned tier, with its own limits.
    public struct Tier: Sendable, Equatable, Decodable {
        public var code: String
        public var name: String

        public init(code: String, name: String) {
            self.code = code
            self.name = name
        }
    }

    /// The server's limits for this account. Message, e-mail, call and bandwidth limits are per day; sizes are
    /// bytes; durations are seconds.
    public struct Limits: Sendable, Equatable, Decodable {
        /// What the limits are based on: `"ip"` for anonymous users and users without a tier, `"tier"` otherwise.
        public var basis: String?
        /// Messages per day.
        public var messages: Int64
        /// How long the server keeps messages in its cache.
        public var messageExpiry: TimeInterval
        /// E-mails per day.
        public var emails: Int64
        /// Phone calls per day.
        public var calls: Int64
        /// Topics the user may reserve.
        public var reservations: Int64
        /// Total size of all attachments the user has stored.
        public var attachmentTotalSize: Int64
        /// Size of one attachment.
        public var attachmentFileSize: Int64
        /// How long the server keeps attachments.
        public var attachmentExpiry: TimeInterval
        /// Attachment bytes per day, up and down.
        public var attachmentBandwidth: Int64

        enum CodingKeys: String, CodingKey {
            case basis, messages, emails, calls, reservations
            case messageExpiry = "messages_expiry_duration"
            case attachmentTotalSize = "attachment_total_size"
            case attachmentFileSize = "attachment_file_size"
            case attachmentExpiry = "attachment_expiry_duration"
            case attachmentBandwidth = "attachment_bandwidth"
        }

        public init(
            basis: String? = nil, messages: Int64 = 0, messageExpiry: TimeInterval = 0, emails: Int64 = 0,
            calls: Int64 = 0, reservations: Int64 = 0, attachmentTotalSize: Int64 = 0, attachmentFileSize: Int64 = 0,
            attachmentExpiry: TimeInterval = 0, attachmentBandwidth: Int64 = 0
        ) {
            self.basis = basis
            self.messages = messages
            self.messageExpiry = messageExpiry
            self.emails = emails
            self.calls = calls
            self.reservations = reservations
            self.attachmentTotalSize = attachmentTotalSize
            self.attachmentFileSize = attachmentFileSize
            self.attachmentExpiry = attachmentExpiry
            self.attachmentBandwidth = attachmentBandwidth
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            basis = try c.decodeIfPresent(String.self, forKey: .basis)
            messages = try c.decodeIfPresent(Int64.self, forKey: .messages) ?? 0
            messageExpiry = TimeInterval(try c.decodeIfPresent(Int64.self, forKey: .messageExpiry) ?? 0)
            emails = try c.decodeIfPresent(Int64.self, forKey: .emails) ?? 0
            calls = try c.decodeIfPresent(Int64.self, forKey: .calls) ?? 0
            reservations = try c.decodeIfPresent(Int64.self, forKey: .reservations) ?? 0
            attachmentTotalSize = try c.decodeIfPresent(Int64.self, forKey: .attachmentTotalSize) ?? 0
            attachmentFileSize = try c.decodeIfPresent(Int64.self, forKey: .attachmentFileSize) ?? 0
            attachmentExpiry = TimeInterval(try c.decodeIfPresent(Int64.self, forKey: .attachmentExpiry) ?? 0)
            attachmentBandwidth = try c.decodeIfPresent(Int64.self, forKey: .attachmentBandwidth) ?? 0
        }
    }

    /// Today's usage. The daily counts start over at ``resetAt``.
    public struct Stats: Sendable, Equatable, Decodable {
        public var messages: Int64
        public var messagesRemaining: Int64
        public var emails: Int64
        public var emailsRemaining: Int64
        public var calls: Int64
        public var callsRemaining: Int64
        public var reservations: Int64
        public var reservationsRemaining: Int64
        /// Bytes of attachments the user has stored right now.
        public var attachmentTotalSize: Int64
        public var attachmentTotalSizeRemaining: Int64
        /// When the daily counts start over. Nil if the server didn't say.
        public var resetAt: Date?

        enum CodingKeys: String, CodingKey {
            case messages, emails, calls, reservations
            case messagesRemaining = "messages_remaining"
            case emailsRemaining = "emails_remaining"
            case callsRemaining = "calls_remaining"
            case reservationsRemaining = "reservations_remaining"
            case attachmentTotalSize = "attachment_total_size"
            case attachmentTotalSizeRemaining = "attachment_total_size_remaining"
            case resetAt = "reset_at"
        }

        public init(
            messages: Int64 = 0, messagesRemaining: Int64 = 0, emails: Int64 = 0, emailsRemaining: Int64 = 0,
            calls: Int64 = 0, callsRemaining: Int64 = 0, reservations: Int64 = 0, reservationsRemaining: Int64 = 0,
            attachmentTotalSize: Int64 = 0, attachmentTotalSizeRemaining: Int64 = 0, resetAt: Date? = nil
        ) {
            self.messages = messages
            self.messagesRemaining = messagesRemaining
            self.emails = emails
            self.emailsRemaining = emailsRemaining
            self.calls = calls
            self.callsRemaining = callsRemaining
            self.reservations = reservations
            self.reservationsRemaining = reservationsRemaining
            self.attachmentTotalSize = attachmentTotalSize
            self.attachmentTotalSizeRemaining = attachmentTotalSizeRemaining
            self.resetAt = resetAt
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func n(_ k: CodingKeys) throws -> Int64 { try c.decodeIfPresent(Int64.self, forKey: k) ?? 0 }
            messages = try n(.messages)
            messagesRemaining = try n(.messagesRemaining)
            emails = try n(.emails)
            emailsRemaining = try n(.emailsRemaining)
            calls = try n(.calls)
            callsRemaining = try n(.callsRemaining)
            reservations = try n(.reservations)
            reservationsRemaining = try n(.reservationsRemaining)
            attachmentTotalSize = try n(.attachmentTotalSize)
            attachmentTotalSizeRemaining = try n(.attachmentTotalSizeRemaining)
            resetAt = try c.decodeIfPresent(Int64.self, forKey: .resetAt).flatMap {
                $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil
            }
        }
    }

    /// A topic the user has reserved, so only they can use it.
    public struct Reservation: Sendable, Equatable, Decodable {
        public var topic: String
        /// What everyone else may do on it, as the server names it: `read-write`, `read-only`, `write-only` or
        /// `deny-all`. ``access`` has it as a typed value.
        public var everyone: String

        public init(topic: String, everyone: String) {
            self.topic = topic
            self.everyone = everyone
        }
    }

    /// An e-mail address on the account.
    public struct Email: Sendable, Equatable, Decodable {
        public var address: String
        /// The address password-reset links and account mail go to.
        public var primary: Bool
        /// Not verified yet: the server mailed a link and is waiting for it to be opened.
        public var pending: Bool

        public init(address: String, primary: Bool = false, pending: Bool = false) {
            self.address = address
            self.primary = primary
            self.pending = pending
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            address = try c.decode(String.self, forKey: .address)
            primary = try c.decodeIfPresent(Bool.self, forKey: .primary) ?? false
            pending = try c.decodeIfPresent(Bool.self, forKey: .pending) ?? false
        }

        enum CodingKeys: String, CodingKey { case address, primary, pending }
    }

    /// User name, or `*` when not logged in.
    public var username: String
    public var role: Role
    /// True for a user set up in the server's config file rather than through the API.
    public var provisioned: Bool
    public var tier: Tier?
    public var limits: Limits?
    public var stats: Stats?
    public var reservations: [Reservation]
    /// The user's access tokens, including the secret values. Empty for anonymous users.
    public var tokens: [AccessToken]
    /// Web app settings stored with the account. All nil for anonymous users and users who never changed them.
    public var settings: AccountSettings
    /// Topics stored with the account, which the web app and Android app sync across devices. See
    /// ``NtfyClient/addSyncedSubscription(topic:baseURL:displayName:)``.
    public var syncedSubscriptions: [SyncedSubscription]
    /// Topic on which the server posts an event whenever the account changes, so apps know to reload it. Nil for
    /// anonymous users. Anyone who knows it can watch for those events, so keep it private like a token.
    public var syncTopic: String?
    /// The account's e-mail addresses, verified and pending. Only listed by servers with e-mail set up.
    public var emails: [Email]
    /// Verified phone numbers for call notifications. Only listed by servers with calls set up.
    public var phoneNumbers: [String]
    /// When the user last accepted the server's terms of service, at sign-up or through
    /// ``NtfyClient/acceptTerms()``. Nil if they never did or the server doesn't report it. Servers report it from
    /// ntfy 2.41, but 2.39 and 2.40 already stored it at sign-up, so after an upgrade those accounts show that time.
    public var termsAccepted: Date?

    /// True when the client isn't logged in.
    public var isAnonymous: Bool { role == .anonymous }

    /// True when the user has to accept the server's current terms of service: the terms changed
    /// (``ServerConfig/termsLastUpdated``) and the user hasn't accepted them since. Admins and anonymous users never
    /// do. Once ``ServerConfig/termsAcceptDeadline`` has passed, such a user can't use any topic, or change their
    /// reservations and synced subscriptions, until they call ``NtfyClient/acceptTerms()``.
    ///
    /// An acceptance in the same second as the change counts as not yet: the server may hold the change time to a
    /// fraction of a second, but reports it rounded down. Accepting again is always allowed.
    public func mustAcceptTerms(_ config: ServerConfig) -> Bool {
        guard let updated = config.termsLastUpdated, role != .admin, role != .anonymous else { return false }
        guard let accepted = termsAccepted else { return true }
        return accepted.timeIntervalSince1970.rounded(.down) <= updated.timeIntervalSince1970.rounded(.down)
    }

    enum CodingKeys: String, CodingKey {
        case username, role, provisioned, tier, limits, stats, reservations, tokens, emails
        case syncedSubscriptions = "subscriptions"
        case syncTopic = "sync_topic"
        case phoneNumbers = "phone_numbers"
        case termsAccepted = "terms_accepted"
    }

    public init(
        username: String, role: Role, provisioned: Bool = false, tier: Tier? = nil, limits: Limits? = nil,
        stats: Stats? = nil, reservations: [Reservation] = [], tokens: [AccessToken] = [],
        settings: AccountSettings = AccountSettings(), syncedSubscriptions: [SyncedSubscription] = [],
        syncTopic: String? = nil, emails: [Email] = [], phoneNumbers: [String] = [], termsAccepted: Date? = nil
    ) {
        self.username = username
        self.role = role
        self.provisioned = provisioned
        self.tier = tier
        self.limits = limits
        self.stats = stats
        self.reservations = reservations
        self.tokens = tokens
        self.settings = settings
        self.syncedSubscriptions = syncedSubscriptions
        self.syncTopic = syncTopic
        self.emails = emails
        self.phoneNumbers = phoneNumbers
        self.termsAccepted = termsAccepted
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        username = try c.decode(String.self, forKey: .username)
        role = Role(try c.decodeIfPresent(String.self, forKey: .role) ?? "")
        provisioned = try c.decodeIfPresent(Bool.self, forKey: .provisioned) ?? false
        tier = try c.decodeIfPresent(Tier.self, forKey: .tier)
        limits = try c.decodeIfPresent(Limits.self, forKey: .limits)
        stats = try c.decodeIfPresent(Stats.self, forKey: .stats)
        reservations = try c.decodeIfPresent([Reservation].self, forKey: .reservations) ?? []
        tokens = try c.decodeIfPresent([AccessToken].self, forKey: .tokens) ?? []
        syncedSubscriptions = try c.decodeIfPresent([SyncedSubscription].self, forKey: .syncedSubscriptions) ?? []
        syncTopic = try c.decodeIfPresent(String.self, forKey: .syncTopic).flatMap { $0.isEmpty ? nil : $0 }
        emails = try c.decodeIfPresent([Email].self, forKey: .emails) ?? []
        phoneNumbers = try c.decodeIfPresent([String].self, forKey: .phoneNumbers) ?? []
        termsAccepted = try unixDate(c, .termsAccepted)
        // The settings sit at the top level of the account object.
        settings = try AccountSettings(from: decoder)
    }
}

/// An access token for an ntfy user. Use the ``token`` value with ``NtfyClient/Auth/token(_:)``.
///
/// The secret value is kept out of `print()`, `dump()` and debugger output, like ``NtfyClient/Auth``.
public struct AccessToken: Sendable, Equatable, Decodable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// When a token stops working.
    public enum Expiry: Sendable, Equatable {
        /// The token doesn't expire.
        case never
        /// The token expires at this time (second precision).
        case at(Date)

        /// Expires this many seconds from now.
        public static func after(_ seconds: TimeInterval) -> Expiry { .at(Date().addingTimeInterval(seconds)) }

        static let latest: Int64 = 253_402_300_799

        var unixSeconds: Int64 {
            switch self {
            case .never: return 0
            case .at(let d):
                let t = d.timeIntervalSince1970.rounded(.down)
                // Capped at the end of year 9999, so a huge or infinite interval can't trap or overflow.
                guard t.isFinite else { return t > 0 ? Self.latest : 1 }
                return Int64(Swift.min(Swift.max(t, 1), Double(Self.latest)))
            }
        }
    }

    /// The secret token value. Server-made tokens start with `tk_`.
    public var token: String
    public var label: String?
    /// When the token was last used. Nil if the server didn't say.
    public var lastAccess: Date?
    /// IP address the token was last used from. Nil if unknown.
    public var lastOrigin: String?
    /// When the token stops working. Nil means it doesn't expire.
    public var expires: Date?
    /// True for a token set in the server's config file. Those can't be changed or deleted through the API.
    public var provisioned: Bool

    enum CodingKeys: String, CodingKey {
        case token, label, expires, provisioned
        case lastAccess = "last_access"
        case lastOrigin = "last_origin"
    }

    public init(
        token: String, label: String? = nil, lastAccess: Date? = nil, lastOrigin: String? = nil, expires: Date? = nil,
        provisioned: Bool = false
    ) {
        self.token = token
        self.label = label
        self.lastAccess = lastAccess
        self.lastOrigin = lastOrigin
        self.expires = expires
        self.provisioned = provisioned
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func date(_ k: CodingKeys) throws -> Date? {
            try c.decodeIfPresent(Int64.self, forKey: k).flatMap {
                $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil
            }
        }
        token = try c.decode(String.self, forKey: .token)
        label = try c.decodeIfPresent(String.self, forKey: .label).flatMap { $0.isEmpty ? nil : $0 }
        lastAccess = try date(.lastAccess)
        // A token that was never used reports 0.0.0.0 on some paths.
        lastOrigin = try c.decodeIfPresent(String.self, forKey: .lastOrigin).flatMap {
            $0.isEmpty || $0 == "0.0.0.0" || $0 == "invalid IP" ? nil : $0
        }
        expires = try date(.expires)
        provisioned = try c.decodeIfPresent(Bool.self, forKey: .provisioned) ?? false
    }

    public var description: String {
        var parts = ["token: <redacted>"]
        if let label { parts.append("label: \(label)") }
        parts.append("expires: \(expires.map { "\($0)" } ?? "never")")
        if provisioned { parts.append("provisioned") }
        return "AccessToken(" + parts.joined(separator: ", ") + ")"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(
            self, children: ["label": label as Any, "expires": expires as Any, "provisioned": provisioned],
            displayStyle: .struct)
    }
}

/// Server settings from ``NtfyClient/serverConfig()``. Fields an older server doesn't send come back false or
/// empty.
public struct ServerConfig: Sendable, Equatable, Decodable {
    /// The server's public URL as configured. Empty if it isn't set.
    public var baseURL: String
    /// The web app can log users in.
    public var enableLogin: Bool
    /// The web app asks users to log in before it shows anything. API access is set by the server's access
    /// rules, not by this.
    public var requireLogin: Bool
    /// Anyone can create an account.
    public var enableSignup: Bool
    /// Users can reserve topics.
    public var enableReservations: Bool
    /// The server can send e-mail notifications.
    public var enableEmails: Bool
    /// The server can make phone calls.
    public var enableCalls: Bool
    /// The server has paid tiers.
    public var enablePayments: Bool
    /// The web app can receive notifications through Web Push.
    public var enableWebPush: Bool
    /// Topic names the server won't accept, such as `docs` or `v1`.
    public var disallowedTopics: [String]
    /// Users can reset a forgotten password by e-mail.
    public var enableResetPassword: Bool
    /// Terms of service users accept when they sign up (ntfy 2.39+). When set, pass `acceptTerms: true` to
    /// ``NtfyClient/signUp(username:password:email:acceptTerms:)`` once the user accepted them.
    public var termsURL: URL?
    /// Privacy policy link the web app shows (ntfy 2.39+).
    public var privacyURL: URL?
    /// Legal notice link the web app shows (ntfy 2.39+).
    public var legalNoticeURL: URL?
    /// Contact for billing questions, a URL or an e-mail address. Nil if not set.
    public var billingContact: String?
    /// When the terms of service last changed (ntfy 2.41+). Users who haven't accepted them since are asked to, see
    /// ``Account/mustAcceptTerms(_:)``. Nil if not set.
    public var termsLastUpdated: Date?
    /// When users who haven't accepted the current terms lose access to all topics (ntfy 2.41+). From then on the
    /// server closes their open subscriptions and answers their topic requests, and changes to their reservations
    /// and synced subscriptions, with 403 and code 40303 (``NtfyError/isTermsNotAccepted``), until they call
    /// ``NtfyClient/acceptTerms()``. Nil if there is no deadline.
    public var termsAcceptDeadline: Date?

    enum CodingKeys: String, CodingKey {
        case baseURL = "base_url"
        case enableLogin = "enable_login"
        case requireLogin = "require_login"
        case enableSignup = "enable_signup"
        case enableReservations = "enable_reservations"
        case enableEmails = "enable_emails"
        case enableCalls = "enable_calls"
        case enablePayments = "enable_payments"
        case enableWebPush = "enable_web_push"
        case disallowedTopics = "disallowed_topics"
        case enableResetPassword = "enable_reset_password"
        case termsURL = "terms_url"
        case privacyURL = "privacy_url"
        case legalNoticeURL = "legal_notice_url"
        case billingContact = "billing_contact"
        case termsLastUpdated = "terms_last_updated"
        case termsAcceptDeadline = "terms_accept_deadline"
    }

    public init(
        baseURL: String = "", enableLogin: Bool = false, requireLogin: Bool = false, enableSignup: Bool = false,
        enableReservations: Bool = false, enableEmails: Bool = false, enableCalls: Bool = false,
        enablePayments: Bool = false, enableWebPush: Bool = false, disallowedTopics: [String] = [],
        enableResetPassword: Bool = false, termsURL: URL? = nil, privacyURL: URL? = nil, legalNoticeURL: URL? = nil,
        billingContact: String? = nil, termsLastUpdated: Date? = nil, termsAcceptDeadline: Date? = nil
    ) {
        self.baseURL = baseURL
        self.enableLogin = enableLogin
        self.requireLogin = requireLogin
        self.enableSignup = enableSignup
        self.enableReservations = enableReservations
        self.enableEmails = enableEmails
        self.enableCalls = enableCalls
        self.enablePayments = enablePayments
        self.enableWebPush = enableWebPush
        self.disallowedTopics = disallowedTopics
        self.enableResetPassword = enableResetPassword
        self.termsURL = termsURL
        self.privacyURL = privacyURL
        self.legalNoticeURL = legalNoticeURL
        self.billingContact = billingContact
        self.termsLastUpdated = termsLastUpdated
        self.termsAcceptDeadline = termsAcceptDeadline
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ k: CodingKeys) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: k) ?? false }
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        enableLogin = try flag(.enableLogin)
        requireLogin = try flag(.requireLogin)
        enableSignup = try flag(.enableSignup)
        enableReservations = try flag(.enableReservations)
        enableEmails = try flag(.enableEmails)
        enableCalls = try flag(.enableCalls)
        enablePayments = try flag(.enablePayments)
        enableWebPush = try flag(.enableWebPush)
        disallowedTopics = try c.decodeIfPresent([String].self, forKey: .disallowedTopics) ?? []
        enableResetPassword = try flag(.enableResetPassword)
        // Empty means not set. A value Foundation can't parse comes back nil instead of failing the whole config.
        func link(_ k: CodingKeys) throws -> URL? {
            try c.decodeIfPresent(String.self, forKey: k).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        }
        termsURL = try link(.termsURL)
        privacyURL = try link(.privacyURL)
        legalNoticeURL = try link(.legalNoticeURL)
        billingContact = try c.decodeIfPresent(String.self, forKey: .billingContact).flatMap { $0.isEmpty ? nil : $0 }
        termsLastUpdated = try unixDate(c, .termsLastUpdated)
        termsAcceptDeadline = try unixDate(c, .termsAcceptDeadline)
    }
}

/// A Unix timestamp in seconds, where 0 or a missing key means not set.
fileprivate func unixDate<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) throws -> Date? {
    guard let seconds = try c.decodeIfPresent(Int64.self, forKey: key), seconds > 0 else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(seconds))
}
