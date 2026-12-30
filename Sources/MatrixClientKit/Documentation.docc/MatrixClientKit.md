# ``MatrixClientKit``

Build a Matrix client in Swift, without touching the Rust SDK's FFI.

## Overview

MatrixClientKit wraps the official Matrix Rust SDK behind a modern Swift API: `async`/`await`,
`AsyncStream`, `Sendable` types and typed errors. Room lists and timelines are exposed as
**snapshots** — you receive the complete, current state and never apply a diff yourself.

See <doc:GettingStarted> for a first end-to-end flow, <doc:Authentication> to sign in against any
homeserver, <doc:WorkingWithMedia> to show and send images, videos, audio and files,
<doc:ReadReceiptsTypingAndProfile> for read receipts, typing, presence, profiles and the account,
<doc:VerificationAndRecovery> to handle device trust, <doc:PushNotifications> to receive push notifications through a notification service
extension, and <doc:TestingWithMocks> to test an application that depends on the package.

## What v0.7 covers

This page can be read on its own — the Swift Package Index renders it without the repository's
README — so the limits of this milestone are restated here.

v0.7 makes syncing resilient and lets the user manage their rooms: the sync resumes by itself after
a lost network or an expired sync session, a room whose timeline is observed receives its recent
messages and read receipts, the room list is complete, and a room can be joined, left and forgotten
(``RoomHandle/join()``, ``RoomHandle/leave()``, ``RoomHandle/forget()``). It builds on v0.6, which
adds read receipts, typing, presence and the user's identity: marking a room as read, publicly
or privately (``Timeline/markAsRead(visibility:)``), who read what (``TimelineItem/readReceipts``),
who is typing (``RoomHandle/typingUsers``), publishing the user's presence, reading and editing
profiles, the sender's avatar of each message, ignoring users, opening the account management of the
authorization server, and deactivating an account that has a password. It builds on v0.5, which
covers media and the send handle, and on v0.4, which covers authentication against any current
homeserver — server discovery from a name, `loginDetails()`, password, email, OAuth and QR-code
login, and signing in again on the same device after a soft logout — persisted sessions
(restorable from storage alone), syncing, the room list, timelines, sending text messages, device
verification by emoji comparison, recovery and key backup, notification of a session ended by the
server, push notifications through a notification service extension, and per-room notification
settings.

End-to-end encryption is **active**: the Rust SDK handles it, with no opt-in. What v0.7 does **not**
expose:

- QR-code verification — the bundled Rust SDK does not expose it;
- verification of other users, and resetting a lost cryptographic identity;
- account-wide notification settings (mentions, invitations, calls, keywords);
- observing the presence of other users — the upstream SDK exposes publishing it only — and
  observing the current user's own profile;
- sending several media as one gallery, and producing thumbnails, blurhashes or waveforms for the
  media you send, and a media cache;
- registering an account with a password, legacy single sign-on, and granting a QR-code login from
  this device.

Because a lost identity cannot be reset yet, set up recovery early: a user who never does and then
loses or signs out of their last device cannot verify any device of that account again.

Two behaviours to know before depending on this version:

- ``RoomService/list(filter:)`` and ``Timeline/items`` are `AsyncStream`s, so they have no error
  channel: a subscription that fails ends the stream **with no values at all**. A consumer that
  received no snapshot should read that as a failure, not as an empty account.
- ``MatrixError``'s top-level cases are frozen for the lifetime of a major version: any error the
  upstream SDK newly lets us distinguish is reported through
  ``MatrixError/unexpected(message:details:)`` until the next major.

## Topics

### Getting started

- <doc:GettingStarted>
- <doc:Authentication>
- <doc:WorkingWithMedia>
- <doc:ReadReceiptsTypingAndProfile>
- <doc:VerificationAndRecovery>
- <doc:PushNotifications>
- <doc:TestingWithMocks>

### Entry point

- ``Matrix``
- ``MatrixClient``
- ``Credentials``
- ``LoginDetails``
- ``MatrixSession``
- ``AuthState``

### Signing in with OAuth and QR codes

- ``OAuthConfiguration``
- ``OAuthPrompt``
- ``OAuthLoginFlow``
- ``QRCodeLogin``
- ``QRCodeLoginState``
- ``QRCodeLoginFailure``

### Rooms and messages

- ``RoomService``
- ``RoomFilter``
- ``RoomHandle``
- ``RoomSummary``
- ``Membership``
- ``Timeline``
- ``TimelineItem``
- ``Message``
- ``ReadReceipt``
- ``ReadReceiptVisibility``
- ``SendState``
- ``MessageContent``

### Media

- ``MediaService``
- ``MediaFile``
- ``MediaSource``
- ``MediaAttachment``
- ``MediaDimensions``
- ``Attachment``
- ``AttachmentUpload``
- ``SendHandle``
- ``UploadProgress``

### Profile and account

- ``ProfileService``
- ``UserProfile``
- ``Presence``
- ``AccountService``
- ``AccountManagementAction``

### Syncing

- ``SyncController``
- ``SyncState``

### Encryption

- ``EncryptionService``
- ``VerificationStatus``
- ``RecoveryState``
- ``BackupState``
- ``RecoveryProgress``
- ``RecoveryKey``
- ``SessionVerification``
- ``SessionVerificationState``
- ``VerificationRequest``
- ``SASData``
- ``SASEmoji``

### Push notifications

- ``NotificationService``
- ``PusherConfiguration``
- ``RoomNotificationMode``
- ``RoomNotificationSettings``
- ``MatrixNotificationResolver``
- ``NotificationContentResolving``
- ``MatrixPushPayload``
- ``MatrixNotification``
- ``NotificationResult``

### Storage

- ``MatrixStorage``

### Identifiers

- ``UserID``
- ``RoomID``
- ``EventID``
- ``DeviceID``

### Errors

- ``MatrixError``
