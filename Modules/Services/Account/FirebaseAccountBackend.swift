import Foundation

/// Personal local edition: direct Firebase backend is disabled.
@MainActor
final class FirebaseAccountBackend: AccountBackend {
    static let shadowCollections = [
        "books", "bookSources", "replaceRules", "rssSources", "rssFolders", "rssArticleStatuses"
    ]

    func fetchProfile(uid: String) async throws -> UserProfile? { nil }
    func upsertProfile(_ profile: UserProfile) async throws {}
    func uploadAvatar(data: Data) async throws -> URL { throw AccountBackendError.unsupportedOnGateway }
    func refreshEntitlement(uid: String) async throws -> CachedSubscriptionEntitlement? { nil }
    func accountToken() async throws -> UUID { throw AccountBackendError.unsupportedOnGateway }
    func bind(signedTransaction: String) async throws -> CachedSubscriptionEntitlement { throw AccountBackendError.unsupportedOnGateway }
    func deleteSubscriptionAccountData() async throws {}
    func verifyTestFlightAccess() async throws -> Bool { true }
    func requestTestFlightAccess(email: String) async throws -> TestFlightAccessResult {
        throw AccountBackendError.unsupportedOnGateway
    }
    func deleteRemoteData(uid: String) async throws {}
}
