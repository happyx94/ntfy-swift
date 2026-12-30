# ntfy-swift

[![CI](https://github.com/happyx94/ntfy-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/happyx94/ntfy-swift/actions/workflows/ci.yml)
[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhappyx94%2Fntfy-swift%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/happyx94/ntfy-swift)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhappyx94%2Fntfy-swift%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/happyx94/ntfy-swift)

Swift client for [ntfy](https://ntfy.sh): publish notifications and subscribe to topics on ntfy.sh or your own
server. No dependencies, Swift 6 language mode, works on Apple platforms, Linux and Android.

This is an unofficial library and isn't affiliated with the ntfy project.

## Install

```swift
.package(url: "https://github.com/happyx94/ntfy-swift.git", from: "0.9.0"),
```

and add `.product(name: "Ntfy", package: "ntfy-swift")` to your target. macOS 13, iOS 16, tvOS 16, watchOS 9,
visionOS 1 or Linux with Swift 6.0 or newer, or Android with the Swift SDK for Android (CI runs the
tests on an emulator with Swift 6.4 for each release).

## Publish

```swift
import Ntfy

let ntfy = try NtfyClient()  // https://ntfy.sh
try await ntfy.publish(topic: "my-alerts", "Backup finished")

let home = try NtfyClient(baseURL: URL(string: "https://ntfy.example.com")!, auth: .token("tk_..."))
var m = Message(topic: "backups", message: "Nightly backup failed on nas01", title: "Backup", priority: .high)
m.tags = ["warning", "floppy_disk"]
m.click = URL(string: "https://nas01.example.com/logs")
m.actions = [
    .view(label: "Logs", url: URL(string: "https://nas01.example.com/logs")!),
    .http(label: "Retry", url: URL(string: "https://nas01.example.com/api/retry")!, method: "POST", clear: true),
]
let sent = try await home.publish(m)
print(sent.id, sent.expires.map { "\($0)" } ?? "not cached")
```

Every publish parameter is on `Message`: `title`, `priority`, `tags`, `click`, `icon`, `attach` (a URL),
`filename`, `markdown`, `actions`, `delay`, `timezone`, `email`, `call`, `sequenceID`, `cache` and `firebase`.

By default the message goes out as one JSON object. Pass `mode: .headers` to POST the text to the topic URL with
`X-*` headers instead (non-ASCII values are RFC 2047 encoded, which ntfy decodes).

Attach a file:

```swift
try await home.publish(Message(topic: "cameras", message: "Motion at the door"), attachment: jpegData, filename: "door.jpg")
```

Or send one straight from disk. It's streamed, not read into memory, and the file's name is used unless you pass
`filename:`:

```swift
try await home.publish(Message(topic: "cameras", message: "Clip from the door"), attachmentFile: clipURL)
```

The server's attachment limit still applies (15 MB by default); a bigger file gets a 413. File uploads don't
follow redirects, because not every platform sends the file again; point `baseURL` at the final address.

Update, clear or delete a notification by sequence id:

```swift
try await home.publish(Message(topic: "jobs", message: "Export 10%", sequenceID: "export-42"))
try await home.publish(Message(topic: "jobs", message: "Export done", sequenceID: "export-42"))
try await home.clear(topic: "jobs", sequenceID: "export-42")
try await home.delete(topic: "jobs", sequenceID: "export-42")
```

## Forward a webhook with a template

The server can turn a JSON payload into the notification itself. Use one of its built-in templates for GitHub,
Grafana or Alertmanager, a template file on your server (both need ntfy 2.14 or newer), or inline Go templates:

```swift
// A GitHub webhook body you received, as Data or String
try await home.publish(Message(topic: "repo-events"), template: .github, json: body)

// Inline: title, message and priority rendered from the payload
try await home.publish(
    Message(topic: "alerts", tags: ["rotating_light"]),
    template: .inline(
        title: "{{.title}}",
        message: "{{range .alerts}}{{.labels.instance}}\n{{end}}",
        priority: #"{{if eq .status "firing"}}5{{else}}3{{end}}"#),
    json: alertJSON)
```

Pass `payload:` instead of `json:` to encode any `Encodable` value. The other `Message` fields (tags, click,
actions, delay and so on) still apply. With a template file, the message's title, message and priority fill in
what the file doesn't set; the built-in files set no priority, and servers before 2.32 ignore the one you send.
Templating the priority inline needs ntfy 2.17 or newer. Template errors come back as `NtfyError.server` with
ntfy's code, for example `40043` for a template that doesn't parse.

## Subscribe

```swift
for try await event in home.subscribe(topics: ["backups", "cameras"]) where event.isMessage {
    print(event.topic, event.title ?? "", event.message ?? "")
}
```

`subscribe` reads ntfy's JSON stream. When the connection drops it reconnects with `since=` set to the last message
it saw, so nothing the server still has in its cache is missed, and it skips messages it already gave you. Bad
credentials or a forbidden topic end the stream with an error instead of retrying. Tune it with `SubscribeOptions`
(backoff, idle timeout, keepalives, buffering). Break out of the loop or cancel the task to stop.

By default the stream keeps every event until you read it. For a consumer that can fall behind, cap it:
`SubscribeOptions(buffering: .newest(100))`. Events dropped that way are not fetched again on reconnect; use `poll`
with `since:` to catch up if you need them.

To read what's cached and return:

```swift
let recent = try await home.poll(topics: ["backups"], since: .duration(3600))
let urgent = try await home.poll(topics: ["backups"], filter: Filter(priorities: [.high, .max]))
```

ntfy 2.28 and newer caps a replay at 10 MB per topic and keeps the newest messages. `pollResult` tells you when that
happened:

```swift
let page = try await home.pollResult(topics: ["backups"])
if page.truncated { print("older messages were left out") }
```

## Storing events

`Event` is `Codable` and encodes in the server's JSON format (the fields this library models), so you can keep
messages on disk and decode them later:

```swift
let data = try JSONEncoder().encode(recent)
let restored = try JSONDecoder().decode([Event].self, from: data)
```

## Account and access tokens

Check what the server allows you and how much of it you've used today:

```swift
let me = try await home.account()
if let limits = me.limits, let stats = me.stats {
    print("\(stats.messagesRemaining) of \(limits.messages) messages left, resets \(stats.resetAt.map { "\($0)" } ?? "?")")
    print("attachments up to \(limits.attachmentFileSize) bytes")
}
```

Make a token for a script instead of handing it your password, and delete it when you're done:

```swift
let admin = try NtfyClient(baseURL: server, auth: .basic(username: "phil", password: password))
let t = try await admin.createAccessToken(label: "backup script", expires: .after(30 * 86400))
let script = try NtfyClient(baseURL: server, auth: .token(t.token))

try await admin.updateAccessToken(t.token, label: "nightly backup")
try await admin.deleteAccessToken(t.token)
```

`account()` also lists the user's tokens, tier and reserved topics. On a client using `.token` auth,
`updateAccessToken()` without arguments extends its own token by the server's default (72 hours) and
`deleteAccessToken()` deletes it, which logs the client out. The token calls need a login and don't follow redirects,
since their bodies carry token values. `serverConfig()` tells you whether the server has logins, sign-up, reservations, e-mail or calls turned
on.

Reserve a topic so only you can publish to it, change your password, or store web app settings:

```swift
try await admin.reserveTopic("backups", everyone: .readOnly)   // calling it again changes the access
// later, to give it back:
try await admin.removeReservation("backups", deleteMessages: true)

try await admin.updateSettings(AccountSettings(notification: .init(minPriority: 3)))
let newPassword = "a long new password"
try await admin.changePassword(current: password, new: newPassword)   // admin's .basic login is stale after this
```

Reserving needs a user with a tier that allows reservations, or an admin, and the server has to have
`enable-reservations` on for `account()` to list them. `changePassword` checks the current password even on a
token login and doesn't follow redirects. Empty strings clear the text settings.

Sign up, keep the account's subscription list in sync with the ntfy apps, or delete the account:

```swift
let anon = try NtfyClient(baseURL: server)
let config = try await anon.serverConfig()
// Show config.termsURL first if the server has one; then:
try await anon.signUp(username: "kim", password: password, acceptTerms: config.termsURL != nil)

let kim = try NtfyClient(baseURL: server, auth: .basic(username: "kim", password: password))
try await kim.addSyncedSubscription(topic: "backups", displayName: "Backups")
try await kim.renameSyncedSubscription(topic: "backups", displayName: "Nightly backups")
print(try await kim.account().syncedSubscriptions)
try await kim.removeSyncedSubscription(topic: "backups")

try await kim.deleteAccount(password: password)
```

Sign-up needs user accounts (an auth file) and `enable-signup` on the server. An admin can create users even with
sign-up off. A server with `terms-url` set (ntfy 2.39+) turns away a sign-up that doesn't accept the terms. The
synced list is the one the web app and the Android app share across devices; adding a topic to it doesn't subscribe
this client. `deleteAccount` asks for the password even on a token login. Neither call follows redirects.

When a server changes its terms (ntfy 2.41+), users have to accept them again. After the server's deadline, their
topic requests and changes to reservations or synced subscriptions fail with code 40303 until they do:

```swift
let config = try await kim.serverConfig()
if try await kim.account().mustAcceptTerms(config) {
    // Show config.termsURL; calling acceptTerms() is the acceptance.
    try await kim.acceptTerms()
}

do {
    for try await event in kim.subscribe(topics: ["backups"]) { print(event) }
} catch let e as NtfyError where e.isTermsNotAccepted {
    // Past config.termsAcceptDeadline: ask the user, call acceptTerms(), then subscribe again.
}
```

## Server status

```swift
let health = try await home.health()        // GET /v1/health, healthy: false on a 503
let ready = try await home.readiness()      // GET /v1/ready (ntfy 2.31+), for load balancers
let stats = try await home.stats()          // messages published since start, messages per second
let version = try await admin.serverVersion()   // needs an admin login
```

## UnifiedPush

An app server pushing to a UnifiedPush endpoint on ntfy can send raw bytes. The body is never trimmed or turned into
an attachment, and binary bodies come back base64 encoded, which `Event.messageData` undoes:

```swift
let sent = try await home.publishUnifiedPush(topic: "upAbC123xyz456", body: encryptedPayload)
let bytes = sent.messageData
```

## Auth and redirects

`.token("tk_...")` sends `Authorization: Bearer`, `.basic(username:password:)` sends Basic auth (use HTTPS).
Extra headers, such as a reverse proxy's access header, go in `headers:`.

The client's own session drops `Authorization`, `Cookie`, `X-Token` and your extra headers when a redirect leads
to another host or port, or from https down to http. An http to https upgrade on the same host keeps them. If you pass your own `URLSession`, give it a `CredentialStrippingRedirectDelegate` to keep
that. Without one, your session also follows redirects on the token and password calls, bodies included.

## Errors

Server errors come back as `NtfyError.server(status:code:message:link:)` with ntfy's own error code, for example
`40301` for a forbidden topic. `isTransient` is true for 408, 429 and 5xx. Topic names and sequence ids are checked
locally (1 to 64 letters, digits, `-`, `_`), so a bad one never leaves the process.

## Notes

- Messages over the server's size limit (4096 bytes by default) are stored as an attachment by the server.
- Tests run against a real ntfy server in CI on Linux, plus a local fake server for redirects and stream handling
  on Linux and macOS.

## License

Apache-2.0
