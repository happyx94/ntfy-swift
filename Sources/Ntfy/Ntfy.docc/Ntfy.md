# ``Ntfy``

Publish notifications and subscribe to topics on ntfy.sh or your own ntfy server.

## Overview

Ntfy is a small client for [ntfy](https://ntfy.sh). It sends messages with every publish option ntfy supports,
reads topics as an async stream that reconnects on its own, and polls the server's cache. It has no dependencies,
builds in Swift 6 language mode and runs on Apple platforms and Linux.

```swift
import Ntfy

let ntfy = try NtfyClient()  // https://ntfy.sh
try await ntfy.publish(topic: "my-alerts", "Backup finished")
```

This is an unofficial library and isn't affiliated with the ntfy project.

## Topics

### Essentials

- <doc:GettingStarted>
- ``NtfyClient``
- ``NtfyClient/Auth``

### Publishing

- ``Message``
- ``Priority``
- ``Action``
- ``Template``
- ``NtfyClient/PublishMode``

### Reading

- ``Event``
- ``EventType``
- ``Attachment``
- ``Since``
- ``Filter``
- ``SubscribeOptions``
- ``PollResult``

### Account and tokens

- ``Account``
- ``AccessToken``
- ``AccountSettings``
- ``SyncedSubscription``
- ``ServerConfig``

### Server status

- ``ServerHealth``
- ``ServerReadiness``
- ``ServerStats``
- ``ServerVersion``

### Errors and redirects

- ``NtfyError``
- ``CredentialStrippingRedirectDelegate``
