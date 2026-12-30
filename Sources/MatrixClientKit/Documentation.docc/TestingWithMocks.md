# Testing an application with MatrixClientKitMocks

Write unit tests for code that talks to Matrix, with no homeserver, no network, and without
linking the Rust SDK binary.

## Overview

The `MatrixClientKitMocks` product ships **drivable** doubles of the public protocols: you decide
what a stream emits, when it ends, and what a send returns.

These doubles depend only on `MatrixClientKitCore`, which links no XCFramework: your application's
test suite runs without pulling in the Rust binary, and starts at its usual speed.

### Adding the product to your test target

```swift
.testTarget(
    name: "MyAppTests",
    dependencies: [
        "MyApp",
        .product(name: "MatrixClientKitMocks", package: "MatrixClientKit"),
    ]
)
```

## The doubles

| Double | Stands in for | Driven with |
| --- | --- | --- |
| `MockMatrixClient` | ``MatrixClient`` | `loginResult`, `restoreResult`, `loginAttempts`, `loginDetailsResult`, `oauthFlow`, `oauthRequests`, `oauthLoginError`, `qrCodeLogin` |
| `MockMatrixSession` | ``MatrixSession`` | `profile`, `account`, `emitAuthState(_:)`, `logoutError`, `didLogout`, `reauthenticateResult`, `reauthenticationAttempts`, `oauthReauthenticationFlow` |
| `MockOAuthLoginFlow` | ``OAuthLoginFlow`` | `completeResult`, `completedCallbackURLs`, `cancelCount` |
| `MockQRCodeLogin` | ``QRCodeLogin`` | `emit(_:)`, `startResult`, `submitError`, `submittedCheckCodes`, `didCancel` |
| `MockRoomService` | ``RoomService`` | `emit(_:)`, `finish()`, `handle(for:)` |
| `MockRoomHandle` | ``RoomHandle`` | `emitTypingUsers(_:)`, `finish()`, `typingNotices`, `typingError`, `membershipCalls`, `setError(_:for:)` |
| `MockSyncController` | ``SyncController`` | `emit(_:)`, `finish()`, `startCallCount` |
| `MockTimeline` | ``Timeline`` | `emit(_:)`, `finish()`, `sentMessages`, `sendError`, `paginationError`, `sentAttachments`, `attachmentSendError`, `nextAttachmentUpload`, `nextSendHandle`, `sendHandles`, `markAsReadCalls`, `markAsReadUpToCalls`, `markAsReadError` |
| `MockMediaService` | ``MediaService`` | `contents`, `error`, `maxUploadSizeResult`, `thumbnailRequests` |
| `MockMediaFile` | ``MediaFile`` | built from a `url` |
| `MockAttachmentUpload` | ``AttachmentUpload`` | `waitError`, `cancelCount` |
| `MockSendHandle` | ``SendHandle`` | `cancelResult`, `cancelError`, `retryError`, `cancelCount`, `retryCount` |
| `MockProfileService` | ``ProfileService`` | `profiles`, `error`, `displayNameChanges`, `avatarUploads`, `removeAvatarCount`, `publishedPresences` |
| `MockAccountService` | ``AccountService`` | `managementURLs`, `emitIgnoredUsers(_:)`, `finish()`, `ignoredCalls`, `unignoredCalls`, `deactivations`, `error`, `deactivateError` |
| `MockEncryptionService` | ``EncryptionService`` | `emitVerificationStatus(_:)`, `emitRecoveryState(_:)`, `emitBackupState(_:)`, `finish()`, injected results and errors |
| `MockSessionVerification` | ``SessionVerification`` | `emit(_:)`, `finish()`, `setError(_:for:)`, `calls` |
| `MockNotificationService` | ``NotificationService`` | `registeredPushers`, `unregisteredPushers`, `setSettings(_:for:)`, injected errors |
| `MockNotificationResolver` | ``NotificationContentResolving`` | `setResult(_:roomID:eventID:)`, `defaultResult`, `error`, `requests` |

The stream-bearing doubles expose the **same pair**: an `emit` method pushes a value, `finish()`
ends the stream.

## Driving a stream

An `AsyncStream` does not end by itself: a `for await` loop runs until the source calls
`finish()`. A test that iterates to the end must therefore end the stream itself, or it hangs
instead of failing.

```swift
import Testing
import MatrixClientKitCore
import MatrixClientKitMocks

@Test func theTimelineShowsReceivedMessages() async {
    let timeline = MockTimeline()
    let stream = timeline.items

    timeline.emit([SampleData.message("hello", from: "@alice:matrix.org")])
    timeline.finish()

    var received: [[TimelineItem]] = []
    for await items in stream {
        received.append(items)
    }

    #expect(received.count == 1)
    #expect(received.first?.first?.message?.body == "hello")
}
```

To consume a single value without ending the stream, an explicit iterator saves you from breaking
out of a loop:

```swift
var iterator = timeline.items.makeAsyncIterator()
let first = await iterator.next()
```

> Important: every access to ``Timeline/items`` — like every call to ``RoomService/list(filter:)``
> — opens an independent subscription. Hold the stream in a variable if you want two reads to
> observe the same thing.

## Checking a filter

`MockRoomService` genuinely applies the filter you pass it, so a test asserting "invitations don't
show up in the main list" is checking something real — provided the seeded list contains a room
that is not joined:

```swift
@Test func invitationsStayOutOfTheMainList() async throws {
    let service = MockRoomService(
        rooms: SampleData.roomSummaries(count: 3)
            + [SampleData.roomSummary(id: "!invite:matrix.org", membership: .invited)]
    )

    var iterator = service.list(filter: .joined).makeAsyncIterator()
    let rooms = try #require(await iterator.next())

    #expect(rooms.count == 3)
    #expect(rooms.allSatisfy { $0.membership == .joined })
}
```

`emit(_:)` replaces the list and republishes it, filtered, into every open stream — enough to test
that a view updates when a room arrives.

## Simulating a failure

`MockTimeline.sendError` makes sends fail, and `MockTimeline.paginationError` makes pagination fail,
independently — so "pagination fails while sending still works" is testable. That is how you test
the error path without causing a real network outage:

```swift
@Test func anOfflineSendReachesTheUI() async {
    let timeline = MockTimeline()
    timeline.sendError = .network(.offline)

    await #expect(throws: MatrixError.network(.offline)) {
        try await timeline.send(.text("hi"))
    }
}
```

Without `sendError`, `send(_:)` succeeds and records the content in `sentMessages`, which lets you
check *what* your code sent:

```swift
#expect(timeline.sentMessages == [.text("hi")])
```

## Read receipts, typing, profile and account

`MockTimeline` records the calls to ``Timeline/markAsRead(visibility:)`` in `markAsReadCalls` and
those to ``Timeline/markAsRead(upTo:visibility:)`` in `markAsReadUpToCalls`. Read receipts of other
members sit on the item: `TimelineItem(id:kind:readReceipts:)`, with `SampleData.readReceipt(...)`.
`MockRoomService.handle(for:)` gives, without awaiting, the `MockRoomHandle` that
``RoomService/room(_:)`` returns for the same identifier — always the same one — so that a test can
push typing users into it and read what the code under test sent. Unlike the real handle, it does
not clear a typing list after 30 seconds: push `[]` to simulate that expiry.

```swift
@Test func typingIsReportedToTheRoom() async throws {
    let rooms = MockRoomService()
    let id = RoomID(rawValue: "!room:matrix.org")!
    let model = ComposerModel(rooms: rooms, roomID: id)   // your code

    try await model.textChanged("hel")

    #expect(rooms.handle(for: id).typingNotices == [true])
}
```

`MockProfileService` serves the profiles of `profiles` (built with `SampleData.userProfile(...)`)
and records the edits; `MockAccountService` serves a URL per action from `managementURLs` and
records `ignore`, `unignore` and `deactivate`. `MockMatrixSession` takes both as the `profile:` and
`account:` parameters of its initialiser, with defaults. See <doc:ReadReceiptsTypingAndProfile>.

### When a command fails

The general rule: a mock **command** records the attempt first, then throws the error you
configured, so a test can check both that the code tried the action and how it reacted to the
failure. That is what `markAsRead(visibility:)`, `markAsRead(upTo:visibility:)`, `setTyping(_:)`,
the profile edits, `setPresence(_:)`, `ignore`, `unignore`, `deactivate`, `logout()`,
`reauthenticate(_:)`, the `SendHandle` commands, `submitCheckCode(_:)` and the commands of
`MockSessionVerification` do.

The exceptions, which throw **before** recording anything, are:

- `MockTimeline.send(_:)`, for a message and for an attachment: a failed send leaves
  `sentMessages` and `sentAttachments` as they were;
- `MockNotificationService.registerPusher(_:)` and `unregisterPusher(_:)`;
- `MockNotificationService.setNotificationMode(_:for:)` and `restoreDefaultNotificationMode(for:)`:
  on error, the room's settings are left as they were.

Reads (`profile(of:)`, `managementURL(for:)`, `content(of:)`) record nothing. The `///`
documentation of each double states what it records and when it throws.

### Ending the streams

`finish()` ends the open streams of `MockRoomService` (the room list and the typing streams of its
handles) and of `MockAccountService` (`ignoredUsers`). A subscription opened **after** `finish()`
ends at once without any value, which is also how the real services behave when their subscription
fails: a `for await` loop over it returns, instead of hanging.

## Media

`MockMediaService` serves the bytes you put in `contents`, keyed by ``MediaSource``, and records
the thumbnails asked for. `SampleData.mediaAttachment(...)`, `SampleData.imageMessage(...)` and
`SampleData.imageAttachment()` build the values around them. A message send hands back a
`MockSendHandle`, a media send a `MockAttachmentUpload`; `MockTimeline.sendHandles` decides which
handle `sendHandle(for:)` finds for an item. See <doc:WorkingWithMedia>.

```swift
@Test func aFailedMediaCanBeRetried() async throws {
    let timeline = MockTimeline()
    let item = SampleData.imageMessage(isOwn: true)
    let handle = MockSendHandle()
    timeline.sendHandles = [item.id: handle]

    try await timeline.sendHandle(for: item)?.retry()

    #expect(handle.retryCount == 1)
}
```

## A whole session

`MockMatrixSession` assembles the other three doubles and records the sign-out:

```swift
@Test func signingOutIsPropagated() async throws {
    let session = MockMatrixSession()

    try await session.logout()

    #expect(session.didLogout)
}
```

The inner doubles stay reachable so you can drive them:

```swift
let rooms = MockRoomService()
let sync = MockSyncController()
let session = MockMatrixSession(rooms: rooms, sync: sync)

await session.sync.start()
#expect(sync.startCallCount == 1)

rooms.emit(SampleData.roomSummaries(count: 5))
rooms.timeline.emit([SampleData.message("hello")])
```

## Driving a verification

`MockSessionVerification` runs no state machine: your test sets every state and checks the commands
your code called.

```swift
@Test func approvingSendsTheApproval() async throws {
    let verification = MockSessionVerification()
    let model = VerificationModel(verification: verification)   // your code

    verification.emit(.comparing(.emojis([SASEmoji(symbol: "🐶", description: "Dog", index: 0)])))
    try await model.userConfirmedEmojisMatch()

    #expect(verification.calls == [.approve])
}
```

## Driving a sign-in

`MockMatrixClient` returns the answers you set. `SampleData.loginDetails(...)` and
`SampleData.oauthConfiguration()` build the inputs:

```swift
@Test func anOAuthOnlyServerOffersOAuth() async throws {
    let client = MockMatrixClient()
    client.loginDetailsResult = .success(
        SampleData.loginDetails(supportsPassword: false, supportsOAuth: true, oauthPrompts: [.create])
    )

    let details = try await client.loginDetails()
    #expect(details.supportsOAuth && !details.supportsPassword)

    let flow = try await client.beginOAuthLogin(SampleData.oauthConfiguration())
    _ = try await flow.complete(callbackURL: URL(string: "com.example.app:/callback?code=x")!)
    #expect(client.oauthFlow.completedCallbackURLs.count == 1)
}
```

For a QR-code login, push states with `MockQRCodeLogin.emit(_:)` and let `start()` return
`startResult`. After a soft logout, `MockMatrixSession.emitAuthState(.softLoggedOut)` then
`reauthenticate(_:)` returns `reauthenticateResult`, recording the credentials in
`reauthenticationAttempts`. A success leaves the mock as it is: call
`emitAuthState(.signedOut)` to reproduce the old session ending, as the real one does.

## Restoring at launch

``Matrix/restoreSession(storage:)`` is a static function, so no mock can replace it. Inject it as a
closure instead:

```swift
struct LaunchModel {
    var restoreSession: () async throws -> (any MatrixSession)? = {
        try await Matrix.restoreSession(storage: .appGroup("group.com.example.app"))
    }
}

@Test func aStoredSessionSkipsSignIn() async throws {
    let model = LaunchModel(restoreSession: { MockMatrixSession() })
    // …
}
```

## What the mocks do not replace

A double reproduces the **shape** of the API, not the Rust SDK's behaviour: not encryption, not
real pagination, not send retries. The paths that depend on the server — login, sync, the local
echo of a message you sent — are verified against a real homeserver, in the repository's
integration suite, run by hand before every bump of the upstream SDK.
