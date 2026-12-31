import Foundation
import CryptoKit

/// A single opportunity. A publisher calls begin on completion, then take on navigation.
/// Invalidating the opportunity is synchronous even if a transport ignores cancellation.
@MainActor final class PlacementWindow<Value> {
    private var task: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var pending: Value?
    private var attempt: UUID?
    private var day: String?
    private var expiry: ContinuousClock.Instant?
    private let clock = ContinuousClock()

    func begin(day: String, budget: Duration, prepare: @escaping @MainActor () async -> Value?) {
        cancel()
        guard budget > .zero else { return }
        let id = UUID()
        attempt = id
        self.day = day
        let limit = clock.now.advanced(by: min(.seconds(2), budget))
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let value = await prepare()
            guard let self, !Task.isCancelled, self.attempt == id else { return }
            guard self.clock.now < limit, let value else { self.cancel(); return }
            self.timeout?.cancel()
            self.timeout = nil
            self.expiry = self.clock.now.advanced(by: .seconds(30))
            self.pending = value
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(until: limit, clock: .continuous) } catch { return }
            if let self, self.attempt == id, self.pending == nil { self.cancel() }
        }
    }

    func take(day: String) -> Value? {
        defer { cancel() }
        guard self.day == day, let expiry, clock.now < expiry else { return nil }
        return pending
    }

    func cancel() {
        attempt = nil
        task?.cancel()
        timeout?.cancel()
        task = nil
        timeout = nil
        pending = nil
        day = nil
        expiry = nil
    }

    deinit { task?.cancel(); timeout?.cancel() }
}

/// One presentation per placement, app session and local day, across view recreation.
/// Never send publisher-local state to the network. Refuse the slot on a storage failure.
@MainActor final class PlacementLimit {
    private static var sessions: Set<URL> = []
    private let file: URL?
    private let testing: Bool
    private var consumed = false

    init(directory: URL?, scope: String, testing: Bool) {
        let key = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        file = directory?.appendingPathComponent("tc-\(key).txt")
        self.testing = testing
    }

    func available(_ day: String) -> Bool {
        guard !consumed, !day.isEmpty else { return false }
        if testing { return true }
        guard let file, !Self.sessions.contains(file) else { return false }
        if !FileManager.default.fileExists(atPath: file.path) { return true }
        guard let saved = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return saved != day
    }

    func reserve(_ day: String) -> Bool {
        guard available(day) else { return false }
        if !testing {
            guard let file else { return false }
            do {
                var dir = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var attrs = URLResourceValues()
                attrs.isExcludedFromBackup = true
                try dir.setResourceValues(attrs)
                try day.write(to: file, atomically: true, encoding: .utf8)
            } catch { return false }
            Self.sessions.insert(file)
        }
        consumed = true
        return true
    }
}
