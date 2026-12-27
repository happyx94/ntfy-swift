import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: Reservations, password and settings

extension NtfyClient {
    /// Reserve a topic for the logged-in user, or change what everyone else may do on one they already reserved
    /// (`POST /v1/account/reservation`).
    ///
    /// The user always keeps full access. Other users and anonymous clients get `everyone`. Reserving a topic
    /// ends other people's open subscriptions to it.
    ///
    /// ```swift
    /// try await ntfy.reserveTopic("backups", everyone: .readOnly)
    /// ```
    ///
    /// - Parameters:
    ///   - topic: 1 to 64 letters, digits, `-` or `_`.
    ///   - everyone: access for everyone else. Defaults to ``Account/Reservation/Access/denyAll``.
    /// - Throws: ``NtfyError/invalidTopic(_:)`` for a bad name, before anything is sent.
    ///   ``NtfyError/server(status:code:message:link:)`` with status 401 when not logged in or when the user has no
    ///   tier (admins don't need one), 409 when access rules already exist for the topic or a pattern matching it,
    ///   429 when the tier allows no more reservations. Changing the access of a topic you already hold works at
    ///   the limit too. The server has to allow reservations (`enable-reservations`) for
    ///   ``account()`` to list them.
    public func reserveTopic(_ topic: String, everyone: Account.Reservation.Access = .denyAll) async throws {
        try checkName(topic)
        let body = ReservationRequest(topic: topic, everyone: everyone.rawValue)
        var req = request("POST", ["v1", "account", "reservation"], body: try JSONEncoder().encode(body))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await send(req)
    }

    /// Remove one of the user's topic reservations (`DELETE /v1/account/reservation/{topic}`). The topic goes back
    /// to the server's default access.
    ///
    /// - Parameters:
    ///   - topic: the reserved topic.
    ///   - deleteMessages: also delete the topic's cached messages and attachments.
    /// - Throws: ``NtfyError/invalidTopic(_:)`` for a bad name. ``NtfyError/server(status:code:message:link:)``
    ///   with status 401 when not logged in or when the user hasn't reserved this topic.
    public func removeReservation(_ topic: String, deleteMessages: Bool = false) async throws {
        try checkName(topic)
        var req = request("DELETE", ["v1", "account", "reservation", topic])
        if deleteMessages { req.setValue("true", forHTTPHeaderField: "X-Delete-Messages") }
        _ = try await send(req)
    }

    /// Change the logged-in user's password (`POST /v1/account/password`).
    ///
    /// The server checks `current` even when the client logs in with a token, so a leaked token alone can't
    /// change the password. Existing access tokens keep working. A client that logs in with `.basic` needs the new
    /// password afterwards.
    ///
    /// Doesn't follow redirects, because the body carries both passwords: a redirect throws
    /// ``NtfyError/invalidResponse(_:)`` naming the new location, as with ``createAccessToken(label:expires:)``.
    /// That holds for the client's own session and sessions with a ``CredentialStrippingRedirectDelegate``. A
    /// session you pass in without one follows redirects its own way, passwords included.
    ///
    /// - Throws: ``NtfyError/server(status:code:message:link:)`` with status 400 when `current` is wrong or either
    ///   password is empty, 401 when not logged in, 409 for a user set in the server's config file, 429 after too
    ///   many wrong passwords.
    public func changePassword(current: String, new: String) async throws {
        let body = PasswordChangeRequest(password: current, newPassword: new)
        var req = request("POST", ["v1", "account", "password"], body: try JSONEncoder().encode(body))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await send(req, followRedirects: false)
    }

    /// Change the logged-in user's web app settings (`PATCH /v1/account/settings`). The server stores them with the
    /// account and ``account()`` returns them in ``Account/settings``.
    ///
    /// Only the fields you set are sent; the rest stay as they are. Set `language`, `dateFormat` or `timeFormat` to
    /// an empty string to clear it. The notification fields can only be changed, not cleared.
    ///
    /// ```swift
    /// try await ntfy.updateSettings(AccountSettings(notification: .init(minPriority: 3)))
    /// ```
    ///
    /// - Throws: ``NtfyError/server(status:code:message:link:)`` with status 401 when not logged in.
    public func updateSettings(_ settings: AccountSettings) async throws {
        var req = request("PATCH", ["v1", "account", "settings"], body: try JSONEncoder().encode(settings))
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await send(req)
    }
}

struct ReservationRequest: Encodable {
    var topic: String
    var everyone: String
}

struct PasswordChangeRequest: Encodable {
    var password: String
    var newPassword: String

    enum CodingKeys: String, CodingKey {
        case password
        case newPassword = "new_password"
    }
}

extension Account.Reservation {
    /// What users other than the owner may do on a reserved topic.
    public enum Access: String, Sendable, Hashable, CaseIterable {
        case readWrite = "read-write"
        case readOnly = "read-only"
        case writeOnly = "write-only"
        case denyAll = "deny-all"
    }

    /// ``everyone`` as a typed value. Nil if the server sent a name this library doesn't know.
    public var access: Access? { Access(rawValue: everyone) }
}

/// The web app settings ntfy stores with an account. See ``NtfyClient/updateSettings(_:)``.
///
/// Every field is optional: nil means not set when reading, and leave as is when updating.
public struct AccountSettings: Sendable, Equatable, Codable {
    /// Notification settings.
    public struct Notification: Sendable, Equatable, Codable {
        /// Sound the web app plays, such as `ding`, or `none`.
        public var sound: String?
        /// Lowest priority the web app shows, 1 (min) to 5 (max).
        public var minPriority: Int?
        /// Seconds after which the web app deletes notifications. 0 keeps them.
        public var deleteAfter: Int?

        enum CodingKeys: String, CodingKey {
            case sound
            case minPriority = "min_priority"
            case deleteAfter = "delete_after"
        }

        public init(sound: String? = nil, minPriority: Int? = nil, deleteAfter: Int? = nil) {
            self.sound = sound
            self.minPriority = minPriority
            self.deleteAfter = deleteAfter
        }
    }

    /// Web app language, such as `en` or `de`.
    public var language: String?
    /// Date format the web app uses.
    public var dateFormat: String?
    /// Time format the web app uses.
    public var timeFormat: String?
    /// Notification settings.
    public var notification: Notification?

    enum CodingKeys: String, CodingKey {
        case language, notification
        case dateFormat = "date_format"
        case timeFormat = "time_format"
    }

    public init(
        language: String? = nil, dateFormat: String? = nil, timeFormat: String? = nil,
        notification: Notification? = nil
    ) {
        self.language = language
        self.dateFormat = dateFormat
        self.timeFormat = timeFormat
        self.notification = notification
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ k: CodingKeys) throws -> String? {
            try c.decodeIfPresent(String.self, forKey: k).flatMap { $0.isEmpty ? nil : $0 }
        }
        language = try text(.language)
        dateFormat = try text(.dateFormat)
        timeFormat = try text(.timeFormat)
        notification = try c.decodeIfPresent(Notification.self, forKey: .notification)
    }
}
