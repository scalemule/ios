#if os(iOS)
import Foundation
import CryptoKit
import Security

/// Explicit single-device storage for signed-in owners. Callers must check live
/// authorization before opening. This type has no network or replication path.
@MainActor
public final class DevicePrivateRecords {
    public enum Failure: Error { case locked, conflict, invalid, missing }
    private struct Ledger: Codable {
        var revision = 0
        var entries = [PrivateRecordVersion]()
    }
    private let account: String
    private let folder: URL
    private let context: String
    private static let service = (Bundle.main.bundleIdentifier ?? "ScaleMule") + ".privateRecords.v1"
    private static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func directory(_ owner: String) throws -> URL {
        let parent = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        return parent.appendingPathComponent("SMPrivateDevice1", isDirectory: true)
            .appendingPathComponent(hash(owner), isDirectory: true)
    }
    public init(owner: String, subject: UUID, domain: PrivateRecordDomain) throws {
        guard !owner.isEmpty else { throw Failure.invalid }
        account = Self.hash(owner)
        context = account + "/" + subject.uuidString + domain.rawValue
        folder = try Self.directory(owner).appendingPathComponent(Self.hash(context), isDirectory: true)
    }
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }
    private func key(create: Bool) throws -> SymmetricKey {
        var query = Self.query(account)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &item)
        if result == errSecSuccess, let data = item as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard create, result == errSecItemNotFound else { throw Failure.locked }
        let key = SymmetricKey(size: .bits256)
        query.removeValue(forKey: kSecReturnData as String)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw Failure.locked }
        return key
    }
    public static func eraseAccount(owner: String) throws {
        guard !owner.isEmpty else { throw Failure.invalid }
        let result = SecItemDelete(query(hash(owner)) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw Failure.locked }
        let dir = try directory(owner)
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }
    private func write(_ data: Data, as name: String) throws {
        var dir = folder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        let box = try AES.GCM.seal(data, using: key(create: true), authenticating: Data((context + "/" + name).utf8))
        guard let encrypted = box.combined else { throw Failure.invalid }
        try encrypted.write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
    }
    private func read(_ name: String) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: folder.appendingPathComponent(name)))
        return try AES.GCM.open(box, using: key(create: false), authenticating: Data((context + "/" + name).utf8))
    }
    private func ledger() throws -> Ledger {
        do { return try PropertyListDecoder().decode(Ledger.self, from: read("ledger")) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { return Ledger() }
    }
    private func commit(_ value: Ledger) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try write(encoder.encode(value), as: "ledger")
    }
    private func collect(_ book: Ledger) throws {
        let active = Set(book.entries.compactMap { $0.entry.fields["original"]?.lowercased() })
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
            where UUID(uuidString: name) != nil && !active.contains(name) {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
    public func load() throws -> (revision: Int, entries: [PrivateRecordVersion]) {
        let data = try ledger()
        if FileManager.default.fileExists(atPath: folder.path) { try collect(data) }
        return (data.revision, data.entries)
    }
    public func save(id: UUID, revision: Int?, entry: PrivateRecord, original: Data? = nil) throws {
        var data = try ledger()
        let old = data.entries.first { $0.id == id }
        guard old?.revision == revision else { throw Failure.conflict }
        guard !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              old == nil || old?.entry.kind == entry.kind else { throw Failure.invalid }
        let file = entry.fields["original"]
        if let original {
            guard let file, UUID(uuidString: file) != nil, file == file.lowercased(),
                  !original.isEmpty, original.count <= 10 * 1024 * 1024,
                  !data.entries.contains(where: { $0.entry.fields["original"] == file }) else { throw Failure.invalid }
            try write(original, as: file)
        } else if file != old?.entry.fields["original"] { throw Failure.invalid }
        data.entries.removeAll { $0.id == id }
        data.revision += 1
        data.entries.append(.init(id: id, revision: (revision ?? 0) + 1, etag: EntityRecord.newID(), entry: entry))
        try commit(data)
    }
    public func original(_ id: UUID) throws -> Data {
        let file = id.uuidString.lowercased()
        guard try ledger().entries.contains(where: { $0.entry.fields["original"] == file }) else { throw Failure.missing }
        return try read(file)
    }
    public func remove(id: UUID?, revision: Int) throws {
        var data = try ledger()
        if let id {
            guard data.entries.contains(where: { $0.id == id && $0.revision == revision }) else { throw Failure.conflict }
            data.entries.removeAll { $0.id == id }
        } else {
            guard data.revision == revision else { throw Failure.conflict }
            data.entries.removeAll()
        }
        data.revision += 1
        try commit(data)
        try collect(data)
    }
}
#endif
