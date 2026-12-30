import Foundation

/// A private receipt, never a bearer credential or authority to mint goods.
public struct GiftReceipt: Decodable, Equatable, Sendable, Identifiable {
    public enum Status: String, Decodable, Sendable {
        case pending, review, declined, delivered
    }
    public let id: UUID
    public let status: Status
    public let label: String
    public let sourceUnit: String
    public let targetUnit: String
    public let cost: Int
    public let quantity: Int

    private enum CodingKeys: String, CodingKey {
        case id, status, label, cost, quantity
        case sourceUnit = "source_unit"
        case targetUnit = "target_unit"
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        status = try box.decode(Status.self, forKey: .status)
        label = try box.decode(String.self, forKey: .label)
        sourceUnit = try box.decode(String.self, forKey: .sourceUnit)
        targetUnit = try box.decode(String.self, forKey: .targetUnit)
        cost = try box.decode(Int.self, forKey: .cost)
        quantity = try box.decode(Int.self, forKey: .quantity)
        guard (1...1_000_000).contains(cost), (1...1_000_000).contains(quantity),
              (1...80).contains(label.unicodeScalars.count),
              [sourceUnit, targetUnit].allSatisfy({ unit in
                  (3...20).contains(unit.utf8.count) && unit.utf8.allSatisfy { (65...90).contains($0) }
              }) else {
            throw DecodingError.dataCorruptedError(forKey: .cost, in: box, debugDescription: "Invalid gift receipt")
        }
    }
}

/// The receiving app learns only the reward issued here.
public struct GiftCredit: Decodable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let label: String
    public let targetUnit: String
    public let quantity: Int
    public let settledAt: String

    private enum CodingKeys: String, CodingKey {
        case id, label, quantity
        case targetUnit = "target_unit"
        case settledAt = "settled_at"
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        label = try box.decode(String.self, forKey: .label)
        targetUnit = try box.decode(String.self, forKey: .targetUnit)
        quantity = try box.decode(Int.self, forKey: .quantity)
        settledAt = try box.decode(String.self, forKey: .settledAt)
        let time = ISO8601DateFormatter()
        time.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard (1...1_000_000).contains(quantity), (1...65).contains(label.unicodeScalars.count),
              (3...20).contains(targetUnit.utf8.count), targetUnit.utf8.allSatisfy({ (65...90).contains($0) }),
              time.date(from: settledAt) != nil || ISO8601DateFormatter().date(from: settledAt) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .quantity, in: box, debugDescription: "Invalid gift credit")
        }
    }
}

public struct GiftHistory: Decodable, Sendable {
    public let orders: [GiftReceipt]
    public let received: [GiftCredit]
}
