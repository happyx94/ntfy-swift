# Getting started

Send a notification, then read it back as a stream or from the server's cache.

## Overview

### Add the package

```swift
.package(url: "https://github.com/happyx94/ntfy-swift.git", from: "0.4.0"),
```

Then add `.product(name: "Ntfy", package: "ntfy-swift")` to your target.

### Connect

``NtfyClient/init(baseURL:auth:headers:session:)`` with no arguments talks to https://ntfy.sh. For your own server,
pass its URL and, if it needs one, a token or a user and password:

```swift
let ntfy = try NtfyClient(baseURL: URL(string: "https://ntfy.example.com")!, auth: .token("tk_example"))
```

Extra headers, such as a reverse proxy's access header, go in `headers:`. Use HTTPS with
``NtfyClient/Auth/basic(username:password:)``.

### Publish

A plain text message needs only a topic:

```swift
try await ntfy.publish(topic: "backups", "Nightly backup finished")
```

Every other publish option is a property on ``Message``:

```swift
var message = Message(topic: "backups", message: "Nightly backup failed", title: "Backup", priority: .high)
message.tags = ["warning", "floppy_disk"]
message.click = URL(string: "https://nas.example.com/logs")
message.actions = [
    .view(label: "Logs", url: URL(string: "https://nas.example.com/logs")!),
    .http(label: "Retry", url: URL(string: "https://nas.example.com/api/retry")!, method: "POST", clear: true),
]
let sent = try await ntfy.publish(message)
print(sent.id)
```

Attach a file with ``NtfyClient/publish(_:attachment:filename:)``:

```swift
try await ntfy.publish(Message(topic: "cameras", message: "Motion at the door"), attachment: jpeg, filename: "door.jpg")
```

For a file on disk, ``NtfyClient/publish(_:attachmentFile:filename:)`` streams it instead of loading it into memory:

```swift
try await ntfy.publish(Message(topic: "cameras", message: "Clip from the door"), attachmentFile: clipURL)
```

Reuse a sequence id to update a notification in place, then clear or delete it:

```swift
try await ntfy.publish(Message(topic: "jobs", message: "Export 10%", sequenceID: "export-42"))
try await ntfy.publish(Message(topic: "jobs", message: "Export done", sequenceID: "export-42"))
try await ntfy.clear(topic: "jobs", sequenceID: "export-42")
```

### Forward a webhook

``NtfyClient/publish(_:template:json:)-9upeh`` sends a JSON payload and lets the server render the title, message and
priority with a ``Template``: a built-in one such as ``Template/github``, a file on your server, or inline Go
templates.

```swift
try await ntfy.publish(Message(topic: "repo-events"), template: .github, json: webhookBody)
```

### Subscribe

``NtfyClient/subscribe(topics:since:filter:options:)`` returns an `AsyncThrowingStream`. When the connection drops it
reconnects from the last message it saw and skips ones it already gave you. Bad credentials or a forbidden topic end
the stream with an error instead of retrying.

```swift
for try await event in ntfy.subscribe(topics: ["backups", "cameras"]) where event.isMessage {
    print(event.topic, event.title ?? "", event.message ?? "")
}
```

Break out of the loop or cancel the task to stop. For a reader that can fall behind, cap the buffer with
``SubscribeOptions``:

```swift
let stream = ntfy.subscribe(topics: ["cameras"], options: SubscribeOptions(buffering: .newest(100)))
```

### Poll

To read what the server has cached and return:

```swift
let lastHour = try await ntfy.poll(topics: ["backups"], since: .duration(3600))
let urgent = try await ntfy.poll(topics: ["backups"], filter: Filter(priorities: [.high, .max]))
```

``Event`` is `Codable` in ntfy's own JSON format, so you can store events and decode them later.

### Handle errors

Server errors throw ``NtfyError/server(status:code:message:link:)`` with ntfy's error code, for example `40301` for a
forbidden topic. ``NtfyError/isTransient`` is true for 408, 429 and 5xx answers.

```swift
do {
    try await ntfy.publish(topic: "backups", "hello")
} catch let error as NtfyError where error.isTransient {
    // try again later
}
```
