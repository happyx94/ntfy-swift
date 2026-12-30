# ``Ntfy/NtfyClient``

## Topics

### Creating a client

- ``init(baseURL:auth:headers:session:)``
- ``Auth``
- ``baseURL``
- ``auth``
- ``headers``
- ``session``

### Publishing

- ``publish(topic:_:)``
- ``publish(_:mode:)``
- ``publish(_:attachment:filename:)``
- ``publish(_:attachmentFile:filename:)``
- ``publish(_:template:json:)-9upeh``
- ``publish(_:template:json:)-41us6``
- ``publish(_:template:payload:encoder:)``
- ``publishUnifiedPush(topic:body:)``
- ``PublishMode``
- ``clear(topic:sequenceID:)``
- ``delete(topic:sequenceID:)``

### Reading

- ``subscribe(topics:since:filter:options:)``
- ``subscribe(topic:since:)``
- ``poll(topics:since:scheduled:filter:)``
- ``pollResult(topics:since:scheduled:filter:)``
- ``poll(topic:since:)``

### Account and tokens

- ``account()``
- ``createAccessToken(label:expires:)``
- ``updateAccessToken(_:label:expires:)``
- ``deleteAccessToken(_:)``
- ``changePassword(current:new:)``
- ``updateSettings(_:)``
- ``serverConfig()``

### Signing up and synced subscriptions

- ``signUp(username:password:email:acceptTerms:)``
- ``deleteAccount(password:)``
- ``acceptTerms()``
- ``addSyncedSubscription(topic:baseURL:displayName:)``
- ``renameSyncedSubscription(topic:baseURL:displayName:)``
- ``removeSyncedSubscription(topic:baseURL:)``

### Reserved topics

- ``reserveTopic(_:everyone:)``
- ``removeReservation(_:deleteMessages:)``

### Server status

- ``health()``
- ``readiness()``
- ``stats()``
- ``serverVersion()``
