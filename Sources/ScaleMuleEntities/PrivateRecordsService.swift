import Foundation
import ScaleMuleCore

/// Private services have independent authorities. A pet card never carries a private record.
public enum PrivateRecordDomain: String, CaseIterable, Sendable {
    case veterinary = "/v1/health/veterinary"
    case policies = "/v1/insurance/policies"
    case claims = "/v1/insurance/claims"
    var base: String { rawValue + (self == .veterinary ? "/passports" : "/wallets") }
}

public struct PrivateRecord: Codable, Equatable, Sendable {
    public let kind: String
    public let title: String
    public let fields: [String: String]
    public init(kind: String, title: String, fields: [String: String]) {
        self.kind = kind
        self.title = title
        self.fields = fields
    }
}

public struct PrivateRecordVersion: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let revision: Int
    public let etag: String
    public let entry: PrivateRecord
}

public struct PrivateRecordScope: Decodable, Sendable {
    public let id: UUID
    public let subject: UUID
    public let revision: Int
}

public struct PrivateScopeLookup: Decodable, Sendable {
    public let scope: PrivateRecordScope?
}

public struct PrivateRecordPage: Decodable, Sendable {
    public let scope: PrivateRecordScope
    public let entries: [PrivateRecordVersion]
    public let next: UUID?
}

public struct PrivateRecordCapabilities: Decodable, Sendable {
    public let contract: Int
    public let mode: String
    public let documents: String
    public let releases: String?
}

public struct PrivateRecordReceipt: Decodable, Sendable {
    public let id: UUID
    public let revision: Int
    public let etag: String
}

/// Supply the same persisted UUIDv7 on every retry of one intent.
public struct PrivateRecordsService: Sendable {
    public let domain: PrivateRecordDomain
    private let client: HTTPClient
    public init(client: HTTPClient, domain: PrivateRecordDomain) {
        self.client = client
        self.domain = domain
    }

    public func capabilities() async -> ApiResponse<PrivateRecordCapabilities> {
        await client.request(.init(method: .get, path: domain.rawValue + "/capabilities"))
    }
    public func find(pet: UUID) async -> ApiResponse<PrivateScopeLookup> {
        await client.request(.init(method: .post, path: domain.base + "/find",
                                   body: ["subject": pet.uuidString.lowercased()]))
    }
    public func create(pet: UUID, command: String) async -> ApiResponse<PrivateRecordReceipt> {
        await client.request(.init(method: .post, path: domain.base,
            body: ["subject": pet.uuidString.lowercased()], headers: ["X-Idempotency-Key": command]))
    }
    public func lookup(command: String) async -> ApiResponse<PrivateRecordReceipt> {
        await client.request(.init(method: .post, path: domain.rawValue + "/operations/lookup",
                                   body: ["operation_id": command]))
    }
    private func entries(_ scope: UUID) -> String {
        domain.base + "/" + scope.uuidString.lowercased() + "/entries"
    }
    public func page(scope: UUID, after: UUID? = nil, revision: Int? = nil) async -> ApiResponse<PrivateRecordPage> {
        var body: [String: Any] = [:]
        if let after { body["after"] = after.uuidString.lowercased() }
        if let revision { body["revision"] = revision }
        return await client.request(.init(method: .post, path: entries(scope) + "/query", body: body))
    }
    public func history(scope: UUID, id: UUID) async -> ApiResponse<PrivateRecordPage> {
        await client.request(.init(method: .get, path: entries(scope) + "/" + id.uuidString.lowercased() + "/revisions"))
    }
    public func save(_ value: PrivateRecord, scope: UUID, id: UUID, revision: Int?, command: String) async -> ApiResponse<PrivateRecordReceipt> {
        let entry: [String: Any] = ["kind": value.kind, "title": value.title, "fields": value.fields]
        var headers = ["X-Idempotency-Key": command]
        let row = id.uuidString.lowercased()
        if let revision {
            headers["If-Match"] = "\"\(revision)\""
            return await client.request(.init(method: .patch, path: entries(scope) + "/" + row, body: entry, headers: headers))
        }
        return await client.request(.init(method: .post, path: entries(scope),
            body: ["id": row, "entry": entry], headers: headers))
    }
    public func remove(scope: UUID, id: UUID?, revision: Int, command: String) async -> ApiResponse<PrivateRecordReceipt> {
        let path = id.map { entries(scope) + "/" + $0.uuidString.lowercased() } ?? (domain.base + "/" + scope.uuidString.lowercased())
        return await client.request(.init(method: .delete, path: path, headers: [
            "X-Idempotency-Key": command, "If-Match": "\"\(revision)\""
        ]))
    }
}

extension PrivateRecordsService {
    public func intake(scope: UUID, entry: UUID, data: Data, media: String, command: String) async -> ApiResponse<PrivateRecordReceipt> {
        let path = domain.base + "/" + scope.uuidString.lowercased() + "/intakes/" + entry.uuidString.lowercased()
        return await client.request(.init(method: .post, path: path, rawBody: data, contentType: media,
            retryable: false, headers: ["X-Idempotency-Key": command]))
    }

    public func original(scope: UUID, document: UUID) async -> ApiResponse<Data> {
        let path = domain.base + "/" + scope.uuidString.lowercased() + "/documents/" + document.uuidString.lowercased() + "/open"
        return await client.requestData(.init(method: .post, path: path, accept: "application/octet-stream", retryable: false))
    }
}

public struct VaccineRelease: Identifiable, Decodable, Sendable {
    public let id: UUID
    public let entry: UUID
    public let tag: String
    public let expires: String
    public let opened: String?
    public let opens: Int
}
public struct VaccineReleases: Decodable, Sendable {
    public let items: [VaccineRelease]
}
extension PrivateRecordsService {
    private func releases(_ scope: UUID) -> String {
        domain.base + "/" + scope.uuidString.lowercased() + "/releases"
    }
    public func activeReleases(scope: UUID) async -> ApiResponse<VaccineReleases> {
        await client.request(.init(method: .get, path: releases(scope)))
    }
    public func shareVaccine(scope: UUID, entry: UUID, revision: Int, recipientCode: String, minutes: Int,
                             command: String) async -> ApiResponse<PrivateRecordReceipt> {
        await client.request(.init(method: .post, path: releases(scope),
            body: ["entry": entry.uuidString.lowercased(), "revision": revision, "recipient_code": recipientCode, "minutes": minutes],
            headers: ["X-Idempotency-Key": command]))
    }
    public func revokeVaccine(scope: UUID, release: UUID, command: String) async -> ApiResponse<PrivateRecordReceipt> {
        await client.request(.init(method: .delete, path: releases(scope) + "/" + release.uuidString.lowercased(),
            headers: ["X-Idempotency-Key": command, "If-Match": "\"1\""]))
    }
}
