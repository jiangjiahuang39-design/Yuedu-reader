import AuthenticationServices
import Combine
import Foundation
import UIKit

/// Personal local edition: keeps the route-neutral auth facade API intact
/// without linking FirebaseAuth or GoogleSignIn.
@MainActor
final class FirebaseAuthManager: ObservableObject {
    static let shared = FirebaseAuthManager()

    @Published private(set) var accountUser: AccountUser?
    @Published private(set) var uid: String?
    @Published private(set) var isAuthenticated = false
    @Published private(set) var activeRoute: AuthRoute?
    @Published private(set) var hasPendingSignInCredential = false

    var linkedProviderIDs: [String] {
        accountUser?.providerIds ?? []
    }

    var canUnlinkProvider: Bool {
        linkedProviderIDs.count > 1
    }

    var deletionRequiresPassword: Bool { false }
    var linkingRequiresPassword: Bool { false }

    private init() {}

    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        request.requestedScopes = [.fullName, .email]
    }

    @discardableResult
    func signInWithGoogle(presenting rootViewController: UIViewController) async throws -> AccountUser {
        throw AccountBackendError.unsupportedOnGateway
    }

    @discardableResult
    func signInWithApple(credential appleCredential: ASAuthorizationAppleIDCredential) async throws -> AccountUser {
        throw AccountBackendError.unsupportedOnGateway
    }

    @discardableResult
    func signInWithEmail(email: String, password: String) async throws -> AccountUser {
        throw AccountBackendError.unsupportedOnGateway
    }

    @discardableResult
    func signUpWithEmail(email: String, password: String) async throws -> AccountUser {
        throw AccountBackendError.unsupportedOnGateway
    }

    func linkGoogle(currentPassword: String? = nil) async throws {
        throw AccountBackendError.unsupportedOnGateway
    }

    func linkApple(currentPassword: String? = nil) async throws {
        throw AccountBackendError.unsupportedOnGateway
    }

    func linkEmail(email: String, password: String) async throws {
        throw AccountBackendError.unsupportedOnGateway
    }

    func unlink(providerID: String) async throws {
        throw AccountBackendError.unsupportedOnGateway
    }

    @discardableResult
    func signInWithPendingCredential() async throws -> AccountUser {
        throw AuthFlowError.missingPendingCredential
    }

    func clearPendingSignInCredential() {
        hasPendingSignInCredential = false
    }

    func signOut(revokeGoogleAccess: Bool = false) async throws {
        accountUser = nil
        uid = nil
        isAuthenticated = false
        activeRoute = nil
        hasPendingSignInCredential = false
        GlobalSettings.shared.applyAccountUser(nil)
    }

    func deleteAccount(emailPassword: String? = nil) async throws {
        throw AuthFlowError.missingFirebaseUser
    }
}

enum AuthFlowError: LocalizedError {
    case missingGoogleIDToken
    case missingAppleNonce
    case missingAppleIDToken
    case missingFirebaseUser
    case missingPresenter
    case missingPendingCredential
    case pendingGatewayCredential(String)
    case requiresRecentLogin
    case requiresPassword
    case requiresCurrentPassword
    case providerAlreadyLinked
    case alreadyLinkedHere
    case providerLinkedToAnotherAccount
    case cannotUnlinkLastProvider
    case appleRevokeFailed

    var errorDescription: String? {
        switch self {
        case .missingGoogleIDToken:
            return localized("Google 登入缺少身份憑證")
        case .missingAppleNonce:
            return localized("Apple 登入安全驗證失敗")
        case .missingAppleIDToken:
            return localized("Apple 登入缺少身份憑證")
        case .missingFirebaseUser:
            return localized("目前沒有已登入的帳號")
        case .missingPresenter:
            return localized("無法取得登入視窗")
        case .missingPendingCredential:
            return localized("連結資訊已失效，請重新操作")
        case .pendingGatewayCredential:
            return localized("此登入方式屬於另一個帳號。你可以改用它登入那個帳號，或先在那個帳號解除連結。")
        case .requiresRecentLogin:
            return localized("為了保護帳號安全，請重新登入後再試")
        case .requiresPassword:
            return localized("請輸入密碼以確認刪除帳號")
        case .requiresCurrentPassword:
            return localized("請輸入目前的密碼以繼續")
        case .providerAlreadyLinked:
            return localized("此登入方式已綁定其他帳號，無法連結")
        case .alreadyLinkedHere:
            return localized("這個帳號已經連結過此登入方式")
        case .providerLinkedToAnotherAccount:
            return localized("此登入方式屬於另一個帳號。你可以改用它登入那個帳號，或先在那個帳號解除連結。")
        case .cannotUnlinkLastProvider:
            return localized("這是唯一的登入方式，解除後就無法再登入，請先連結另一種方式")
        case .appleRevokeFailed:
            return localized("無法撤銷 Apple 授權，帳號沒有被刪除，請稍後再試")
        }
    }
}
