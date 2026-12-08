#if os(iOS)
import XCTest
import SwiftUI
import ScaleMule
import ScaleMuleTestHelpers

@available(iOS 17, *)
@MainActor
final class SocialScreenTests: XCTestCase {
    func testTwoChatThemesUseTheSameViewsAndIndependentPalettes() throws {
        let (app, _) = createTestClient()
        let session = SocialAppSession(app: app)
        session.messaging.activate(userId: "viewer", live: false)
        defer { session.resetMessaging() }
        let fighter = SocialScreenStyle(accent: .red, avatar: .square, reactions: ["🥊", "🔥"])
        let soccer = SocialScreenStyle(accent: .green, avatar: .circle, reactions: ["⚽", "🥅", "🏆", "⚽"])
        XCTAssertEqual(soccer.reactions, ["⚽", "🥅", "🏆"])
        XCTAssertEqual(fighter.reactions, ["🥊", "🔥"])
        func picture(_ style: SocialScreenStyle) throws -> UIImage {
            let peer = PublicProfile(id: "peer", name: "Sam", username: nil, avatarURL: nil)
            let view = VStack {
                ProfileAvatarView(url: nil, name: "Sam", size: 64, background: .white)
                DirectConversationScreen(peer: peer, session: session.messaging)
            }.socialScreenStyle(style).frame(width: 320, height: 420).background(.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try XCTUnwrap(renderer.uiImage)
        }
        let round = try picture(soccer), square = try picture(fighter)
        XCTAssertEqual(round.size, square.size)
        XCTAssertNotEqual(round.pngData(), square.pngData())
        for (title, image) in [("Round soccer chat", round), ("Square fighter chat", square)] {
            let shot = XCTAttachment(image: image)
            shot.name = title
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testMessagingResetAndDirectAccountSwitchClearPreviousState() {
        let (app, _) = createTestClient()
        let session = SocialAppSession(app: app)
        let messaging = session.messaging
        messaging.activate(userId: "first", blocked: ["blocked-by-first"], live: false)
        messaging.inbox.openConversationId = "old"
        messaging.activate(userId: "second", live: false)
        XCTAssertEqual(messaging.owner, "second")
        XCTAssertNil(messaging.inbox.openConversationId)
        XCTAssertTrue(messaging.inbox.blockedUserIds.isEmpty)
        XCTAssertTrue(messaging.requests.hiddenUserIds.isEmpty)
        session.resetMessaging()
        session.resetMessaging()
        XCTAssertNil(messaging.owner)
    }
}
#endif
