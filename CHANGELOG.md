# Changelog

## Unreleased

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
