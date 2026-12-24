import XCTest
@testable import ScaleMuleAuth

final class LedverySignInPreferencesTests: XCTestCase {
    let all: Set<LedveryMethod> = [.phone, .email, .facebook, .google, .apple]

    func testReturnVisitAndDifferentCampaign() throws {
        let suite = UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        let p = LedverySignInPreferences(clientID: "first", storage: storage)
        XCTAssertEqual(LedveryUpstream.facebook.rawValue, "facebook")
        XCTAssertEqual(p.choices(enabled: all), [.phone, .facebook, .google, .apple])
        p.arrival(try XCTUnwrap(URL(string: "https://example.org/?fbclid=privateValue")))
        XCTAssertNil(p.lastUsed())
        XCTAssertEqual(p.choices(enabled: all), [.facebook, .phone, .google, .apple])
        XCTAssertFalse(String(describing: storage.persistentDomain(forName: suite)).contains("privateValue"))
        p.signedIn(using: .email)
        let again = LedverySignInPreferences(clientID: "first", storage: storage)
        XCTAssertEqual(again.choices(enabled: all), [.facebook, .email, .google, .apple])
        again.arrival(try XCTUnwrap(URL(string: "https://example.org/?utm_source=pmax")))
        XCTAssertEqual(again.choices(enabled: all), [.google, .email, .facebook, .apple])
        again.arrival(try XCTUnwrap(URL(string: "https://example.org/?utm_source=apple_news")))
        XCTAssertEqual(again.choices(enabled: all), [.apple, .email, .facebook, .google])
        XCTAssertEqual(again.lastUsed(), .email)
        XCTAssertEqual(again.choices(enabled: [.phone, .google]), [.phone, .google])
        let other = LedverySignInPreferences(clientID: "second", storage: storage)
        XCTAssertNil(other.lastUsed())
        XCTAssertEqual(other.choices(enabled: all).first, .phone)
        again.forget()
        XCTAssertNil(p.lastUsed())
        XCTAssertEqual(p.choices(enabled: all).first, .phone)
    }

    func testConflictUnavailableAndExpiration() throws {
        let suite = UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        let p = LedverySignInPreferences(clientID: "reader", storage: storage)
        let now = Date()
        for query in ["fbclid=x&gclid=y", "utm_source=ябълка🍎", "utm_source=apple&gbraid=a"] {
            let encoded = try XCTUnwrap(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
            p.arrival(try XCTUnwrap(URL(string: "https://example.org/?" + encoded)), now: now)
            XCTAssertEqual(p.choices(enabled: all, now: now).first, .phone)
        }
        XCTAssertTrue(p.choices(enabled: []).isEmpty)
        p.arrival(try XCTUnwrap(URL(string: "https://example.org/?wbraid=a")), now: now)
        p.signedIn(using: .facebook, now: now)
        XCTAssertEqual(p.choices(enabled: all, now: now), [.google, .phone, .facebook, .apple])
        let later = now.addingTimeInterval(30 * 86_400)
        XCTAssertNil(p.lastUsed(now: later))
        XCTAssertEqual(p.choices(enabled: all, now: later).first, .phone)
    }
}
