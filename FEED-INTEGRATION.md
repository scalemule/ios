# Add a photo and video feed to an iOS app

Use the `ScaleMule` Swift package product and target iOS 17 or later for the ready-made screen. A new app can use the same paging, image decoding, and video preparation as other ScaleMule apps without copying their feed code. Choose the entry point by who supplies the posts.

| Where the posts come from | Entry point | What the app owns |
| --- | --- | --- |
| The signed-in app’s standard Social timeline | `SocialFeedScreen` | Sign-in, tab visibility and optional controls |
| A list of Social media posts that the app selects, such as a creator’s profile | `MediaPostFeedPager` | The list, selection, pagination and refresh |
| A custom catalog with its own audience, memberships or paid media | `MediaFeedPager` with `AuthorizedMediaFeed` | The list and a read-only decision about which exact media the viewer may prepare |

## Start with the standard screen

1. [Install the package](README.md#installation) and link the umbrella product to the app target. Use the app’s publishable key when creating its `ScaleMuleApp`.
2. Create one `SocialAppSession(app: app)` at the app root. Start it once with `await session.start { state in … }`. Open Home when that state is `.authenticated(let user)` and pass `user.id`. The SDK scopes the saved first page to the app, environment and signed-in viewer.
3. Pass the actual visibility of the feed. If a tab or full-screen sheet keeps Home mounted under it, set `isVisible` to false while it is covered. The pager resumes preparation on return and pauses playback when the app backgrounds.

```swift
import SwiftUI
import ScaleMule

@available(iOS 17.0, *)
struct HomeFeed: View {
    let session: SocialAppSession
    let viewerID: String
    let showingFeed: Bool

    var body: some View {
        SocialFeedScreen(session: session, viewerID: viewerID, isVisible: showingFeed)
    }
}
```

To brand the screen, add a trailing overlay. The SDK continues to render the image or video underneath it. An app can put its own actions here or connect the [shared social controls](README.md#shared-iphone-screens) to its callbacks.

```swift
SocialFeedScreen(session: session, viewerID: viewerID, isVisible: showingFeed) { post, _ in
    Text(post.authorName)
        .foregroundStyle(.white)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .allowsHitTesting(false)
}
```

Publish through `MediaPostPublisher` after uploading with ScaleMule Photos or Videos. It writes the media ID, kind and dimensions used by the reader. The standard screen requests the next page before the viewer reaches the end, selects the display size, decodes neighboring photos, and prepares video posters and players. Swiping quickly expands the preparation window and reversing direction changes its priority. A failed next page offers a retry and preserves the viewer’s place.

The standard and custom pagers count positions before splitting the list by media type. They prepare four nearby positions, or six during fast scrolling, with up to two speculative players. The custom pager renews only the two nearest positions. Low Power Mode or fair thermal pressure reduces preparation to three positions, one speculative player and one renewal. Serious pressure stops speculative players and renewals and allows only the two nearest photos. Critical pressure suspends all lookahead. The active handoff keeps its own deadline.

## Use a custom catalog

Keep one `AuthorizedMediaFeed` for the lifetime of the signed-in viewer’s feed. Give the pager a stable post ID and the matching `FeedMediaReference` for each eligible entry. Supply `FeedPreparationSource` and observe the same preparation object in the visible cell. See the [custom pager example](README.md#full-screen-feeds-that-scroll-smoothly-feed--photos--videos).

- Return a single grant for the requested post and exact media available to this viewer. Return no grant when access is denied or uncertain. The grant endpoint is read-only, viewer-specific and served with `Cache-Control: no-store`. Scrolling ahead must never count a paid view, consume a viewing allowance or unlock a purchase.
- Use the anonymous public photo loader only for genuinely public renditions. Keep protected bytes on the app’s authorized display path. A paid post can supply a separately published public teaser if that teaser is the intended preview. The visible post still applies its normal checks.
- Read the prepared photo or poster for that exact post and use the prepared player for its approved video ID. A separate image loader, original-size download, or new player in each cell bypasses the shared work.
- Connect `onNearEnd` to a cursor-based page loader. Coalesce duplicate calls, retain stable IDs when appending and retry the same cursor after failure. Pass tab visibility and replace viewer-scoped state when the account changes.

## Verify the experience before rollout

On a physical iPhone, use distinct, visibly textured photos and videos served by the app’s real delivery path. Record a cold start, fast forward swipes across a page boundary, reversals, and a trip to another tab and back. Check the expected post ID after each reversal. For video, verify the correct poster, first moving frame and uninterrupted audio handoff. Repeat on a representative cellular connection. A simulator fixture checks the SDK wiring; the device run also measures the app’s media, authorization, network and rendering.

The repository includes two checks that an app’s release workflow can reuse. For a custom catalog, provide a QA session via `FEED_QA_COOKIE` or `FEED_QA_AUTHORIZATION`. The first command checks one known public photo against the deployed grant endpoint. The second checks a passing XCTest recording with six forward and six backward swipes for zero sampled blank frames at 30 fps. Retain the recording and inspect it for the correct content, sharpness and moving video.

```sh
python3 Tools/check_feed_grant.py "$GRANT_URL" --photo-id "$EXPECTED_PHOTO_ID"
python3 Tools/check_feed_frames.py Feed.xcresult 'FeedTests/testLiveSwipes()' \
  --require-device --swipes 12 --directions UUUUUUDDDDDD --max-blank-ms 0
```

For fast bursts, wrap each burst in a named XCTest activity with a start and end action. Use `--activity-prefix` and set `--swipes` to the number of those activities. This measures each burst as a whole. Use bright, textured fixtures for the blank-frame check and inspect intentionally dark footage separately.

## Roll out an improvement to many apps

Record the SDK commit from a passing build. Commit the app’s package lockfile or pin that exact revision. For apps with Xcode revision pins, [update the pins together](README.md#full-screen-feeds-that-scroll-smoothly-feed--photos--videos), rebuild, run the feed checks, and distribute the tested binaries. Existing installations receive client changes with an app update.

The number of registered apps alone does not determine backend capacity. Size a rollout by concurrent viewers, swipes per second, delivered bytes per photo or second of video, and the mix of hot and cold posts. In staging, test representative tenants concurrently, including one busy tenant alongside smaller ones. Measure p95/p99 feed-page and grant latency, photo and video first-frame times, rendition cache hits, origin requests and bandwidth, and errors per tenant. Repeat with cold caches, rapid reversals and a page boundary. Use those results to set rollout limits and confirm that a busy tenant preserves the smaller tenants’ latency and access rules.
