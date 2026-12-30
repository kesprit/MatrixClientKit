import Foundation
import MatrixRustSDK
import MatrixClientKitCore

/// Implémentation de ``MatrixSession`` adossée au SDK Rust.
public final class RustMatrixSession: MatrixClientKitCore.MatrixSession {
    public let userID: UserID
    public let deviceID: DeviceID
    public var rooms: any RoomService { live.rooms }
    public var sync: any SyncController { live.sync }
    public var encryption: any EncryptionService { live.encryption }
    public var notifications: any NotificationService { live.notifications }
    public var media: any MediaService { live.media }
    public var profile: any ProfileService { live.profile }
    public var account: any AccountService { live.account }

    /// Le store local de la session, et l'adresse du serveur qui l'a émise.
    let segment: StoreSegment
    let homeserverURL: URL

    /// Libéré en **dernier**, par ``deinit`` : voir ``Dependents``.
    private let client: Client
    /// Tenu pour toute la vie de la session : sans lui, le ramassage d'une connexion ultérieure
    /// dans ce processus emporterait ce store dès que la session persistée en désigne un autre
    /// (spec 0.4, §5.4).
    private let lease: StoreLease
    /// Retenu pour la durée de la session : il porte le `SessionDelegate` dont le SDK se sert à
    /// chaque rafraîchissement de jeton.
    private let restorer: SessionRestorer

    /// Tout ce que la session retient et qui retient, côté Rust, le client interne du SDK
    /// (`Arc<ClientInner>`) : services FFI, cycle de vie (sa closure d'arrêt vise le
    /// `SyncService`), delegate et son handle, tâche de surveillance.
    ///
    /// Pourquoi un conteneur à part : le dernier `Arc<ClientInner>` doit tomber dans le runtime
    /// Tokio, sans quoi la fermeture des connexions SQLite (`deadpool`) panique — « there is no
    /// reactor running » — dans un destructeur, et le processus s'arrête (abort). Le `Drop` du
    /// `Client` FFI entre dans ce runtime ; celui d'un `SyncService` ou d'un `RoomListService`,
    /// libéré sur un fil Swift, non. Il faut donc que le `Client` parte en dernier. L'ordre de
    /// destruction des propriétés stockées ne se pilote pas ; ``deinit`` libère donc ce conteneur
    /// explicitement, client encore vivant. Constaté contre Synapse : `logout()` puis libération
    /// de la session.
    private struct Dependents: Sendable {
        let rooms: any RoomService
        let sync: any SyncController
        let encryption: any EncryptionService
        let notifications: any NotificationService
        let media: any MediaService
        let profile: any ProfileService
        let account: any AccountService
        let lifecycle: SessionLifecycle
        /// Retenus pour la durée de la session : un delegate libéré ne signalerait plus aucune
        /// déconnexion serveur, et l'annulation du handle désabonnerait le delegate.
        let authDelegate: AuthDelegate
        let authDelegateHandle: TaskHandle?
        /// Obtient le contrôleur de vérification dès que l'amont le permet (voir
        /// ``watchForVerificationController(verification:encryption:)``).
        let controllerWatcher: Task<Void, Never>
        /// Repose les abonnements de rooms à chaque reprise de la sync (voir ``RoomSubscriptions``).
        let subscriptionWatcher: Task<Void, Never>
    }

    /// Écrit seulement par l'initialiseur et par ``deinit``, qui ont tous deux un accès exclusif :
    /// aucune lecture concurrente n'est possible, d'où `nonisolated(unsafe)`.
    nonisolated(unsafe) private var dependents: Dependents?

    private var live: Dependents {
        guard let dependents else {
            // Inatteignable : `dependents` n'est vidé que par `deinit`.
            preconditionFailure("RustMatrixSession used after deinitialization")
        }
        return dependents
    }

    private var lifecycle: SessionLifecycle { live.lifecycle }

    /// Couture de test : le client amont, pour jouer l'« appareil qui accorde » dans la suite
    /// d'intégration de la connexion par QR. Portée `package`, jamais publique.
    package var underlyingClient: Client { client }

    /// Nombre d'événements récents demandés pour chaque room de la liste, à chaque réponse de sync.
    ///
    /// L'amont en demande 1 (`DEFAULT_LIST_TIMELINE_LIMIT`). Dès que deux événements ont été manqués,
    /// la réponse est alors tronquée (`limited`), et le cache décharge tout ce qui précède : il ne
    /// reste que le dernier événement. S'il ne s'affiche pas seul (une réaction, une modification),
    /// la timeline s'ouvre vide et le reste tant que `/messages` n'a pas répondu, même quand les
    /// messages sont sur le disque. Constaté contre Synapse 1.141 le 2026-12-30. 20 : la même valeur
    /// que pour une room abonnée (voir ``RoomSubscriptions``).
    private static let roomListTimelineLimit: UInt32 = 20

    private init(
        userID: UserID,
        deviceID: DeviceID,
        rooms: any RoomService,
        sync: any SyncController,
        encryption: any EncryptionService,
        notifications: any NotificationService,
        media: any MediaService,
        profile: any ProfileService,
        account: any AccountService,
        segment: StoreSegment,
        homeserverURL: URL,
        client: Client,
        lease: StoreLease,
        restorer: SessionRestorer,
        lifecycle: SessionLifecycle,
        authDelegate: AuthDelegate,
        authDelegateHandle: TaskHandle?,
        controllerWatcher: Task<Void, Never>,
        subscriptionWatcher: Task<Void, Never>
    ) {
        self.userID = userID
        self.deviceID = deviceID
        self.segment = segment
        self.homeserverURL = homeserverURL
        self.client = client
        self.lease = lease
        self.restorer = restorer
        self.dependents = Dependents(
            rooms: rooms,
            sync: sync,
            encryption: encryption,
            notifications: notifications,
            media: media,
            profile: profile,
            account: account,
            lifecycle: lifecycle,
            authDelegate: authDelegate,
            authDelegateHandle: authDelegateHandle,
            controllerWatcher: controllerWatcher,
            subscriptionWatcher: subscriptionWatcher
        )
    }

    deinit {
        // Les dépendants d'abord, le client ensuite : voir ``Dependents``.
        withExtendedLifetime(client) {
            dependents?.controllerWatcher.cancel()
            dependents?.subscriptionWatcher.cancel()
            dependents?.authDelegateHandle?.cancel()
            dependents = nil
        }
    }

    public var authState: AsyncStream<AuthState> {
        lifecycle.authState
    }

    static func make(
        client: Client,
        restorer: SessionRestorer,
        localStore: LocalStore,
        lease: StoreLease
    ) async throws -> RustMatrixSession {
        do {
            let persistence = restorer.persistence
            let session = try client.session()
            let data = try SessionMapper.sessionData(from: session, storeID: localStore.segment.storeID)
            // Sans cela l'amont ne renseigne jamais `notSentYet(progress:)`.
            client.enableSendQueueUploadProgress(enable: true)
            // Une seule pour toute la session : chaque service, handle de room ou timeline la
            // retient, et le `Client` FFI survit ainsi à ceux que l'application garde après la
            // session (voir ``ClientLifetime``).
            let clientLifetime = ClientLifetime(client: client)
            // Mode hors ligne : sans lui, la première erreur (réseau coupé, session de sliding sync
            // expirée) arrête la sync jusqu'au prochain `start()`. Avec lui, l'amont attend que le
            // serveur réponde puis repart. Un jeton refusé, lui, ne guérit pas en réessayant :
            // ``AuthDelegate`` arrête alors la sync.
            let syncService = try await client.syncService()
                .withOfflineMode()
                .withRoomListTimelineLimit(limit: Self.roomListTimelineLimit)
                .finish()
            let sync = RustSyncController(service: syncService, lifetime: clientLifetime)
            let rooms = RustRoomService(roomListService: syncService.roomListService(), lifetime: clientLifetime)

            let verification = RustSessionVerification(
                ownUserID: data.userID,
                loadController: { try await client.getSessionVerificationController() }
            )
            let encryption = RustEncryptionService(
                encryption: client.encryption(),
                sessionVerification: verification,
                lifetime: clientLifetime
            )

            let notifications = RustNotificationService(
                pushers: client,
                settings: await client.getNotificationSettings(),
                roomFacts: { roomID in
                    guard let room = try client.getRoom(roomId: roomID) else { return nil }
                    // Même définition qu'Element X (Task 1, constat 4) : l'amont en déduit le
                    // réglage par défaut d'un salon.
                    return RoomFacts(isEncrypted: await room.isEncrypted(), isOneToOne: room.activeMembersCount() == 2)
                },
                lifetime: clientLifetime
            )

            // Référence faible : le cycle de vie peut survivre à la session (closure d'un flux OAuth
            // de reconnexion). La session libérée, plus rien n'est à arrêter. La closure vise le
            // contrôleur Swift, jamais le `SyncService` FFI : la référence forte temporaire tenue
            // pendant l'`await` ferait sinon du `SyncService` le dernier détenteur du client
            // interne, libéré hors du runtime Tokio. Le contrôleur, lui, libère son service à
            // travers sa ``ClientLifetime``, client encore vivant.
            let lifecycle = SessionLifecycle(
                stopSync: { [weak sync] in await sync?.stop() },
                erase: {
                    try eraseLocalData(
                        persistence: persistence, localStore: localStore, userID: data.userID, deviceID: data.deviceID)
                }
            )
            let authDelegate = AuthDelegate(lifecycle: lifecycle)
            let authDelegateHandle = try client.setDelegate(delegate: authDelegate)

            return RustMatrixSession(
                userID: data.userID,
                deviceID: data.deviceID,
                rooms: rooms,
                sync: sync,
                encryption: encryption,
                notifications: notifications,
                media: RustMediaService(driver: ClientMediaDriver(client: client), lifetime: clientLifetime),
                profile: RustProfileService(driver: client, lifetime: clientLifetime),
                account: RustAccountService(
                    driver: ClientAccountDriver(client: client),
                    lifetime: clientLifetime,
                    userID: data.userID,
                    usesOAuth: data.oauthData != nil,
                    lifecycle: lifecycle
                ),
                segment: localStore.segment,
                homeserverURL: data.homeserverURL,
                client: client,
                lease: lease,
                restorer: restorer,
                lifecycle: lifecycle,
                authDelegate: authDelegate,
                authDelegateHandle: authDelegateHandle,
                controllerWatcher: watchForVerificationController(verification: verification, encryption: encryption),
                subscriptionWatcher: RoomSubscriptions.reapply(rooms.subscriptions, on: sync.state)
            )
        } catch {
            throw ErrorMapper.map(error)
        }
    }

    /// Ferme la session côté serveur et efface toutes les données locales : session persistée,
    /// store SQLite (historique **et** store crypto) et clé de chiffrement associée.
    ///
    /// - Important: `Client.logout()` amont ne fait que la déconnexion côté serveur ; il ne
    ///   supprime rien en local. Sans l'effacement orchestré par ``SessionLifecycle``, l'identité
    ///   d'appareil et les clés de room Megolm resteraient sur disque après une déconnexion.
    public func logout() async throws {
        let client = client
        try await lifecycle.logout {
            try await client.logout()
        }
    }

    // Se reconnecte sur le même appareil après un soft logout (spec 0.4, §4.6, §5.5).
    //
    // L'amont pose une session une seule fois par client : la reconnexion construit un client
    // neuf sur le même store, avec le même appareil, et rend une nouvelle session. La
    // réservation passe avant l'arrêt de la sync : une seconde reconnexion concurrente, ou une
    // terminaison déjà revendiquée, est refusée sans rien toucher. En cas d'échec, la réservation
    // est rendue et la session reste en `.softLoggedOut`, intacte.
    public func reauthenticate(_ credentials: Credentials) async throws -> any MatrixClientKitCore.MatrixSession {
        let attempt = try await beginReauthenticationAttempt()
        do {
            try await attempt.authenticate(credentials, deviceID: deviceID, expecting: userID)
            let session = try await attempt.succeed(expecting: userID)
            lifecycle.markReplaced()
            return session
        } catch {
            attempt.fail()
            lifecycle.releaseReauthentication()
            throw ErrorMapper.mapAuthentication(error)
        }
    }

    // Variante OAuth de ``reauthenticate(_:)`` : la réservation est tenue pendant toute la vie du
    // flux, et rendue ou consommée à son issue.
    //
    // Le flux appartient à l'application, qui peut le garder sans jamais le conclure : une
    // terminaison (`logout()`, hard logout) l'annule donc au lieu d'attendre son issue. Le crochet
    // vise le flux faiblement : le retenir empêcherait son `deinit` de rendre la réservation.
    public func beginOAuthReauthentication(
        _ configuration: MatrixClientKitCore.OAuthConfiguration
    ) async throws -> any OAuthLoginFlow {
        let attempt = try await beginReauthenticationAttempt()
        let lifecycle = lifecycle
        let flow = try await RustOAuthLoginFlow.begin(
            attempt: attempt, configuration: configuration, prompt: nil, loginHint: userID.rawValue,
            deviceID: deviceID, expecting: userID,
            onEnd: { succeeded in
                if succeeded {
                    lifecycle.markReplaced()
                } else {
                    lifecycle.releaseReauthentication()
                }
            }
        )
        guard lifecycle.registerReauthenticationCancel({ [weak flow] in await flow?.cancel() }) else {
            // Une terminaison est arrivée pendant l'ouverture du flux : elle attend son issue.
            await flow.cancel()
            throw CancellationError()
        }
        return flow
    }

    /// Réserve la session, arrête sa sync et ouvre une tentative sur son store. La réservation
    /// est rendue si la tentative ne s'ouvre pas.
    private func beginReauthenticationAttempt() async throws -> LoginAttempt {
        try lifecycle.reserveForReauthentication()
        await lifecycle.stopSyncForReplacement()
        do {
            return try await LoginAttempt.begin(
                restorer: restorer, target: .homeserver(homeserverURL), reusing: segment
            )
        } catch {
            lifecycle.releaseReauthentication()
            throw error
        }
    }

    /// Obtient le contrôleur de vérification le plus tôt possible.
    ///
    /// Le delegate doit être posé avant qu'une demande entrante n'arrive, faute de quoi elle est
    /// perdue. Or l'amont n'accorde le contrôleur qu'une fois l'identité de l'utilisateur présente
    /// dans le store local (spec 0.2, §2.8 et §6.2). Le signal fiable de ce chargement est l'état
    /// de vérification de l'appareil : il change quand l'identité devient connue, y compris après
    /// l'amorçage du cross-signing d'un compte neuf. L'état de la sync, lui, passe à `.running`
    /// avant ce chargement et y reste — s'y fier laisserait le contrôleur jamais obtenu.
    ///
    /// Tentative à chaque valeur du flux, qui commence par la valeur courante, jusqu'au premier
    /// succès (voir ``retryUntilSuccess(on:attempt:)``).
    private static func watchForVerificationController(
        verification: RustSessionVerification,
        encryption: RustEncryptionService
    ) -> Task<Void, Never> {
        // Référence faible : une tâche annulée ne libère pas sa closure tout de suite, et ne doit
        // pas prolonger la vérification (et le `Client` qu'elle capture) après la session.
        retryUntilSuccess(on: encryption.verificationStatus) { [weak verification] in
            guard let verification else { return true }
            return (try? await verification.ensureController()) != nil
        }
    }

    /// Appelle `attempt` à chaque valeur de `values`, et s'arrête au premier appel qui réussit —
    /// les valeurs suivantes ne déclenchent plus rien.
    static func retryUntilSuccess(
        on values: AsyncStream<VerificationStatus>,
        attempt: @escaping @Sendable () async -> Bool
    ) -> Task<Void, Never> {
        Task {
            for await _ in values {
                if await attempt() { return }
            }
        }
    }

    /// Efface la session persistée si c'est celle-ci, puis le store local. Les deux effacements
    /// sont tentés même si le premier échoue — une session effacée dont le store crypto resterait
    /// sur disque est précisément ce que la purge existe pour éviter ; la première erreur est
    /// relayée.
    ///
    /// L'entrée persistée est celle de la plus récente connexion réussie, pas forcément celle-ci :
    /// une session plus ancienne encore vivante dans le processus (déconnectée par l'application
    /// ou par le serveur) n'efface que son propre store. Effacer l'entrée de la plus récente
    /// déconnecterait son utilisateur, et le lancement suivant balaierait son store. Une lecture
    /// en échec n'efface rien : on ne sait pas qui l'entrée désigne.
    static func eraseLocalData(
        persistence: SessionPersistence,
        localStore: LocalStore,
        userID: UserID,
        deviceID: DeviceID
    ) throws {
        var firstError: (any Error)?
        do {
            if let persisted = try persistence.load(), persisted.userID == userID, persisted.deviceID == deviceID {
                try persistence.clear()
            }
        } catch {
            firstError = error
        }
        do {
            try localStore.purge()
        } catch {
            firstError = firstError ?? error
        }
        if let firstError { throw firstError }
    }
}
