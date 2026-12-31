import Foundation

/// Describes the only permitted partner path for a first measured view.
/// A route is neither evidence of a paid source nor confirmation of delivery.
/// No individual ad attribution is derived from links, account IDs or Apple postbacks.
public enum AcquisitionRoute: String, Sendable {
    case none
    case firebaseDebug = "firebase_debug"
    case metaSandbox = "meta_sandbox"

    /// These are isolated diagnostic channels. A release, an ambiguous request
    /// or a missing binding must never turn a first-party event into an export.
    public static func diagnostic(debugBuild: Bool, firebaseRequested: Bool, metaRequested: Bool,
                                  firebaseBound: Bool, metaBound: Bool) -> Self {
        guard debugBuild, firebaseRequested != metaRequested else { return .none }
        if firebaseRequested && firebaseBound { return .firebaseDebug }
        if metaRequested && metaBound { return .metaSandbox }
        return .none
    }

    /// Low-cardinality first-party telemetry. No raw campaign or device identifiers.
    public var fields: [String: String] {
        ["acquisition_source": "unknown", "partner_route": rawValue,
         "google_delivery": self == .firebaseDebug ? "sdk_unobserved" : "off",
         "meta_delivery": self == .metaSandbox ? "eligibility_pending" : "off"]
    }
}
