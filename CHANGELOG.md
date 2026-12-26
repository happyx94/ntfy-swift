# Changelog

## 0.1.0

First release.

- `NtfyClient.publish`: JSON or header mode, every publish parameter (title, priority, tags, click, icon, actions, attach URL, Markdown, delay, e-mail, call, sequence id, cache and Firebase opt-out).
- File uploads as attachments.
- `clear` and `delete` for notification sequences.
- `poll` with `since`, scheduled messages and server-side filters.
- `subscribe`: JSON stream as an `AsyncThrowingStream`, reconnects with `since` and skips duplicates.
- Token and Basic auth. Credentials and extra headers are dropped on cross-origin redirects.
