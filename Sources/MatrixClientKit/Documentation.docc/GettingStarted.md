# Getting started

Sign in, sync, show rooms and send a message.

## Create a client

```swift
import MatrixClientKit

let client = Matrix.client(
    homeserver: URL(string: "https://matrix.org")!,
    storage: .appGroup("group.com.example.app")
)
```

To start from what a user typed — `matrix.org`, a URL or a user ID — and let the package find the
homeserver, use ``Matrix/client(server:storage:)`` (async, throwing). <doc:Authentication> covers
discovery, OAuth, email and QR-code login.

Use ``MatrixStorage/appGroup(_:keychainAccessGroup:accessibility:)`` as soon as an extension needs
to reach the same session. Otherwise ``MatrixStorage/local(directory:accessibility:)`` is enough.

### Signing on macOS

On macOS, the package keeps the session in the data protection keychain, which requires an executable **signed** with the `keychain-access-groups` entitlement (or an application identifier). An unsigned executable — a command-line tool, `swift test` — cannot save a session: writing it throws ``MatrixError/storage(_:)`` with `keychainFailure(status: -34018)`. iOS is not affected: applications are always signed. A session saved by an earlier version in the legacy macOS keychain is migrated on the first read, by the application. If adding it to the data protection keychain fails — for example with -34018 — the old session stays intact, the read throws, and the next read tries again.

## Open a session

At launch, restore the stored session from storage alone — its homeserver address is stored with
it — and sign in only when there is none:

```swift
let storage = MatrixStorage.appGroup("group.com.example.app")
let session: any MatrixSession

if let restored = try await Matrix.restoreSession(storage: storage) {
    session = restored
} else {
    let client = Matrix.client(homeserver: URL(string: "https://matrix.org")!, storage: storage)
    session = try await client.login(
        .password(username: "alice", password: "…", deviceName: "iPhone")
    )
}
```

``Matrix/restoreSession(storage:)`` returns `nil` when no session is stored — that is not an error.
A password is only one way to sign in: many homeservers require OAuth, and
``MatrixClient/loginDetails()`` tells you which to offer — see <doc:Authentication>.
Once signed in, see <doc:VerificationAndRecovery>: a new device should be verified before it can
read encrypted history.

## Sync and observe rooms

```swift
await session.sync.start()

for await rooms in session.rooms.list(filter: .joined) {
    // `rooms` is the complete, current list: assign it directly.
    self.rooms = rooms
}
```

The list starts empty and fills in once sync produces its first response, so an empty first
snapshot is normal rather than a sign that the account has no rooms.

## Join, leave and forget a room

Invitations are the rooms of ``RoomFilter/invited``. Accept one with ``RoomHandle/join()``, decline
it with ``RoomHandle/leave()``:

```swift
let room = try await session.rooms.room(roomID)
try await room.leave()
try await room.forget()     // erases its local history, and removes it from the direct chats
```

This is also how a user gets rid of a direct chat whose other member left or was deactivated: the
homeserver keeps such a room joined until the user leaves it. ``RoomSummary/joinedMemberCount`` is
then 1 and ``RoomSummary/invitedMemberCount`` 0.

## Read and send messages

```swift
let roomID = RoomID(rawValue: "!room:matrix.org")!
let room = try await session.rooms.room(roomID)
let timeline = try await room.timeline()

Task {
    for await items in timeline.items {
        self.messages = items
    }
}

try await timeline.paginateBackwards(count: 20)
try await timeline.send(.text("hello"))
```

The local echo of the message you sent shows up in `timeline.items` on its own. For images, files
and the other media, and for cancelling or retrying a send, see <doc:WorkingWithMedia>. For
marking the room as read, showing who read what and who is typing, see
<doc:ReadReceiptsTypingAndProfile>.

Note that ``RoomService/room(_:)`` resolves against the synced room list, not against the server:
right after signing in, wait for the room to appear in ``RoomService/list(filter:)`` before asking
for it.

## Handle errors

```swift
do {
    try await timeline.send(.text("hello"))
} catch let error as MatrixError {
    if error.isRetryable {
        // retry, possibly after error.retryAfter
    }
}
```
