#if os(iOS)
import SwiftUI
import CryptoKit

/// One prefetched native experience. The publisher selects a transition or offers
/// the viewer an explicit choice, then consumes the item once before showing it.
@MainActor public final class TapCactusInvitation: Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case appOpen = "app_open", interstitial, rewarded, playable
    }
    public let kind: Kind
    public let id = UUID()
    public var advertiser: String { item.advertiser }
    public var seconds: Int { Int(ceil(item.delivery?.1.video?.seconds ?? 0)) }
    public var isPreview: Bool { item.proof }
    let item: TapCactusPresentation
    private let property: UUID
    private let limit: PlacementLimit
    private let key: String?
    private let hiddenKey: String
    private let day = SeenToday.day()
    private let deadline = ContinuousClock.now.advanced(by: .seconds(150))
    private var chain: Task<Void, Never>?
    private var challenge: UUID?
    private var next = 0
    private var finished = false
    private var consumed = false

    init(kind: Kind, item: TapCactusPresentation, property: UUID, limit: PlacementLimit, rewardKey: String?) {
        self.kind = kind
        self.item = item
        self.property = property
        self.limit = limit
        self.key = rewardKey
        let identity = property.uuidString + "/" + item.advertiser + "/" + item.title
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        self.hiddenKey = "tapcactus.hidden." + digest
    }

    public var available: Bool {
        guard !consumed, !finished, ContinuousClock.now < deadline,
              day == SeenToday.day(), limit.available(day), !UserDefaults.standard.bool(forKey: hiddenKey),
              let (client, ad) = item.delivery, client.permitted(), !client.isEnough(of: ad) else { return false }
        return true
    }

    public func take() -> Bool {
        guard available, limit.reserve(day) else { return false }
        consumed = true
        return true
    }

    public func close() {
        finished = true
        chain?.cancel()
        chain = nil
    }

    func hide() {
        if !isPreview { UserDefaults.standard.set(true, forKey: hiddenKey) }
        close()
    }

    private struct Receipt: Decodable {
        let success: Bool
        let data: Proof
        struct Proof: Decodable {
            let delivery_id, showing_id, challenge: UUID
            let stage: Int
            let granted: Bool
        }
    }

    /// Only the approved ScaleMule origin can advance a nonce. The app never
    /// chooses a reward amount. A quartile event alone is not a grant.
    private func verify(_ stage: Int) async -> UUID? {
        guard let key, key.hasPrefix("sm_pb_production_"), let (client, ad) = item.delivery,
              let url = URL(string: "https://api.scalemule.com/v1/ads/app-reward") else { return nil }
        var body: [String: Any] = ["property_id": property.uuidString, "delivery_id": ad.id.uuidString,
                                  "showing_id": item.id.uuidString, "stage": stage]
        if let challenge { body["challenge"] = challenge.uuidString }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        for attempt in 0...2 {
            if attempt > 0 { do { try await Task.sleep(for: .milliseconds(650)) } catch { return nil } }
            guard !finished, !Task.isCancelled, client.permitted() else { return nil }
            guard let bytes = await SlotTransport.read(request, max: 2048, types: ["application/json"]),
                  let response = try? JSONDecoder().decode(Receipt.self, from: bytes), response.success,
                  response.data.delivery_id == ad.id, response.data.showing_id == item.id,
                  response.data.stage == stage, response.data.granted == (stage == 4),
                  response.data.challenge != challenge else { continue }
            return response.data.challenge
        }
        return nil
    }

    func advance(_ event: TapCactus.Event, completion: @escaping @MainActor (UUID?) -> Void) {
        guard consumed, !finished, !isPreview, kind == .rewarded else { return }
        let events: [TapCactus.Event] = [.videoStart, .video25, .video50, .video75, .videoComplete]
        guard next < events.count, events[next] == event else {
            close()
            completion(nil)
            return
        }
        let previous = chain
        let stage = next
        next += 1
        chain = Task { [weak self] in
            await previous?.value
            guard let self, !finished, !Task.isCancelled else { return }
            let result = await verify(stage)
            guard !finished, !Task.isCancelled, item.delivery?.0.permitted() == true else { return }
            challenge = result
            if result == nil || stage == 4 {
                finished = true
                completion(result)
            }
        }
    }

    /// Keep the report, attribution and close controls independent of the game.
    @ViewBuilder public func content(onHide: @escaping () -> Void,
                                     onReportFailure: @escaping (TapCactus.Complaint) -> Void,
                                     onBonus: @escaping (UUID) -> Void) -> some View {
        if consumed {
            makeView(onHide: onHide, onReportFailure: onReportFailure, onBonus: onBonus)
                .task {
                    while !Task.isCancelled {
                        guard self.item.delivery?.0.permitted() == true else { self.close(); onHide(); return }
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    }
                }
                .onDisappear { self.close() }
        }
    }

    private func makeView(onHide: @escaping () -> Void, onReportFailure: @escaping (TapCactus.Complaint) -> Void,
                          onBonus: @escaping (UUID) -> Void) -> TapCactusPlacementView {
        var view = TapCactusPlacementView(item, onHide: { self.hide(); onHide() },
                                          onReportFailure: onReportFailure, onPreviewAction: {})
        view.invitation = self
        view.onBonus = onBonus
        return view
    }
}
#endif
