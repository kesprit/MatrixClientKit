import MatrixClientKitCore
import MatrixRustSDK
import Synchronization
import Testing

@testable import MatrixClientKitRust

/// Service amont factice : note chaque ensemble posé, et peut retenir le premier appel.
private final class FakeSubscribing: RoomSubscribing {
    private let sets = Mutex<[[String]]>([])
    private let gate: AsyncStream<Void>?
    let calls: AsyncStream<[String]>
    private let continuation: AsyncStream<[String]>.Continuation

    init(holdingFirstCallUntil gate: AsyncStream<Void>? = nil) {
        self.gate = gate
        (calls, continuation) = AsyncStream.makeStream()
    }

    func setRoomSubscriptions(roomIds: [String]) async throws {
        let isFirst = sets.withLock { sets in
            sets.append(roomIds)
            return sets.count == 1
        }
        continuation.yield(roomIds)
        if isFirst, let gate { for await _ in gate {} }
    }
}

@Suite(.timeLimit(.minutes(1))) struct RoomSubscriptionsTests {
    @Test func anObservedRoomIsSubscribedThenUnsubscribed() async {
        let driver = FakeSubscribing()
        let sut = RoomSubscriptions(driver: driver, lifetime: .detached())
        var calls = driver.calls.makeAsyncIterator()

        sut.retain("!a:x")
        #expect(await calls.next() == ["!a:x"])
        sut.release("!a:x")
        #expect(await calls.next() == [])
    }

    /// Deux fenêtres sur la même room : fermer l'une ne doit pas désabonner l'autre.
    @Test func aRoomObservedTwiceStaysSubscribedUntilTheLastObservationEnds() async {
        let driver = FakeSubscribing()
        let sut = RoomSubscriptions(driver: driver, lifetime: .detached())
        var calls = driver.calls.makeAsyncIterator()

        sut.retain("!a:x")
        #expect(await calls.next() == ["!a:x"])
        sut.retain("!a:x")
        sut.release("!a:x")
        sut.retain("!b:x")

        #expect(await calls.next() == ["!a:x", "!b:x"])
    }

    /// Les changements survenus pendant un appel lent se réduisent au dernier ensemble.
    @Test func changesDuringASlowCallCollapseIntoTheLatestSet() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let driver = FakeSubscribing(holdingFirstCallUntil: gate)
        let sut = RoomSubscriptions(driver: driver, lifetime: .detached())
        var calls = driver.calls.makeAsyncIterator()

        sut.retain("!a:x")
        #expect(await calls.next() == ["!a:x"])
        sut.release("!a:x")
        sut.retain("!b:x")
        sut.release("!b:x")
        sut.retain("!c:x")
        open.finish()

        #expect(await calls.next() == ["!c:x"])
    }

    /// L'amont vide les abonnements quand la session de sliding sync expire.
    @Test func resumingTheSyncRestoresTheSubscriptions() async {
        let driver = FakeSubscribing()
        let sut = RoomSubscriptions(driver: driver, lifetime: .detached())
        var calls = driver.calls.makeAsyncIterator()
        let (states, continuation) = AsyncStream<SyncState>.makeStream()
        let watcher = RoomSubscriptions.reapply(sut, on: states)
        sut.retain("!a:x")
        #expect(await calls.next() == ["!a:x"])

        continuation.yield(.offline)
        continuation.yield(.running)

        #expect(await calls.next() == ["!a:x"])
        continuation.finish()
        await watcher.value
    }

    @Test func anUnbalancedReleaseIsIgnored() async {
        let driver = FakeSubscribing()
        let sut = RoomSubscriptions(driver: driver, lifetime: .detached())
        var calls = driver.calls.makeAsyncIterator()

        sut.release("!a:x")
        sut.retain("!a:x")

        #expect(await calls.next() == ["!a:x"])
    }
}

private final class LoggingSubscribing: RoomSubscribing {
    private let witness: DeinitWitness
    init(log: DeinitLog) { witness = DeinitWitness("service", log: log) }
    func setRoomSubscriptions(roomIds: [String]) async throws {}
}

@Test func subscriptionsReleaseTheirServiceBeforeTheClient() {
    let log = DeinitLog()
    var lifetime: ClientLifetime? = ClientLifetime(client: DeinitWitness("client", log: log))
    var sut: RoomSubscriptions? = RoomSubscriptions(driver: LoggingSubscribing(log: log), lifetime: lifetime!)

    lifetime = nil
    sut = nil

    #expect(log.all == ["service", "client"])
    _ = (lifetime, sut)
}
