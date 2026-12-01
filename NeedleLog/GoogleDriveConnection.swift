import Combine
import GoogleSignIn
import UIKit

struct DriveAccount: Equatable {
    let id: String
    let email: String?
}

@MainActor
final class GoogleDriveConnection: ObservableObject {
    @Published private(set) var account: DriveAccount?
    @Published private(set) var isConnecting = false
    @Published private(set) var connectionIssue: String?

    let isConfigured: Bool
    private var attemptedRestore = false

    init(bundle: Bundle = .main) {
        let clientID = bundle.object(forInfoDictionaryKey: "GIDClientID") as? String ?? ""
        let urlTypes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let reversedID = clientID.split(separator: ".").reversed().joined(separator: ".")
        isConfigured = clientID.range(of: "^[A-Za-z0-9_-]+\\.apps\\.googleusercontent\\.com$", options: .regularExpression) != nil
            && schemes.contains(reversedID)
    }

    func restore() async {
        guard isConfigured, !attemptedRestore, !isConnecting, account == nil else { return }
        attemptedRestore = true
        let google = GIDSignIn.sharedInstance
        guard google.hasPreviousSignIn() else { return }
        isConnecting = true
        defer { isConnecting = false }

        do {
            let user = try await google.restorePreviousSignIn()
            try accept(user)
        } catch {
            connectionIssue = "Couldn’t restore your Google Drive session. Sign in again to reconnect."
        }
    }

    func signIn() async {
        guard isConfigured, !isConnecting, account == nil else { return }
        guard let presenter = presentingController else {
            connectionIssue = DriveError.presentationUnavailable.localizedDescription
            return
        }
        attemptedRestore = true
        isConnecting = true
        connectionIssue = nil
        defer { isConnecting = false }

        do {
            let result = try await GIDSignIn.sharedInstance.signIn(
                withPresenting: presenter, hint: nil, additionalScopes: [GoogleDriveAPI.scope]
            )
            try accept(result.user)
        } catch {
            GIDSignIn.sharedInstance.signOut()
            if (error as? GIDSignInError)?.code == .canceled { return }
            connectionIssue = (error as? DriveError)?.localizedDescription
                ?? "Google sign-in failed. Check the connection and try again."
        }
    }

    func openCallback(_ url: URL) {
        guard isConfigured else { return }
        _ = GIDSignIn.sharedInstance.handle(url)
    }

    func signOut() {
        account = nil
        connectionIssue = nil
        GIDSignIn.sharedInstance.signOut()
    }

    func accessToken(for accountID: String) async throws -> String {
        try Task.checkCancellation()
        guard account?.id == accountID, let user = GIDSignIn.sharedInstance.currentUser, user.userID == accountID else {
            throw DriveError.signInRequired
        }

        let refreshed: GIDGoogleUser
        do {
            refreshed = try await user.refreshTokensIfNeeded()
        } catch {
            try Task.checkCancellation()
            if (error as NSError).domain == NSURLErrorDomain { throw DriveError.unavailable }
            throw DriveError.signInRequired
        }
        try Task.checkCancellation()
        guard account?.id == accountID, refreshed.userID == accountID,
              refreshed.grantedScopes?.contains(GoogleDriveAPI.scope) == true else { throw DriveError.signInRequired }
        return refreshed.accessToken.tokenString
    }

    private func accept(_ user: GIDGoogleUser) throws {
        guard let id = user.userID, user.grantedScopes?.contains(GoogleDriveAPI.scope) == true else {
            throw DriveError.permissionRequired
        }
        connectionIssue = nil
        account = DriveAccount(id: id, email: user.profile?.email)
    }

    private var presentingController: UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }
        var controller = scene?.keyWindow?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        return controller
    }
}
