import Foundation

/// UI-76: every call has a timeout and fails in plain words, never the system's own text, and a
/// missing connection never reads as "there is no such thing". The words keep the outbox's
/// `timeout:` prefix: each of these is tried again (`Outbox.classify`).
public enum NetWords {
    /// The longest any one HTTP call to the belfry may take, signing excluded (the signer has its own).
    public static let callLimit: TimeInterval = 30
    public static let noConnection = "timeout: no connection"
    public static let noAnswer = "timeout: the belfry did not answer in time"
    public static let unreachable = "timeout: the belfry could not be reached"
    public static let insecure = "timeout: the connection was not secure"
    public static let other = "timeout: no answer"

    /// The outbox reason for an error thrown while sending.
    public static func reason(_ error: Error) -> String {
        if let b = error as? BelfryError { return b.relayMessage }
        guard let u = error as? URLError else { return other }
        switch u.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            return noConnection
        case .timedOut: return noAnswer
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return unreachable
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return insecure
        default: return other
        }
    }

    /// What a person reads when a call made at once got no answer (ApiError message).
    public static func line(_ error: Error) -> String {
        switch reason(error) {
        case noConnection: return "No connection. It will work again once you’re online."
        case noAnswer: return "The belfry did not answer in time. Try again."
        case unreachable: return "The belfry could not be reached. Try again."
        case insecure: return "The connection to the belfry was not secure. Try again on another network."
        default: return BelfryAPI.network
        }
    }
}
