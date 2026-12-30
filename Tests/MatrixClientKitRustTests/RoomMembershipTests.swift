import MatrixClientKitCore
import MatrixRustSDK
import Testing

@testable import MatrixClientKitRust

private struct FakeMembership: RoomMembershipDriving {
    var error: ClientError?
    func join() async throws { if let error { throw error } }
    func leave() async throws { if let error { throw error } }
    func forget() async throws { if let error { throw error } }
}

@Test func aRefusedMembershipChangeIsMapped() async {
    let room = FakeMembership(error: .MatrixApi(kind: .forbidden, code: "M_FORBIDDEN", msg: "", details: nil))
    await #expect(throws: MatrixError.permission(.forbidden)) { try await room.mapped { try await $0.join() } }
    await #expect(throws: MatrixError.permission(.forbidden)) { try await room.mapped { try await $0.leave() } }
    await #expect(throws: MatrixError.permission(.forbidden)) { try await room.mapped { try await $0.forget() } }
}

@Test func anAcceptedMembershipChangeReturns() async throws {
    try await FakeMembership().mapped { try await $0.leave() }
}
