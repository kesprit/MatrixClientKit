import MatrixClientKitCore
import MatrixRustSDK
import Synchronization

/// Pose des abonnements de rooms auprès du service de liste amont.
///
/// Couture de testabilité : `RoomListService` est une classe FFI qu'un test ne peut pas construire.
protocol RoomSubscribing: Sendable {
    /// Remplace l'ensemble des rooms abonnées par `roomIds`.
    func setRoomSubscriptions(roomIds: [String]) async throws
}

extension RoomListService: RoomSubscribing {}

/// Les rooms dont une timeline est observée, abonnées auprès de la sliding sync.
///
/// Sans abonnement, une room ne reçoit que le dernier événement de chaque réponse
/// (`DEFAULT_LIST_TIMELINE_LIMIT` amont, 1) et aucun accusé de lecture (extension demandée pour les
/// seules rooms abonnées) : après une coupure, sa timeline retombe à un message, et les « lu » ne
/// bougent plus. Abonnée, elle en reçoit 20, avec les accusés.
///
/// Le compte est tenu de façon synchrone, sous verrou : ``retain(_:)`` et ``release(_:)`` sont
/// appelés à l'ouverture et à la terminaison d'un flux, sans ordre garanti entre deux `Task`.
/// L'appel amont, asynchrone, part d'une seule tâche à la fois et pose toujours l'ensemble courant :
/// une rafale de changements se réduit au dernier état, et un appel lent ne peut pas en écraser un
/// plus récent.
final class RoomSubscriptions: Sendable {
    private struct State {
        var counts: [String: Int] = [:]
        var needsApply = false
        var isApplying = false
    }

    private let state = Mutex(State())
    private let lifetime: ClientLifetime
    /// Retient le client interne du SDK : libéré par ``deinit`` à travers ``lifetime``, client
    /// encore vivant (voir ``ClientLifetime``). Écrit seulement par l'initialiseur et par
    /// ``deinit``, d'où `nonisolated(unsafe)`.
    nonisolated(unsafe) private var driver: (any RoomSubscribing)?

    init(driver: any RoomSubscribing, lifetime: ClientLifetime) {
        self.driver = driver
        self.lifetime = lifetime
    }

    deinit {
        lifetime.release(&driver)
    }

    /// Une observation de plus pour cette room ; la première l'abonne.
    func retain(_ roomID: String) {
        change { counts in
            counts[roomID, default: 0] += 1
            return counts[roomID] == 1
        }
    }

    /// Une observation de moins ; la dernière désabonne la room.
    func release(_ roomID: String) {
        change { counts in
            guard let count = counts[roomID] else { return false }
            counts[roomID] = count > 1 ? count - 1 : nil
            return count == 1
        }
    }

    /// Repose l'ensemble courant à chaque passage de la sync à `.running`.
    ///
    /// L'amont vide les abonnements quand la session de sliding sync expire
    /// (`SlidingSync::expire_session`) : sans cela, une room restée ouverte cesserait d'être
    /// abonnée sans que rien ne le signale. Reposer un ensemble inchangé est sans effet amont.
    static func reapply(_ subscriptions: RoomSubscriptions, on states: AsyncStream<SyncState>) -> Task<Void, Never> {
        // Référence faible : une tâche annulée ne libère pas sa closure tout de suite, et ne doit
        // pas prolonger le service (et le `Client` qu'il retient) après la session.
        Task { [weak subscriptions] in
            for await state in states where state == .running {
                guard let subscriptions else { return }
                subscriptions.reapply()
            }
        }
    }

    private func reapply() {
        change { !$0.isEmpty }
    }

    /// - Parameter body: modifie les comptes, et dit si l'ensemble doit être posé en amont.
    private func change(_ body: (inout [String: Int]) -> Bool) {
        let mustStart = state.withLock { state -> Bool in
            guard body(&state.counts) else { return false }
            state.needsApply = true
            if state.isApplying { return false }
            state.isApplying = true
            return true
        }
        guard mustStart else { return }
        Task { await self.applyPending() }
    }

    private func applyPending() async {
        while let roomIDs = nextSet() {
            // Seul un identifiant de room invalide fait échouer l'appel ; ceux-ci viennent de
            // l'amont. La room resterait suivie par la liste : dégradé, mais pas cassé.
            try? await driver?.setRoomSubscriptions(roomIds: roomIDs)
        }
    }

    private func nextSet() -> [String]? {
        state.withLock { state in
            guard state.needsApply else {
                state.isApplying = false
                return nil
            }
            state.needsApply = false
            return state.counts.keys.sorted()
        }
    }
}
