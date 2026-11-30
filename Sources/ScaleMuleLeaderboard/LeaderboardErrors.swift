import Foundation
import ScaleMuleCore

/// The `rawCode` values of `ApiError` this module makes itself, before
/// anything is sent.
public enum LeaderboardErrorCode {
    /// A call that is the signed-in player's own was made with no one signed in.
    public static let notSignedIn = "LEADERBOARD_NOT_SIGNED_IN"
    /// The server's code for a team change made less than 7 days after the last.
    public static let teamChangeTooSoon = "TEAM_CHANGE_TOO_SOON"
}

/// The value a refusal is about, so a screen can show the message next to it.
public enum LeaderboardField: Sendable, Equatable {
    /// The name the player is shown with.
    case displayName
    case team
    case score
    case period
    case metadata
    /// A field this SDK has no case for, by the server's name for it.
    case other(String)

    /// From the field name in a refusal (`display_name`, `team`, ...).
    public init(serverName: String) {
        switch serverName {
        case "display_name": self = .displayName
        case "team": self = .team
        case "score": self = .score
        case "period": self = .period
        case "metadata": self = .metadata
        default: self = .other(serverName)
        }
    }
}

/// Why a leaderboard call failed, read from its `ApiError`:
///
/// ```swift
/// case .failure(let error):
///     switch LeaderboardError(error) {
///     case .teamChangeTooSoon(let daysLeft, let message): ...
///     case .invalid(.displayName, let message): ...
///     default: show(error.userFacingMessage)
///     }
/// ```
///
/// Each `message` is a sentence a person can be shown.
public enum LeaderboardError: Error, Sendable, Equatable {
    /// The call is the signed-in player's own and no one is signed in, or the
    /// session has ended. Ask the person to sign in.
    case notSignedIn
    /// A value was refused: a name or team of the wrong length, a score
    /// outside the board's bounds, a day that is not today anywhere. `field`
    /// is nil when the server did not say which value.
    case invalid(field: LeaderboardField?, message: String)
    /// The player changed team less than 7 days ago. `daysLeft` is how many
    /// days until they may change again; nil when the server did not say.
    /// Taking the team off is still allowed.
    case teamChangeTooSoon(daysLeft: Int?, message: String)
    /// There is no such board, or it cannot be read without signing in.
    case notFound
    /// The caller may not do this: for a score, the board takes scores only
    /// from the app's server.
    case notAllowed(message: String)
    /// Anything else: no connection, a timeout, a failure on the server.
    /// The `ApiError` says which.
    case other

    public init(_ error: ApiError) {
        let message = error.userFacingMessage
        let status = error.statusCode
        if error.rawCode == LeaderboardErrorCode.notSignedIn || status == 401
            || error.code == .unauthorized || error.code == .sessionExpired {
            self = .notSignedIn
        } else if error.rawCode == LeaderboardErrorCode.teamChangeTooSoon || status == 409
            || error.code == .conflict || Self.daysLeft(error) != nil {
            self = .teamChangeTooSoon(daysLeft: Self.daysLeft(error), message: message)
        } else if status == 400 || status == 422 || error.code == .validationError || error.code == .invalidFormat {
            self = .invalid(field: error.field.map(LeaderboardField.init(serverName:)), message: message)
        } else if status == 404 || error.code == .notFound {
            self = .notFound
        } else if status == 403 || error.code == .forbidden {
            self = .notAllowed(message: message)
        } else {
            self = .other
        }
    }

    /// The days left to wait. The server says it in its message, in the fixed
    /// form "Days left to wait: N."; a `retry_after_days` value is read too,
    /// however the number is written.
    private static func daysLeft(_ error: ApiError) -> Int? {
        switch error.details?["retry_after_days"]?.value {
        case let days as Int: return max(days, 0)
        case let days as Double: return max(Int(days.rounded(.up)), 0)
        case let days as String: return Int(days).map { max($0, 0) }
        default: break
        }
        guard error.rawCode == LeaderboardErrorCode.teamChangeTooSoon,
              let marker = error.message.range(of: "Days left to wait: ") else { return nil }
        let digits = error.message[marker.upperBound...].prefix { $0.isASCII && $0.isNumber }
        return Int(digits)
    }
}

extension LeaderboardError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Sign in to do this."
        case .invalid(_, let message), .teamChangeTooSoon(_, let message), .notAllowed(let message): return message
        case .notFound: return "This board cannot be found."
        case .other: return "Something went wrong. Please try again."
        }
    }
}
