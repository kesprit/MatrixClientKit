import MatrixClientKitCore
import MatrixRustSDK

/// Les changements d'adhésion de la room amont.
///
/// Couture de testabilité : `Room` est une classe FFI qu'un test ne peut pas construire.
protocol RoomMembershipDriving: Sendable {
    func join() async throws
    func leave() async throws
    func forget() async throws
}

extension Room: RoomMembershipDriving {}

extension RoomMembershipDriving {
    /// Exécute un changement d'adhésion ; son erreur sort mappée.
    func mapped(_ change: (Self) async throws -> Void) async throws {
        do {
            try await change(self)
        } catch {
            throw ErrorMapper.map(error)
        }
    }
}
