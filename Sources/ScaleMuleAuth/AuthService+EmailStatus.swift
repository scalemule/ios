import Foundation
import ScaleMuleCore

// "Does this email already have an account?"
//
// Ask it on Create Account right after the person types their email, before
// asking for a name or a password. When the answer is yes, show the sign-in
// password screen for that address instead: nobody chooses a second password
// only to be refused at the end.
//
//     switch await auth.emailHasAccount(email) {
//     case .success(true):  // show "Enter your password" for this address
//     default:              // carry on with Create Account
//     }
//
// Treat every failure as "carry on": registration itself still refuses a
// taken address, so the check only ever saves the person a screen. The
// platform limits how often one network may ask.

/// Which accounts the question is about.
public enum EmailAccountKind: Sendable {
    /// The app's own accounts: the ones `register` creates.
    case app
    /// The shared account that works in every app: the one
    /// `registerLedveryEmailAccount` creates.
    case shared
}

struct EmailRegistrationStatus: Decodable, Sendable {
    let registered: Bool
}

public extension AuthService {
    /// Whether creating an account with this email would be refused because
    /// one already exists. No session is needed.
    func emailHasAccount(_ email: String, kind: EmailAccountKind = .app) async -> ApiResponse<Bool> {
        var body: [String: Any] = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines)]
        if kind == .shared { body["provider"] = Self.ledveryProvider }
        let result: ApiResponse<EmailRegistrationStatus> = await client.request(RequestOptions(
            method: .post,
            path: "/v1/auth/register/email-status",
            body: body,
            credential: .none,
            retryable: false
        ))
        switch result {
        case .success(let status): return .success(status.registered)
        case .failure(let error): return .failure(error)
        }
    }
}
