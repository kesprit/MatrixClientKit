# MatrixClientKit

A Swift package for building [Matrix](https://matrix.org) clients on iOS and macOS, built on the
official [Matrix Rust SDK](https://github.com/matrix-org/matrix-rust-sdk).

```swift
let storage = MatrixStorage.appGroup("group.com.example.app")
let session: any MatrixSession

if let restored = try await Matrix.restoreSession(storage: storage) {
    session = restored
} else {
    let client = Matrix.client(homeserver: URL(string: "https://matrix.org")!, storage: storage)
    // Or, from what a user typed (`matrix.org`, a URL, a user ID): discovery included.
    // let client = try await Matrix.client(server: "matrix.org", storage: storage)
    session = try await client.login(.password(username: "alice", password: "…", deviceName: "iPhone"))
}
await session.sync.start()

for await rooms in session.rooms.list(filter: .joined) {
    self.rooms = rooms          // the complete, current list — no diffs to apply
}
```

## What the package gives you

- **Async streams.** The Rust SDK's listener subscriptions become `AsyncStream`s whose lifetime is
  managed for you: leaving a loop cancels the upstream subscription (as long as you don't hold the
  stream in a property).
- **Snapshots, not diffs.** Room lists and timelines arrive as the complete, current state. There
  is no diff machinery for you to write.
- **Typed errors.** `MatrixError`, with `isRetryable` and `retryAfter`.
- **Retry decisions made for you.** Rely on `MatrixError.isRetryable` rather than writing your own
  mapping: it is what keeps you from offering "try again" after a TLS failure or an exceeded quota.
- **Storage ready for extensions.** App Group, Keychain and file protection configured so that a
  notification service extension works while the device is locked.
- **Testable.** The whole public API is protocol-based, and the `MatrixClientKitMocks` product
  ships drivable doubles that link none of the Rust SDK binary.

## Scope

v0.7 makes syncing resilient and lets the user manage their rooms: the sync resumes by itself after
a lost network or an expired sync session, a room whose timeline is observed receives its recent
messages and read receipts, the room list is no longer limited to 50 rooms, and a room can be
joined, left and forgotten (`RoomHandle.join()`, `leave()`, `forget()`). It builds on v0.6, which
adds read receipts, typing, presence and the user's identity: marking a room as read, publicly
or privately (`Timeline.markAsRead(visibility:)`), who read what (`TimelineItem.readReceipts`), who
is typing (`RoomHandle.typingUsers`, `setTyping(_:)`), publishing the user's presence, reading and
editing profiles, the sender's avatar of each message (`Message.senderAvatar`), ignoring users,
opening the account management of the authorization server (`AccountService.managementURL(for:)`),
and deactivating an account that has a password. The package sends none of this by itself: the
application decides when. It builds on v0.5, which adds media and the send handle: received images,
videos, audio, voice messages and files
(`MediaService`: content, thumbnails, temporary files, the homeserver's upload limit), sending
attachments with upload progress (`Timeline.send(_: Attachment)`), and cancelling or retrying a send
from its local echo (`Timeline.sendHandle(for:)`). Thumbnails, blurhashes and waveforms of the media
you send are produced by your application, and the package keeps no media cache. It also builds on
v0.4, which covers authentication: server discovery from a name, a URL or a user ID,
`MatrixClient.loginDetails()` to learn which methods a server accepts, password and email sign-in,
OAuth (including account creation where the server offers it), QR-code login in both directions —
on homeservers that delegate to an OAuth server and support MSC4108 —, and signing in again on the
same device after a soft logout. These flows were verified against Synapse and Matrix
Authentication Service; discovery through a real server's `.well-known` was not exercised for this
release. It also covers persisted
sessions, syncing, the room list, timelines, sending text messages, device verification, recovery
and key backup, push notifications through a notification service extension, and per-room
notification settings.

End-to-end encryption is **active** — the Rust SDK handles it, with no opt-in on your part. An
application can verify a new device by comparing emojis with another of the user's devices, set up
recovery, restore keys with the recovery key, and learn that the server ended the session. What
v0.7 does **not** expose:

- QR-code verification — the bundled Rust SDK does not expose it;
- verifying other users, and resetting a lost cryptographic identity;
- account-wide notification settings (mentions, invitations, calls, keywords);
- observing the presence of other users — the upstream SDK exposes publishing it only — and
  observing the current user's own profile;
- sending several media as one gallery;
- registering an account with a password, legacy single sign-on (reported by `loginDetails()`, not
  supported), and granting a QR-code login from this device.

Because a lost identity cannot be reset yet, set up recovery early: a user who never does and then
loses or signs out of their last device cannot verify any device of that account again — identity
reset is still not part of v0.7.

| Version | Contents |
| --- | --- |
| 0.1 | Foundation: auth, session, sync, rooms, timeline, sending text |
| 0.2 | Device verification (emoji), recovery and key backup, server sign-out, restore from storage |
| 0.3 | Push notifications, service extension, cross-process lock, per-room notification settings |
| 0.4 | Authentication: server discovery, `loginDetails()`, OAuth, email, QR-code login, same-device sign-in after soft logout |
| 0.5 | Media: received images, videos, audio and files, attachment upload with progress, send handle (cancel, retry) |
| 0.6 | Read receipts, typing, presence (publishing only — the SDK does not expose observing it), profile and account |
| 0.7 | Resilient sync, subscription of observed rooms, whole room list, joining, leaving and forgetting a room |
| Later | Galleries (several media in one message), verifying other users, identity reset, QR-code verification once the SDK exposes it |
| 1.0 | API freeze |

## Installation

```swift
.package(url: "https://github.com/kesprit/MatrixClientKit", from: "0.7.1")
```

Products whose name starts with an underscore (`_MatrixClientKitRust`) are internal: they carry no SemVer guarantee and must not be used.

### macOS: sign your executable

On macOS, the package keeps the session in the data protection keychain, which requires an executable **signed** with the `keychain-access-groups` entitlement (or an application identifier). An unsigned executable — a command-line tool, `swift test` — cannot save a session: writing it throws `MatrixError.storage(.keychainFailure(status: -34018))`. iOS is not affected: applications are always signed. A session saved by an earlier version in the legacy macOS keychain is migrated on the first read, by the application. If adding it to the data protection keychain fails — for example with -34018 — the old session stays intact, the read throws, and the next read tries again.

## Compatibility

| MatrixClientKit | Bundled Matrix Rust SDK | iOS | macOS | Swift |
| --- | --- | --- | --- | --- |
| 0.7.x | 26.09.07 | 18+ | 15+ | 6.2+ |
| 0.6.x | 26.09.07 | 18+ | 15+ | 6.2+ |
| 0.5.x | 26.09.07 | 18+ | 15+ | 6.2+ |
| 0.4.x | 26.09.07 | 18+ | 15+ | 6.2+ |
| 0.3.x | 26.09.07 | 18+ | 15+ | 6.2+ |
| 0.2.x | 26.09.07 | 18+ | 15+ | 6.2+ |
| 0.1.x | 26.09.07 | 18+ | 15+ | 6.2+ |

## Errors: the evolution rule

Every error this package throws is a `MatrixError`, a public enum. In a SwiftPM package a public
enum is exhaustive for consumers, so **adding a case would break your application's build** — which
would force a major version on every upstream SDK release.

The rule, for the lifetime of a major version:

> `MatrixError`'s top-level cases are **frozen**. Any error the upstream SDK newly lets us
> distinguish is reported through `.unexpected(message:details:)` until the next major version.

In practice: your `switch` over `MatrixError` stays exhaustive without a `default` from one minor
version to the next, but a condition handled today by `.unexpected` may stay there for a long time
— so don't write business logic that depends on the text inside `.unexpected`. The nested enums
(`MatrixError.Authentication`, `.Network`, …) follow the same rule.

## A note on the API

`MatrixClientKit` never exposes or returns a Rust SDK type in a public signature.

That said, SwiftPM cannot hide a transitive module: `MatrixRustSDK` remains technically importable
from your application, which depends on `matrix-rust-components-swift` transitively. You never need
to import it, and this package's API never forces you to — but the claim is about MatrixClientKit's
signatures, not about the module being invisible.

## Documentation

The reference documentation (DocC) is generated from
`Sources/MatrixClientKit/Documentation.docc`. See also [`CONTRIBUTING.md`](CONTRIBUTING.md) to
contribute and [`CHANGELOG.md`](CHANGELOG.md) for the version history.

## Licence

Apache-2.0. This project bundles the Matrix Rust SDK, also under Apache-2.0. See
[`NOTICE`](NOTICE).
