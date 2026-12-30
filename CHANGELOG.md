# Changelog

## 0.9.0

- Terms re-acceptance from ntfy 2.41: `acceptTerms()` accepts the server's current terms of service for the
  logged-in user (`POST /v1/account/terms`). `ServerConfig` reads `termsLastUpdated` and `termsAcceptDeadline`,
  `Account` reads `termsAccepted`, and `Account.mustAcceptTerms(_:)` says whether the user still has to accept the
  current terms (admins never do; an acceptance in the same second as the change counts as not yet, since the
  server reports that time rounded down).
- `NtfyError.isTermsNotAccepted` matches the 403 with code 40303 that a 2.41 server sends after the deadline, for
  topic requests and for reservation and synced-subscription changes. After the deadline the server closes open
  streams; the reconnect gets 40303 and the subscription stops instead of retrying. New `NtfyError.code`.
- The CI ntfy server is now 2.41.0, with a past terms change and a far-off deadline, plus a second server whose
  deadline has passed for the lockout test.

## 0.8.0

- Sign-up: `signUp(username:password:email:acceptTerms:)` creates an account (`POST /v1/account`). Anonymous
  clients need the server's `enable-signup`; an admin can create users either way. `acceptTerms` is for servers with
  `terms-url` set (ntfy 2.39+), which reject a sign-up without it. The optional e-mail starts verification on servers
  with e-mail set up. Doesn't follow redirects, since the body carries the password.
- `deleteAccount(password:)` deletes the logged-in account (`DELETE /v1/account`). The server asks for the password
  even on a token login, and the password and tokens stop working right away.
- Synced subscriptions, the topic list the web app and Android app share across devices:
  `addSyncedSubscription(topic:baseURL:displayName:)`, `renameSyncedSubscription(topic:baseURL:displayName:)` and
  `removeSyncedSubscription(topic:baseURL:)`. `baseURL` defaults to the client's server; one passed in must not
  carry a user, password, query or fragment, since it syncs to every device.
- `Account` reads `syncedSubscriptions`, `syncTopic`, `emails` (with primary and pending flags) and `phoneNumbers`.
- `ServerConfig` reads `termsURL`, `privacyURL`, `legalNoticeURL`, `enableResetPassword` and `billingContact`.
- The CI ntfy server is now 2.40.0, with sign-up and a terms URL turned on, and new integration tests cover sign-up,
  terms, account deletion and the synced list against it.

## 0.7.2

- `NtfyError.invalidBaseURL` no longer repeats the URL. A base URL with `?auth=...` or a password in it ended up in
  the error message.

## 0.7.1

- Redirects with a relative `Location` now resolve against the URL that sent them. On Linux and Android,
  Foundation resolved them against the server root, so a server behind a path prefix (say `/ntfy`) that answered
  `Location: next` sent the client to `/next` instead of `/ntfy/.../next`. Absolute locations are left to the system.
  Apple platforms already did this right. Covers `subscribe` too.
- New live server test for a relative redirect behind a prefix.

## 0.7.0

- Server status: `health()` (`GET /v1/health`) and `readiness()` (`GET /v1/ready`, ntfy 2.31+) return what the
  server says, and a 503 with the server's JSON comes back as `healthy == false` or `ready == false` instead of an
  error. `stats()` reads `GET /v1/stats`, and `serverVersion()` reads the admin-only `GET /v1/version`.
- `pollResult(topics:since:scheduled:filter:)` also returns `truncated`, set when the server cut a replay short with
  `X-Messages-Truncated: 1` (ntfy 2.28+ caps replays at 10 MB per topic). `poll` is unchanged and now uses it.
- `publishUnifiedPush(topic:body:)` sends raw bytes with `X-UnifiedPush: 1`, for app servers pushing to a
  UnifiedPush endpoint. Binary bodies come back base64 encoded.
- `Event` reads `encoding` and `poll_id`, and `Event.messageData` gives a message body back as bytes,
  base64-decoded when `encoding` is `base64`. Both fields are kept when an event is encoded again.
- The CI test server has an admin user, and new integration tests run all of this against a real ntfy server.
- The Android emulator tests moved out of CI into their own workflow that runs on release tags and
  by hand, and the emulator boot is retried up to three times. CI still builds the library and the
  tests for Android on every push and PR.

## 0.6.0

- Reserved topics: `reserveTopic(_:everyone:)` reserves a topic or changes what everyone else may do on it, and
  `removeReservation(_:deleteMessages:)` gives it back, optionally deleting its cached messages.
  `Account.Reservation.access` reads the access as a typed value.
- `changePassword(current:new:)`. The server checks the current password even on a token login. Like the token
  calls, it doesn't follow redirects, because the body carries both passwords.
- `updateSettings(_:)` stores web app settings (language, date and time format, notification sound, minimum
  priority, delete after) with the account, and `Account.settings` reads them back. Only fields you set are sent.
- `Account.init` takes a new `settings:` argument with a default, so existing calls compile as before.
- CI runs the tests on an Android emulator (x86_64, API 28, Swift 6.4.4), including the local
  test server cases. Before, Android was build only.
- The Android test build treats warnings as errors too.
- The Android job boots a fresh emulator each run instead of restoring a cached snapshot, which
  had started to hang or fail before the tests ran.

## 0.5.0

- Account API: `account()` returns the user name and role, tier, limits, today's usage with the reset time,
  reserved topics and access tokens (`GET /v1/account`). Works anonymously too.
- Access tokens: `createAccessToken(label:expires:)`, `updateAccessToken(_:label:expires:)` (rename, change the
  expiry, or extend by the server default) and `deleteAccessToken(_:)`. The token to delete goes in the
  `X-Token` header, not the URL. `AccessToken` keeps its secret out of `print()` and `dump()`. These calls don't
  follow redirects, because their bodies carry token values; a redirect throws an error naming the new address.
- `CredentialStrippingRedirectDelegate.credentialHeaders` now includes `X-Token`.
- `serverConfig()` reads `GET /v1/config`: login, sign-up, reservations, e-mail, calls and disallowed topics.
- `Account`, `AccessToken` and `ServerConfig` have public initializers for tests and previews.
- New integration tests run all of this against a real ntfy server with auth.

## 0.4.0

- `publish(_:attachmentFile:filename:)` uploads a file from disk as the attachment. `URLSession` streams it from
  the file, so big clips or archives don't have to fit in memory. The file's own name is used unless you pass one.
  A missing file, a directory or a non-file URL is rejected before anything is sent. The client's own session
  doesn't follow redirects for these uploads (Linux Foundation drops the body on a redirect); you get an error
  naming the new location instead.

## 0.3.0

- Message templating: `publish(_:template:json:)` sends a JSON payload (`Data` or `String`, or any `Encodable`
  with `payload:`) and lets the server render the notification with a built-in template (`.github`, `.grafana`,
  `.alertmanager`), a template file on the server (both need ntfy 2.14 or newer), or inline Go templates for the
  title, message and priority. Template names, attach URLs and filenames (which make the server skip templating)
  and empty or non-UTF-8 payloads are checked before anything is sent.
- DocC catalog with a getting started article and grouped API pages, for the hosted docs on Swift Package Index.
- Doc comment fixes so the docs build without warnings.

## 0.2.0

- `Event`, `Attachment`, `Action` and `EventType` are now `Codable`. Encoding writes the server's JSON format with
  the fields this library models, so stored events decode back to the same value, including action types it
  doesn't know.
- `Event(id:time:...)` and `Attachment(name:...)` initializers, for tests and previews.
- `SubscribeOptions.buffering`: keep only the newest or oldest N events when the consumer falls behind. The
  default stays unbounded. Dropped events count as seen, so a reconnect won't fetch them again.
- If you added your own `Encodable` or `Decodable` conformance to these types on 0.1.0, remove it; it now clashes
  with the built-in one.

## 0.1.0

First release.

- `NtfyClient.publish`: JSON or header mode, every publish parameter (title, priority, tags, click, icon, actions, attach URL, Markdown, delay, e-mail, call, sequence id, cache and Firebase opt-out).
- File uploads as attachments.
- `clear` and `delete` for notification sequences.
- `poll` with `since`, scheduled messages and server-side filters.
- `subscribe`: JSON stream as an `AsyncThrowingStream`, reconnects with `since` and skips duplicates.
- Token and Basic auth. Credentials and extra headers are dropped on cross-origin redirects.
