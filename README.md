# ScaleMule iOS SDK

Swift Package for integrating ScaleMule into iOS and macOS applications.

## Requirements

- iOS 16+ / macOS 13+
- Swift 5.9+
- Xcode 15+

## Installation

### Swift Package Manager

Add to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/scalemule/ios.git", branch: "main"),
]
```

In Xcode, choose File > Add Package Dependencies, enter `https://github.com/scalemule/ios.git`, choose Branch `main`, and link the `ScaleMule` product to the app target. Commit the app’s `Package.resolved` to reproduce the tested revision. For a fleet rollout, Xcode also accepts an exact commit.

Building a photo or video timeline? Start with the [iOS feed integration guide](FEED-INTEGRATION.md).

## Shared iPhone screens

Import the umbrella product `ScaleMule` in a SwiftUI app. The shared social and capture screens require iOS 17. Camera controls adopt native glass on iOS 26. The transport and media products retain their existing deployment targets.

| Feature | SDK entry point | What the app supplies |
|---|---|---|
| Sign-in and account changes | `SocialAppSession.start`, `SignInButtons` | Apple and Ledvery sign-in callbacks, branding, sign-up destinations |
| Signed-in photo and video feed | `SocialFeedScreen(session:viewerID:isVisible:)` | Signed-in viewer, tab visibility, optional branded overlay |
| Messaging | `ChatInboxScreen`, `DirectConversationScreen`, `ChatThreadScreen` | Profile navigation, app connection policy, optional reaction palette |
| Public avatars and profile photos | `ProfileAvatarView`, `ProfilePhotoButton` | Current account and profile service, optional custom camera |
| Comments and post menus | `PostCommentsScreen`, `PostActionRail`, `PostManagementButtons` | Current viewer, authorized actions, reporting, share destination, optional gifts |
| Photo and video publishing | `MediaCaptureScreen`, `MediaPhotoEditor`, `MediaVideoEditor`, `CaptureViewfinder` | Upload queue or publish callback, audience rules, optional location and filters |
| Notifications | `NotificationSettingsScreen`, `SocialAppSession.push` | App push entitlement, APNs registration, notification routes |

Create one session per app instance and pass its auth state to your root view. Optional messaging and commerce services initialize on first use. After login, call `session.messaging.activate(userId:blocked:)` for apps using chat. Call `foreground()` when returning to messages and `session.backgroundMessaging()` on background. For push, set the app delegate’s `pushNotifications` to `session.push` and sign out with `session.signOut(pushNotifications: session.push)` so the device binding can be removed while the credentials are valid.

For a multi-step contribution, pass `savesToDraft: true` to the photo or video editor. Set `captionLimit: 0` when the enclosing form collects the description. Save the edited image or export the returned `VideoEdit` with `VideoComposer.export`. The app controls when the completed contribution is published.

Set appearance on the app root or an individual feature. Both of these use the same thread, reaction handling and avatar loader.

```swift
DirectConversationScreen(peer: fighter, session: session.messaging)
    .socialScreenStyle(SocialScreenStyle(accent: .orange, avatar: .square, reactions: ["🥊", "🔥"]))

DirectConversationScreen(peer: player, session: session.messaging)
    .socialScreenStyle(SocialScreenStyle(accent: .green, avatar: .circle, reactions: ["⚽", "🥅", "🏆"]))
```

`MediaCaptureScreen(queue: queue)` offers capture, library import, editing and queued publishing. For a custom publishing flow, present the same editors with a `policy` view and your own submission callback. Supply `looks` to change the available filters. `ProfilePhotoButton(photos: photos, profilePhotos: service, currentUser: { viewer })` offers the SDK camera, library, crop, filters and removal. Key the control by viewer ID when switching accounts. The host app must set `NSCameraUsageDescription` in its Info.plist.

The short `ProfilePhotoButton` initializer now owns capture and editing in one full-screen presentation on iOS 17 and later. `profilePhotoEditing` uses the same SDK camera on iOS 17 and later, with the system camera fallback on iOS 16. An app that refreshes its own account or avatar cache after save can use the initializer with `save:` and `remove:` closures instead of `profilePhotos:`. The SDK camera starts on the front lens, supports a back-lens switch, and does not save a captured photo until the person chooses Save in the editor.

Apps with an app-owned camera still use the custom `camera:` initializer. Set `cameraKeepsPresentation: true` and have that camera call its capture callback **without dismissing on success**. Cancel may dismiss the camera. Such an app needs a one-time move to the SDK-owned initializer before future SDK revision upgrades can improve its entire profile-photo path. A physical iPhone test found that closing a camera cover and opening an editor cover took about nine seconds before editor construction; keeping one cover opened the editor in under 0.2 seconds in two instrumented runs. Verify shutter-to-editor time on a real device and the simulator editing flow before shipping a new integration.

Apps pin a verified SDK revision and ship a new build to deliver SDK changes to installed devices. `Tools/update-app-pins.py` updates multiple Xcode project pins together.

## Modules

| Module | Description |
|--------|-------------|
| `ScaleMule` | Umbrella — imports all modules |
| `ScaleMuleCore` | HTTP client, auth state, credentials, configuration |
| `ScaleMuleAuth` | Authentication (register, login, MFA, OAuth, sessions, devices) |
| `ScaleMulePermissions` | Roles, permission checks, policies |
| `ScaleMuleWorkspaces` | Workspace CRUD, members, invitations, SSO |
| `ScaleMuleEntities` | Shared entities (a pet, a vehicle): things several people manage together, with roles and invitations; and the records that belong to one (a pet's health record) |
| `ScaleMuleSocial` | Posts, the app feed, likes; post locations and search near / at a venue |
| `ScaleMuleStorage` | Uploads straight to S3: sized to the connection, multipart, retried, resumable |
| `ScaleMulePhotos` | Photo upload (checked for unsafe content) and sized images |
| `ScaleMuleVideos` | Short videos: resumable upload, adaptive streaming (HLS) playback links |
| `ScaleMuleCapture` | Camera for capture screens: photos, multi-clip video takes, zoom/focus/flash, preview (iOS 17+) |
| `ScaleMuleMediaEditing` | Photo looks and adjustments; video composer (join clips, trim, look, mute, export, poster); watermark and save to Photos |
| `ScaleMuleMediaQueue` | Durable background posting: survives app restarts, resumable uploads, originals on Wi-Fi; your app publishes |
| `ScaleMuleLocation` | Location for posts and "around me": permission and real fixes, venue/city/nearest-city/exact choices (Apple Maps), a Nearby feed model |
| `ScaleMuleFeed` | Full-screen paging feed with cell reuse (`FeedPager`), reports the posts coming next for preloading |
| `TapCactusKit` | TapCactus ads in an app: ad spaces in SwiftUI, views counted as on websites, test ads; stands alone |
| `ScaleMuleCommerce` | Digital gifts, inventory, StoreKit credit packs, durable purchase/gift recovery and shared SwiftUI views |
| `ScaleMuleSafety` | Versioned consent (Terms, Privacy, licences), reporting content, blocking people, support messages |
| `ScaleMuleHelpDesk` | Contact Support, answered in CoralMeet: the service, the ready request form (signed in or not) and the CoralMeet attribution |
| `ScaleMuleProfiles` | Add, change or remove your profile photo; other people's names and photos, cached |
| `ScaleMuleMediaPosts` | A photo and video feed kit: `MediaPost`, `MediaPostPublisher`, `SocialFeedModel` (everyone / mine / nearby, saved first page, new-post polling, likes, hiding), `RemotePhotoView`, `RemoteVideoView`, `ProfileAvatarView` |
| `ScaleMuleCommunityMaps` | Community map guides: a guide's towns and places, a town drawn from its atlas with glowing streets (`AtlasMapView`), sharing a place at street level with photos or video |
| `ScaleMuleLeaderboard` | Boards with daily, weekly, monthly or all-time periods: rankings, a player's own place, team standings, records, sending a score, and the name and team a player is shown with |
| `ScaleMuleContests` | Recurring public votes people enter themselves ("Pet of the Month"): the round ranked, entering with a photo, a link to share, one vote a day, the last winner |
| `ScaleMuleEngagement` | What a person or their pet has done and earned: stamps, a weekly streak, three picks a week, short quizzes, a collection of saved things |

## Quick Start

```swift
import ScaleMule

let app = ScaleMuleApp(config: Configuration(
    apiKey: appPublishableKey,
    environment: .production
))

// Initialize — loads session from Keychain
await app.initialize()

// Auth
let auth = AuthService(client: app.client)

let result = await auth.login(email: "user@example.com", password: "password")
switch result {
case .success(let login):
    await app.setCredentials(login.toCredentialSet())
case .failure(let error):
    if error.code == .mfaRequired {
        // Handle MFA challenge
    }
}

// Observe auth state
for await state in await app.authStateStream() {
    switch state {
    case .authenticated(let user):
        print("Logged in as \(user.email ?? "")")
    case .mfaRequired(let challenge):
        // Show MFA input
    case .unauthenticated:
        // Show login
    default:
        break
    }
}
```

## Sign in with Ledvery

Google and Facebook use the system sign-in sheet. Use `.facebook` only after
the client has Facebook enabled. Auth keeps the client secret and exchanges
the one-time code for an app session. Apple uses its native sign-in button.

Before it works, the app needs a Ledvery client whose redirect list contains the
app's callback (for example `myapp://oauth/ledvery/callback`) and a `ledvery`
OAuth config in the auth service. The ScaleMule team provisions both.

```swift
let callback = URL(string: "myapp://oauth/ledvery/callback")!

switch await auth.signInWithLedvery(upstream: .google, callbackURL: callback) {
case .success(.signedIn(let user, _)):
    // Session stored; auth state is now .authenticated(user).
    showAccount(user)
case .success(.linkRequired(let challenge)):
    // This email already has an account in the app. Ask for its password:
    let linked = await auth.linkLedveryAccount(challengeId: challenge.challengeId, password: password)
    // linked can also ask for .mfaCodeRequired or .emailCodeRequired; call again with the code.
case .failure(let error) where error.rawCode == AuthService.signInCancelledCode:
    break // the person closed the sheet
case .failure(let error):
    print(error.message)
}
```

The sheet shares Safari's cookies, so someone already signed in to Ledvery on
another ScaleMule site continues in one tap. `startLedverySignIn` and
`completeLedverySignIn` are available for apps that present the web page themselves.

### Shared SwiftUI chooser

Use `LedverySignInCard` from `ScaleMuleAuth` or the umbrella `ScaleMule` package with the intersection of
the client’s approved methods and your app’s working handlers. The existing
`SignInButtons` screen keeps its behavior. No app gains a new permission by
updating its dependency.

```swift
let preferences = LedverySignInPreferences(clientID: clientID)

LedverySignInCard(
    enabled: availableMethods, preferences: preferences,
    isSigningIn: isSigningIn,
    onContact: openCodeScreen, onSocial: openLedverySheet,
    onAppleRequest: prepareApple, onAppleCompletion: finishApple
)
```

Pass the tab from `onContact` to the in-app code screen. Pass the upstream
from `onSocial` to `auth.signInWithLedvery(upstream:callbackURL:)`. Keep the
current link challenge and native Apple nonce checks. Call
`preferences.signedIn(using: method)` after interactive sign-in and any
required linking succeed. Cancellation, a tap or an unconfirmed code do
not qualify. Use `preferences.forget()` to clear hints on a shared device.

When opening an accepted campaign universal link, call
`preferences.arrival(url)` before showing the card. A clear Facebook,
Google or Apple source promotes just that available provider. A direct
return keeps the order and marks the last successful method. Settings
expire after 30 days and store only method names and expiry per client.
A new link can change the order without changing the successful method.

## Create Account with an email that already has an account

Ask right after the person types their email, before asking for a name or a
password. When the answer is yes, show the sign-in password screen for that
address instead, so nobody chooses a second password only to be refused.

```swift
// kind: .app for accounts `register` creates, .shared for the Ledvery account
if case .success(true) = await auth.emailHasAccount(email, kind: .shared) {
    // "This email already has an account. Enter its password to sign in."
} else {
    // carry on with Create Account; treat a failure the same way
}
```

The platform limits how often one network may ask, and registration still
refuses a taken address, so a failed check costs the person nothing.

## Email accounts on your own screens (Ledvery)

An app's own Create Account and Sign In screens can use the shared email
account, with no web page. The account works in every ScaleMule app, like the
Google sign-in above. The platform must have native email sign-in enabled for
the application (`rawCode == AuthService.nativeEmailNotEnabledCode` otherwise).

```swift
// Create Account: a six-digit code is emailed; nobody is signed in yet
_ = await auth.registerLedveryEmailAccount(email: email, password: password, name: name)
_ = await auth.confirmLedveryEmail(email: email, code: code)   // resendLedveryEmailCode(email:)

// Sign In
switch await auth.signInWithLedveryEmail(email: email, password: password) {
case .success(.signedIn(let user, _)):
    print(user.id)
case .success(.emailConfirmationRequired):
    break // show the code screen, then sign in again
case .success(.mfaCodeRequired):
    break // ask for the code and call again with mfaCode
case .success(.linkRequired(let challenge)):
    break // linkLedveryAccount(challengeId: challenge.challengeId, password: ...)
case .failure(let error):
    print(error.message) // AuthService.invalidCredentialsCode never says which part was wrong
}

// Forgot password: emails a link to a web page
_ = await auth.sendLedveryPasswordReset(email: email)
```


## Phone accounts on your own screens (Ledvery)

A person types a phone number, gets a six-digit code by text and is signed in.
There is no password and no email address. The same two calls create the
account the first time and sign in every time after, and the account works in
every ScaleMule app. The platform must have native phone sign-in enabled for
the app; until then both calls fail with
`rawCode == AuthService.nativePhoneNotEnabledCode`.

```swift
// 1. Check what was typed before any text is sent.
guard let number = PhoneNumber(typed: typed) else { /* ask again */ return }

// 2. Text the code. Keep `attemptId`: it goes back with the code.
let sent: LedveryPhoneCodeSent
switch await auth.sendLedveryPhoneCode(phone: number.e164) {
case .success(let answer): sent = answer        // show the code screen
case .failure(let error):                        // show error.userFacingMessage
    return                                       // error.code == .rateLimited: asked too often
}

// 3. Check the code. This signs the person in.
switch await auth.signInWithLedveryPhone(phone: number.e164, code: code, attemptId: sent.attemptId) {
case .success(let signIn): break                 // signIn.user, signIn.isNewUser
case .failure(let error): break                  // rawCode == phoneCodeInvalidCode: ask again
}
```

- Give the code field `.textContentType(.oneTimeCode)` and a number pad: iOS
  offers the code from Messages above the keyboard. Check the code as soon as
  six digits are in, so the person never presses a button.
- "Send a new code" calls `sendLedveryPhoneCode` again, after
  `sent.resendAfterSeconds`. A new code has a new `attemptId`; use the newest.
- For a country picker in front of the number, like the web SDK's `PhoneInput`:
  keep a `PhoneCountry` (it starts on `PhoneCountry.unitedStates`), show
  `country.flag` and `country.dialCode` on a button, present
  `PhoneCountryPicker(selection: $country) { showing = false }` in a sheet, and
  build the number with `PhoneNumber(local: typed, country: country)`. The list
  is the same as `PHONE_COUNTRIES` in `@scalemule/ui`. To fill the field from a
  stored number use `number.country` and `number.localDisplay`.
- `PhoneNumber(typed:)` reads a number without a country code as United States
  or Canada and refuses what cannot be texted. `PhoneNumber.display(_:)` writes
  a United States number the usual way for the code screen.
- Each application texts only the countries on its list (United States and
  Canada unless changed) and has a daily number of texts; `phoneNotSupportedCode`
  and `.rateLimited` are the answers.
- A person with a phone account has no email: `AuthUser.email` is `nil`.

## Help desk in the app (HelpDesk)

`SupportDeskService` gives an app a conversation with its team: the person
writes in the app, the team answers in its own support inbox (for example a
CoralMeet workspace), and the app shows the answers.

The app never talks to the inbox. It talks to **its own website**, which
checks the person's ScaleMule session, keeps the inbox's credentials on the
server and passes messages both ways. Nothing but the app's publishable key
is in the app.

```swift
let desk = SupportDeskService(app: scalemule, endpoint: URL(string: "https://example.com/api/support/messages")!)

let thread = await desk.messages()          // oldest first; empty until the person writes
let sent = await desk.send("My video won't upload")
desk.forgetConversation()                   // when the person signs out or deletes the account
```

What the site's route must do:

- `GET` → `{ "messages": [{ "id", "text", "from": "you" | "team", "sent_at" }] }`.
- `POST { "content", "device": { "version", "build", "os", "model" } }` → `{ "message": { … } }`.
- Read the person from `Authorization: Bearer <their ScaleMule token>` (check it
  with `GET /v1/auth/me` and the site's own key); refuse anyone else with 401.
- Refuse with `{ "code", "message" }`, where `message` is a plain sentence the
  app can show. A 401 makes the SDK renew the token and try once more.
- Keep the conversation in HttpOnly cookies; `URLSession.shared` stores them.
- Someone who is not signed in (`desk.sendAsGuest(text, replyTo: email)`):
  `POST { "content", "email", "device" }` with no `Authorization` header.
  Start a new conversation that names the address to answer and says it was
  typed, not checked; limit how many one sender can start; answer
  `{ "message": { … } }`. A site that does not offer this answers 401.

### The ready screen

`HelpDeskView` is Contact Support, the same in every app: a request form.
"How can we help?", one sentence, a large message box and a Send button.
Earlier messages and the team's answers show above the form. Someone who is
not signed in also types the address to answer. Under the form: the team's
email address if the app has one, and "Powered by CoralMeet" with the
CoralMeet mark.

```swift
HelpDeskView(
    model: HelpDeskModel(desk: desk, signedIn: currentUser != nil),
    teamName: "Firehosy team",
    app: "firehosy_ios",                       // tells coralmeet.com where a visitor came from
    style: HelpDeskStyle(accent: Brand.mint, onAccent: Brand.evergreen),
    supportEmail: "support@firehosy.com"       // optional: one line under the form
)
.navigationTitle("Contact Support")
```

- An app gives the screen its colours, its team's name and its support email.
  There is no slot for an app's own content: the screen must not differ from
  one app to the next.
- The screen reads the conversation when it opens and again every 15 seconds
  while it is open. A message that could not be sent stays in the box.
- `HelpDeskModel(load:send:sendAsGuest:)` takes any calls, for previews and
  UI tests. With no `sendAsGuest`, a signed-out person is asked to sign in.
- `PoweredByCoralMeet(app:)` is also a view of its own, for any other screen
  whose conversations CoralMeet carries. The mark ships inside the SDK; do not
  recolour it.

`SupportService` (ScaleMule Feedback, in Safety) is still there for apps that
have Feedback switched on.

## Community map guides (CommunityMaps)

A guide is a map of places people share (holiday lights, for one). `ScaleMuleCommunityMaps` reads a guide, draws a town the way the guide's website does, and sends a place with photos or video from the phone. Reading needs no sign-in.

```swift
import ScaleMuleCommunityMaps

let maps = CommunityMapsService(app: app, collection: "holiday-lights-2026")
let guide = await maps.load()                       // towns, categories, sharing permissions
let places = await maps.allPlaces(area: townId)     // what is on the map
let atlas = try JSONDecoder().decode(MapAtlas.self, from: atlasFile)  // the town's <town>-atlas.json

AtlasMapView(atlas: atlas, places: places, illustrated: true,
             onStreet: { street in /* the places on a glowing street */ },
             onPlace: { place in /* a park, a plaza */ })
```

Sharing is three calls. The private parts (where exactly, the phone's position) go to the editors only; the public part is a street name and any point on that street, which the server keeps to about 100 metres.

```swift
let near = atlas.nearestStreets(to: phonePosition)              // offer these
let draft = MapContributionDraft(areaId: townId, category: "decorated-street", title: "Candy Cane Lane",
                                 locationNote: "Arbolado Drive, Walnut Creek", exactPosition: phonePosition,
                                 street: near[0].name, streetPosition: near[0].position)
let receipt = try (await maps.send(draft, policy: guide.policy)).get()
let photo = try MapAttachmentPreparer.photo(pickedData)         // scaled, no camera details
_ = await maps.attach(to: receipt.id, file: photo.data, filename: photo.filename, mimeType: photo.mimeType, policy: guide.policy)
let result = await maps.finish(receipt.id)                      // .published, .pending or .review
```

Show `guide.policy.text` and `guide.policy.publicStreetText` before the first send: sending records that the person agreed to them. A guide that publishes without an editor answers `.published` (or `.pending` while the photos are checked; ask `finish` again); every other guide, and anything the server will not show as given (a house number in the street or the title), answers `.review`. `mine()` lists the person's contributions and `withdraw(_:)` takes one back. `MapMediaStore` and `MapMediaImage` load the guide's pictures (fetched once, scaled, kept on disk).

## Contests (Contests)

A contest is a public vote people enter themselves, such as a "Pet of the Month". It runs in rounds: a month or a week, for everyone or one per area. A signed-in person enters something they look after (a shared entity, see Entities) with one photo and gets a link to share; signed-in people vote, a set number of times a day. The app's rules for a contest (period, votes a day, entries a person, the rules page) are set in ScaleMule and come back with every page.

```swift
import ScaleMuleContests

let contests = ContestsService(app: app)

// Read: no sign-in needed. Signed in, the page also has the person's own entries and votes left.
guard case .success(let page) = await contests.current("pet-of-the-month") else { return }
page.entries                      // listed entries, most votes first, each with rank, votes and photo
page.mine                         // the person's own, including one whose photo is still being checked
page.voter.votesLeftToday         // 0 with no one signed in
page.round.endsAt                 // when the round closes

// Enter: show page.contest.rulesURL first, then upload the photo and name it.
guard case .success(let fileId) = await contests.uploadEntryPhoto(jpeg, filename: "biscuit.jpg") else { return }
let draft = ContestEntryDraft(entityId: pet.id, name: pet.name, detail: "Tabby, 4 years",
                              caption: "Loves the windowsill.", photoFileId: fileId)
switch await contests.enter("pet-of-the-month", draft, acceptingRulesVersion: page.contest.rulesVersion) {
case .success(let entered): share(entered.mine.first?.shareURL)
case .failure(let error):
    switch ContestError(error) {
    case .photoRefused(let message), .alreadyEntered(let message), .entryLimit(let message): show(message)
    case .rulesChanged: showRulesAgain()
    case .notSignedIn: askToSignIn()
    default: show(error.userFacingMessage)
    }
}

// Vote
switch await contests.vote(entryId: entry.id) {
case .success(let voted): update(voted.entry.votes, voted.entry.rank, voted.voter.votesLeftToday)
case .failure(let error):
    if case .dailyVoteUsed(let message) = ContestError(error) { show(message) }   // "You have voted today. Come back tomorrow."
}

// A shared link opened in the app
if let code = ContestsService.shareCode(from: url),
   case .success(let shared) = await contests.entry(code: code) { open(shared.entry) }

let last = await contests.latestResult("pet-of-the-month")   // the last finished round's winner, or nil
```

Use `uploadEntryPhoto` for the entry's photo, not `PhotosService.uploadPublic`: the contest gives the upload to Photos under its own size policy, and needs the upload's file id. An entry's `photo` is nil while Photos checks it (`isWaitingForPhoto`); it joins `entries` by itself, so read the round again after a few seconds. `photo.url(forWidth:scale:)` picks the copy for a view's width. A refused photo (`needsAnotherPhoto`, with `photoRefusal` saying why) is replaced by entering the same one again with another photo. `withdraw(entryId:)` takes an entry out; entering it again brings it back with its votes. For a contest by area (`contest.isByArea`) pass `areaKey` to `current` and in the draft. A round page holds 100 entries at most; pass `offset` to `current` for the next page. Voting, entering, withdrawing and uploading answer `.notSignedIn` without sending anything when no one is signed in.

## Stamps, streaks, picks and quizzes (Engagement)

Engagement keeps what a person or their pet has done in an app and what they have earned for it. An app's staff decide what counts in ScaleMule: stamps and how each is earned, a weekly streak, three picks a week, short quizzes and a collection of saved things. Each part is off until the app switches it on, and `summary()` says which are on, so build the screens to leave out what is off.

```swift
import ScaleMuleEngagement

let engagement = EngagementService(app: app)

// Home: streak, the person's stamps, this week's picks, in one read.
guard case .success(let home) = await engagement.summary(entityIds: pets.map(\.id)) else { return }
home.switches.streaks                      // show the streak only when true
home.streak?.current                       // weeks in a row; a protected week keeps the row
home.stamp("welcome")?.steps               // first steps, and which are done
home.picks?.picks                          // discover, learn, play

// Stamps nobody has been shown yet: the person's and their pets'.
if !home.newStamps.isEmpty {
    celebrate(home.newStamps)
    await engagement.markSeen(home.newStamps)
}

// A pet's shelf (the person must look after the pet).
let shelf = await engagement.stamps(entityId: pet.id)

// A quiz, one question at a time. The right answer comes back with the answer.
guard case .success(let quiz) = await engagement.quiz(id: pick.refId), let question = quiz.next else { return }
switch await engagement.answer(quizId: quiz.id, position: question.position, choice: chosen) {
case .success(let answer): show(answer.correct, answer.explanation, answer.newStamps)
case .failure(let error): if case .answerInOrder = EngagementError(error) { reload() }
}

// Save a place or a rescue; the list holds references, the app reads the thing itself where it lives.
_ = await engagement.save(kind: "place", refId: place.id)
let saved = await engagement.collection(kind: "place")
```

Nothing here says "this happened". A quiz is finished by answering its questions and a thing is saved by saving it; what people do elsewhere in the app (a vote, a shared photo) is reported by the service that did it and shows up in the next `summary()`. Weekly picks (`picks()`) and what is switched on (`switches()`) need no account; everything else does, and is refused before anything is sent when no one is signed in (`EngagementError.notSignedIn`). A part the app has not switched on answers `.featureOff`: hide it. `refId` travels as one part of a path: up to 128 characters without spaces or `/ \ ? # %`.

## Leaderboards (Leaderboard)

A board ranks the scores of an app's players. It has periods (a day, a week, a month, or one list for all time): a score belongs to one period and nothing is reset when the next one starts. The app sets each board's rules in ScaleMule: which score is kept (the last, the best or the first of a period), the bounds a score must be within, whether players send their own score, and whether the board can be read with no one signed in.

```swift
import ScaleMuleLeaderboard

let boards = LeaderboardService(app: app)
guard case .success(let board) = await boards.board(named: "daily") else { return }
let today = LeaderboardPeriod.dayKey()                    // the calendar day where the person is: "2026-11-30"

// Read: no sign-in needed on a board that allows it
let top = await boards.rankings(boardId: board.id, period: today, limit: 25)
let teams = await boards.teamStandings(boardId: board.id, period: today)
let best = await boards.records(boardId: board.id)        // each player's best score ever

// The signed-in player
let mine = await boards.myStanding(boardId: board.id, period: today)   // their row and the rows around it
switch await boards.submitScore(boardId: board.id, score: 420, period: today) {
case .success(let kept): print(kept.accepted, kept.score)  // the score the board keeps now
case .failure(let error): print(error.userFacingMessage)
}
```

Send `period` with a score on a daily board: without it the server uses the UTC date, which is not the person's day near midnight. A board that keeps the first or the best score answers a later one with `accepted == false` and the kept score; that is a success, not an error. `LeaderboardPeriod.weekly.key()` and `.monthly.key()` give the keys of the week (`2026-W49`) and month (`2026-11`) for reading those boards.

A player chooses the name they are shown with and may state a team. Both belong to the player, not to a score, so a renamed player's older scores show the new name.

```swift
switch await boards.savePlayer(displayName: name, team: team) {    // team nil takes the team off
case .success(let player): show(player)
case .failure(let error):
    switch LeaderboardError(error) {
    case .invalid(.displayName, let message): nameMessage = message
    case .invalid(.team, let message): teamMessage = message
    case .teamChangeTooSoon(let daysLeft, let message): teamMessage = message   // daysLeft: 5
    case .notSignedIn: askToSignIn()
    default: banner = error.userFacingMessage
    }
}
```

Every row a board returns (rankings, `myStanding`, records) carries the player's current profile photo as `avatarURL`: the account's photo (set with `ProfilePhotoService` from `ScaleMuleProfiles`), filled in by the board for the whole page, so the app never looks people up one by one. It is nil when the player has no photo, when the photo was not uploaded through ScaleMule Photos for this app, or when a moderator took the player's board profile down.

A player may change to another team once in 7 days; `player()` says when (`canChangeTeamDate`, `daysUntilTeamChange()`). `myStanding`, `submitScore`, `player` and `savePlayer` are the signed-in player's own: with no one signed in they fail as `.notSignedIn` before anything is sent.

## Photo feed (Social + Photos)

For a signed-in timeline, publish photos and videos with `MediaPostPublisher` and present the SDK screen from the authenticated branch of your app.

```swift
SocialFeedScreen(session: session, viewerID: user.id, isVisible: showingFeed)
```

The screen loads the first Social page and requests subsequent pages as the viewer approaches the end. It prepares neighboring images, video posters and players using the same objects as the visible cells. To add branding or use a catalog with paid posts, follow the [feed integration guide](FEED-INTEGRATION.md).

## Profile photos (Profiles)

`ProfilePhotoService` adds, changes or removes the signed-in person's profile
photo. The picture goes through Photos like any other (checked for unsafe
content before anyone sees it) but is stored as a public photo, so the
profile's `avatar_url` is a stable, unsigned link on ScaleMule's public CDN: a
256 px square JPEG that any screen, page or person can show without a key, and
that never expires.

```swift
let profilePhotos = ProfilePhotoService(app: app)

// From the Photos picker or the camera
switch await profilePhotos.setProfilePhoto(uiImage) { progress in print(progress.fraction) } {
case .success(let user):
    print(user.avatarURL!)  // https://cdn-public.scalemule.com/{app}/anonymous/photos/{photo}/w256_h256_cover_q85_jpeg.jpg (or .jpeg)
case .failure(let error):
    show(error.userFacingMessage)
}

_ = await profilePhotos.removeProfilePhoto()   // avatar_url becomes "", photo deleted
```

What `setProfilePhoto` does: makes the picture upright, at most 1024 px, with
no metadata (no GPS, camera or time); uploads it with Storage visibility
`anonymous_visible` and registers it with Photos; takes the link Photos records
for the 256 px square (`GET /v1/photos/public/{id}/manifest?rendition=w256_h256_cover_q85_jpeg`,
asking the public transform to make it if it is not there yet); sets
`avatar_url` with `PATCH /v1/auth/profile`, which also updates the auth state;
then deletes the previous profile photo it made. `setProfilePhoto(_ data:)`
takes encoded bytes (JPEG, HEIC, PNG) and works on macOS too.
`AuthUser.avatarURL` is the photo link or nil (Auth keeps `""` for a removed
photo; only HTTPS links are returned).

The lower-level pieces are on `PhotosService`: `uploadPublic` (a public photo),
`publicRendition` and `publicImageURL(photoId:width:height:fit:format:quality:)`
(the unsigned CDN link of one size).

Other people's names and photos come from `PublicProfiles`, an actor that
caches `GET /v1/auth/users/{id}` (a signed-in caller sees only the contact-free
view of anyone else: no email or phone):

```swift
let people = PublicProfiles(app: app)              // keep one for the app
if let author = await people.profile(post.userId) {
    print(author.name ?? "", author.avatarURL as Any)
}
```

Lookups are kept for 10 minutes, a person who could not be found for 1 minute,
and concurrent lookups of one person share one request (`ttl`, `missTTL` and
`capacity` can be set). `remember`, `forget` and `removeAll` update the cache.

## Uploads (Storage)

`StorageService` is the same upload pipeline as the ScaleMule web SDK, so
mobile and web uploads behave and report alike:

- **Sized to the connection.** Images are made smaller on the phone first
  (`compression: .adaptive`): 3840 px at 0.85 on a fast network, 2048 px at
  0.75 on 3G-like speeds, down to 1280 px at 0.6. The class comes from the
  interface (Wi-Fi, cellular), Low Data Mode and the upload speed this device
  actually measured on recent uploads. Capture metadata is kept; the platform
  keeps the original privately and strips the copy it serves.
- **Straight to S3.** Bytes never pass through the API: one presigned PUT for
  small files, S3 multipart above 8 MB (1 MB on a slow connection), with
  several parts in flight.
- **Retried and resumed.** Every PUT is retried (now, 1 s, 3 s); no progress
  for 45 s (90 s when slow) counts as a stall and is retried; an expired part
  link is refreshed. Finished parts are recorded on the device, so uploading
  the same bytes again, even after the app was closed, sends only the missing
  parts (server sessions last 24 hours). Cancelling the task aborts the
  upload on the server.
- **Measured.** `upload.*` events (the web SDK's names) go to ScaleMule
  analytics and logs, and failures are reported to Storage with the
  connection details.

```swift
let storage = StorageService(app: app)
let result = await storage.upload(data, options: UploadOptions(
    filename: "clip.mov", contentType: "video/quicktime", compression: .off,
    onProgress: { progress in print(progress.fraction) }))
```

`PhotosService.upload` uses this pipeline and then registers the file with
Photos (waiting out the safety scan). Pass `quality: .original` to send the
full-resolution photo unchanged.

To keep originals without making people wait on mobile data, post
`.original` when `photos.originalIsCheapToSend()` (Wi-Fi, not Low Data
Mode), and otherwise post `.adaptive` now and later, on Wi-Fi, call
`photos.attachOriginal(photoId:_:filename:)`. The original becomes the
photo's source (every size is made from it); the server accepts only the
uploader and the same picture, at least as large.

## Posting photos and videos (Instagram/TikTok style)

The media modules give any ScaleMule app the full posting flow; the app
draws its own screens and decides what a post is.

Call `startSession()` when the camera screen appears and `stopSession()` when
it disappears. The controller pauses in the background, resumes only while
that screen still requests the camera, and attempts one recovery after a media
services reset. Show `interruption?.message` for temporary iOS restrictions,
and offer `startSession()` as a manual retry for `error`.
`CapturePreview` updates `isPreviewScreenCaptured` using the view's scene traits.
Use it for a screen-sharing hint, not to disable capture: it also includes
screen recordings that can still show a working camera. iPhone mirroring can
make iOS suppress camera frames; the SDK does not bypass that restriction.

```swift
// Capture: photos, and video takes of several clips (hold, release, hold again).
let camera = CaptureController(maxVideoSeconds: 60)
CapturePreview(controller: camera)              // SwiftUI; tap focuses, pinch zooms
try await camera.capturePhoto()                 // -> camera.capturedImage
camera.startClip(); camera.stopClip()           // per press; camera.clips, recordedSeconds
let clips = camera.finishTake()                 // or deleteLastClip(), discardTake()

// Edit: the same looks for photos and every video frame.
var edit = VideoEdit(clips: clips, trimStart: 0.5, trimEnd: 12, look: .vivid, muted: false)
let preview = try await VideoComposer.preview(for: edit)        // looping.load(preview.item, timeRange: preview.timeRange)

// Post in the background; the queue keeps it on the phone until published.
let queue = MediaUploadQueue(photos: photos, videos: videos) { upload in
    // Your app's post, for example a Social post with upload.mediaId.
    let result = await social.createPost(content: upload.attributes["caption"] ?? "", mediaIds: [upload.mediaId])
    return result.isSuccess ? .success(()) : .failure(.init(result.error?.userFacingMessage ?? "Could not post"))
}
queue.restore()                                  // once signed in: carries on after a relaunch
queue.post(video: edit, attributes: ["caption": "Ocean Beach"])
queue.post(photo: image, attributes: [:])        // originals follow on Wi-Fi automatically

// Show: photos (cached on disk, waits out the safety check) and videos.
let image = await photos.loadImage(id: photoId, width: 1080, cache: .shared)
let model = VideoPlaybackModel(videoId: videoId, videos: videos)   // poster, waits for conversion
PlayerLayerView(player: model.player, gravity: .resizeAspectFill)
model.play(); model.togglePause(); model.isMuted = true
```

## Posts for groups: a family circle (Social + Entities)

A post can be made for groups instead of for everyone: only the members of those groups see it, like
it and comment on it, and its photos and videos stay private to them. A group is a shared entity
(`ScaleMuleEntities`), for example a circle. The app must have turned group posts on in its Social
post settings (off by default); the person must be a member who may post in every group they name.

```swift
// Post to one or more circles (1 to 20).
_ = await social.createPost(content: "Sunday lunch", mediaIds: [photoId],
                            visibility: .groups, groupIds: [familyId, friendsId])

// Through the upload queue: the groups travel with the upload.
queue.post(photo: image, attributes: MediaPostAttributes.make(caption: "Sunday lunch", location: nil,
                                                              groupIds: [familyId]))
// ... and MediaPostPublisher.publish(upload, authorName:) makes the post for those groups.

// Read: the posts of the person's circles, newest first (name every circle for Home, one for its page).
let page = await social.groupFeedPage(groupIds: myCircleIds)                 // first page
let older = await social.groupFeedPage(groupIds: myCircleIds, before: cursor) // page.nextCursor
```

`SocialPost.visibleToGroupIds` and `MediaPost.groupIds` hold the post's groups: all of them on your own
post, on anyone else's only the ones you are in yourself. Groups you are not in are ignored by the
group feed. A post cannot become a group post later, and its groups do not change. Photos and videos
of a group post open through the usual `PhotosService` and `VideosService` calls for the members.

## Location: privacy and "around me" (Social + Location)

People pick per post how much of where they are to share; nobody's spot is
exposed and "Nearby" stays fast for any number of posts. Platform contract:
scalemule-repos `docs/LOCATION-PRIVACY.md`.

```swift
// Info.plist: NSLocationWhenInUseUsageDescription
let access = LocationAccess.shared
access.requestPermission()

// Share screen: the ways this fix can be shared (venue, city or nearest
// city, exact spot, none). Only the chosen public point leaves the phone.
var settings = LocationSettings.standard
if case .success(let fromApp) = await social.locationSettings() { settings = fromApp }
if let here = await access.freshLocation() {
    let choices = await PlaceResolver.shared.choices(for: here)
    let kind = choices.defaultKind(settings)          // .city unless the app says otherwise
    let shared = choices.location(for: kind)          // nil for .none
    queue.post(photo: image, attributes: [...], capture: CaptureLocation(here))
    // ...and the app's publish step passes `shared` to
    // social.createPost(..., location: shared)
}

// "Around me": only from a real, fresh fix; widens 5 → 25 → 160 km.
let nearby = NearbyFeed(social: social)
await nearby.load()                                   // or .place(id:name:) for a venue
// nearby.problem == .notHere → offer "Explore anywhere"
```

- `capture` (where and when it was taken) goes into the uploaded file only.
  ScaleMule Photos and Video keep it privately with the original and serve
  copies without it. Do not strip it on the phone, and never put
  coordinates in post `metadata` (Social removes them).
- Social snaps every shared point to its precision (city about 2 km, area
  about 11 km) and searches only public posts by those points.
- Searching follows where the person is: a jump nobody could make is refused
  (`ApiError.isLocationNotHere`) unless the app's server granted "Explore
  anywhere" (`PUT /v1/social/location/explorers/{user_id}`, for example after
  an App Store purchase). Simulated locations are never used.

## Full-screen feeds that scroll smoothly (Feed + Photos + Videos)

Start a standard Social timeline with `SocialFeedScreen`. Use `MediaPostFeedPager` from `ScaleMuleMediaPosts` when the app owns the list or selection, such as a creator’s post viewer. Supply the posts, selection and services. The SDK chooses
photo sizes, decodes upcoming photos, prepares video players and posters,
and hands them to recycled cells. The feed pauses when the scene backgrounds.
Pass the screen's visibility when a sheet or tab covers the feed.

```swift
MediaPostFeedPager(items: feed.items, activeID: $activeId, photos: photos, videos: videos,
                   isVisible: showingFeed, onNearEnd: { Task { await feed.loadMore() } },
                   onRefresh: { await feed.refresh() })
```

For product-specific controls, use the trailing content closure, draw
`MediaPostSurface` and overlay the app's actions. The same preparation policy
runs for both forms. Keep ranking, audience rules, permissions and purchase
decisions with the app's source. For example, a YouSnaps membership controls
whether a fan can view a creator's post.

For a custom source with post-level access rules, create one
`@StateObject var preparation = AuthorizedMediaFeed()` per viewer and screen.
Map listing entries to `.photo(FeedPhotoReference(postID:photoID:))`,
`.video(postID:)` or nil for protected media. Supply `FeedPreparationSource`
with the video's ScaleMule service, a read-only authorization callback and an
anonymous public photo loader. The pager starts preparation on appearance and reserves space for the neighboring
post in each direction. Reversing direction reorders the same bounded window.
Returning to a tab restarts preparation immediately. While covered, the feed
releases video players and pauses network work. A quick return can reuse
the adjacent public photos until their existing access checks expire.

```swift
MediaFeedPager(items: posts, activeID: $selected, isVisible: showingFeed,
               preparation: preparation, source: source, reference: \.mediaReference) { post, active in
    PostCell(post: post, active: active, preparation: preparation)
}
```

The cell observes the same window, reads `photo(for:)` or `posterID(for:)` for
its exact post, and calls `player(for:)` after the visible post approves that
video ID. A missing, denied or ambiguous grant keeps the speculative frame
offscreen. Keep purchases, access to protected media and counting actual views
on the visible post's normal path. The lower-level pager callbacks remain
available for sources with different preparation rules.

For a custom backend, verify a known public rendition against the deployed URL
with a QA session in `FEED_QA_COOKIE` or `FEED_QA_AUTHORIZATION`. Record an
XCTest that swipes distinct textured photos after sign-in, keeps the recording,
and checks the same posts reappear in order when swiping back. Run both checks before
distributing the app. The frame check measures black intervals at 30 fps.

```sh
python3 Tools/check_feed_grant.py "$GRANT_URL" --photo-id "$EXPECTED_PHOTO_ID"
python3 Tools/check_feed_frames.py Feed.xcresult 'FeedTests/testLiveSwipes()' --require-device --swipes 12 --directions UUUUUUDDDDDD --max-blank-ms 0
```

For a scrolling directory of map places, keep its card layout. Give the guide's
`MapMediaStore.prepareImages` the upcoming public cover IDs at the card's
`maxPixel`. It warms up to three covers with one speculative request at a time.
`MapMediaImage` reads that same decoded frame. Pass an empty list when leaving
the directory.

The iPhone simulator job samples the first frame of three warmed photo pages,
scrolls six videos, and checks denial, expiry and shared downloads. Apps with
a custom source also need an end-to-end swipe through that source to test its
authorization and delivery latency.

To update several apps together, use the full commit of the reviewed SDK release:

```sh
python3 Tools/update-app-pins.py --revision "$SDK_REVISION" "$APP_ONE.xcodeproj" "$APP_TWO.xcodeproj"
```

Run the same command with `--check` to detect drift in CI. Resolve dependencies
and run the app's simulator tests in each project; commit Xcode's package lock
if the project tracks it. Native SDK changes reach installed apps through a
new signed app build.

- `PhotoImageCache` keeps decoded pictures within a byte budget, decodes
  them off the main thread and drops them on a memory warning (disk copies
  stay).
- Pinch to enlarge: pass `maximumZoom: 4` and people can pinch the post on
  screen up to four times larger; it follows their fingers and springs back
  when they let go. The post is only drawn larger (the same picture, the
  same playing video: nothing is loaded, decoded or laid out again), the
  feed holds still meanwhile, and a pager configured with a maximum of 1 has no
  pinch recognizer at all. The whole post is enlarged, so hide what lies
  over the picture while `@Environment(\.feedPostIsZoomed)` is true
  (`RemoteVideoView` and wide photos do this for their own buttons).
  `onZoom` reports each enlarging pinch for usage analytics.
- Outside a pager, wrap a picture or a video in `PinchToEnlarge(maximum: 4) { … }`
  (or `.pinchToEnlarge()`): a card in a list, a page of a gallery, a sheet.
  While it is pinched the view is lifted above everything on screen, follows
  the fingers and springs back to its place; it is the same view throughout
  (no reload, a video keeps playing) and the lists and pagers around it
  stand still. It takes the size it is offered, so give it a frame or an
  aspect ratio. Inside a `NavigationLink` add `.allowsHitTesting(false)`: a
  tap opens the link, a pinch still enlarges. `feedPostIsZoomed` is true in
  its content while enlarged.
- `VideoPreloader` prepares up to four muted, paused players, requests a
  one-second forward buffer and runs AVFoundation preroll once ready. It
  also caches decoded posters. `bufferedIds` contains completed prerolls;
  `preparingIds` contains pending preparation, not a promise of downloaded data.
- The standard pager activates the selected media before pruning the old window. `VideoPlaybackModel` takes ownership of that same
  player, including when its preparation is still in flight. Backgrounding
  the feed clears its preparation; memory warnings also release speculative work.
- On iOS 18 and later, completed prerolls also retain the decoder's first frame
  as the cover, without starting playback or opening a second decoder. Cells
  already mounted off screen receive that image before activation. Taking the
  player does not cancel an in-flight cover request. Brief first-frame waits
  display the cover without a spinner; a loading indicator appears after 300 ms
  if playback is still waiting. Failed and processing states remain explicit.
- Fast swipes and slow connections can outrun preparation. `RemoteVideoView`
  keeps a poster behind the video for the entire viewing session. The native
  player layer reveals a drawable frame without a SwiftUI poster-removal pass
  or opacity animation. On iOS 18 and later, `LoopingPlayer` provides a recent
  decoded frame that remains underneath the native
  surface across queue transitions. This backing image is bounded to 960 pixels
  on its longest side, sampled at most 12 times per second only while visible
  playback advances, and cleared when another player is assigned. Preloading
  never guarantees immediate playback.
- After a streamed video has been watched once, `VideoPlaybackModel` caches
  a copy for the next activation. The visible session keeps the same source
  and decoder for all its loops. It never clears the queue or swaps encoding
  while the person is watching. `LoopingPlayer.replaceAtNextLoop` is deprecated
  because an explicit source reset can interrupt rendering.


`RemotePhotoView` and `RemoteVideoView` accept `onReady` callbacks for
content-dependent onboarding. A photo reports readiness when its decoded
image appears; a video reports a visible poster or its first drawable frame.
Also check the pager's `isActive` and the feed's visibility: prefetched cells
can appear in the view hierarchy before they are the visible post. Loading,
empty and error states do not report content readiness.

## Building a photo and video feed app

The whole stack of a TikTok/Instagram-style app (Firehosy runs on exactly
this). Your app draws its own screens, buttons and colours; the SDK does
capture, editing, posting, location, the feed and the media views.

```swift
import ScaleMule

let app = ScaleMuleApp(config: config)
let social = SocialService(app: app), photos = PhotosService(app: app), videos = VideosService(app: app)

// 1. Capture and edit (ScaleMuleCapture, ScaleMuleMediaEditing).
let camera = CaptureController(maxVideoSeconds: 60)
CapturePreview(controller: camera)
var edit = VideoEdit(clips: camera.finishTake(), look: .vivid)

// 2. Where to say it was (ScaleMuleLocation): only the chosen public point leaves the phone.
let here = await LocationAccess.shared.freshLocation()
let choices = await PlaceResolver.shared.choices(for: here!)
let shared = choices.location(for: choices.defaultKind(settings))       // venue, city, spot or nil

// 3. Post in the background (ScaleMuleMediaQueue) and publish a MediaPost.
let publisher = MediaPostPublisher(social: social, tags: ["myapp-world"])
let queue = MediaUploadQueue(photos: photos, videos: videos) { upload in
    switch await publisher.publish(upload, authorName: MediaPostPublisher.authorName(for: user)) {
    case .success(let post): feed.insertOwnPost(post); return .success(())
    case .failure(let error): return .failure(.init(error.userFacingMessage))
    }
}
queue.restore()
queue.post(video: edit, attributes: MediaPostAttributes.make(caption: "Ocean Beach", location: shared),
           capture: CaptureLocation(here!))                             // the real spot stays private

// 4. The feed model: everyone's posts, yours, or nearby.
@StateObject var feed = SocialFeedModel()                               // pageSize 20, polls every 15 s
feed.attach(social: social, photos: photos, videos: videos, currentUserId: user.id) // opens on the saved first page
await feed.loadFeed()
feed.filter = .nearby                                                   // or .mine / .everyone
feed.startPolling()                                                     // feed.newItems → feed.showNewItems()
feed.setBlockedAuthors(blockedIds); feed.hideReported(post)
await feed.toggleLike(post); feed.likeCount(post); feed.isLiked(post)
await feed.block(post) { await blocks.block(post.authorId, by: user.id) }
if await feed.hideOwnPost(post) != nil { say("Hidden.", undo: { await feed.unhideOwnPost(post) }) }
if let deletion = await feed.deleteOwnPost(post) {                     // the post only, never its photo or video
    if let days = deletion.daysToRestore() { say("Deleted. You can restore it for \(days) days.") }
    else { say("Deleted.") }                                            // the author cannot bring it back
}

// 4a. "Hidden posts": the posts the person hid, Unhide and Delete.
@StateObject var hidden = HiddenPostsModel()
hidden.attach(social: social, currentUserId: user.id)
hidden.onUnhidden = { feed.showRestored($0) }                           // back in the feed, in its place
await hidden.load()                                                     // hidden.items: post, hiddenAt
await hidden.unhide(item)                                               // gone from the list at once; back with hidden.errorMessage if refused
await hidden.delete(item)                                               // same; the answer says whether the author can restore

// 4b. "Recently deleted", for an app whose authors restore: the days each post has left, Restore.
@StateObject var deleted = RecentlyDeletedModel()
deleted.attach(social: social, currentUserId: user.id)
deleted.onRestored = { feed.showRestored($0) }                          // back in the feed, in its place
await deleted.load()                                                    // deleted.items: post, restorableUntil, daysLeft()
await deleted.restore(item)                                             // gone at once; back with deleted.errorMessage if refused

// 5. Draw the media, then apply the product's controls.
MediaPostFeedPager(items: feed.items, activeID: $activeId, photos: photos, videos: videos,
                   onNearEnd: { Task { await feed.loadMore() } },
                   onRefresh: { await feed.refresh() }) { post, active in
    MediaPostSurface(post: post, isActive: active, photos: photos, videos: videos)
        .overlay(alignment: .topLeading) {
            ProfileAvatarView(url: avatarURL, name: post.authorName, background: .mint, foreground: .black)
        }
}

// 6. Profiles (ScaleMuleProfiles): authors' names and photos, cached.
let people = PublicProfiles(app: app)
let avatarURL = post.isMine ? user.avatarURL : await people.profile(post.authorId)?.avatarURL
```

- `MediaPost` reads any Social post whose first media id is a photo or a
  video, with the metadata keys in `MediaPost.Keys` (`kind`, `author_name`,
  `place`, `width`, `height`, `caption`, `duration`). Posts from before post
  locations (only `place` in metadata) still read; coordinates in metadata
  are never used. It is `Codable` for saved copies.
- `MediaPostPublisher` never puts coordinates in metadata: the location goes
  in the post's `location` (Social snaps it to its precision) and its label in
  `place` for older readers.
- `SocialFeedModel`: a load replaced by a newer one (another filter) never
  overwrites it; likes start from the server's `liked_by_me` and a 409 counts
  as already liked; `showFixed(_:)` shows sample posts for previews and UI
  tests. Its "Nearby" errors are `nearbyProblemMessage`.
- `RemotePhotoView` starts from the memory cache (no spinner for a preloaded
  photo), shows "Checking photo…" during the safety check and "Tap to try
  again" after a failure; it fetches 1080 (upright) or 1600 (wide). Its
  `loader` replaces the network for previews and UI tests.
- `RemoteVideoView` plays while `isActive`, pauses on tap and remembers the
  mute button (`muteKey`). Both views are neutral (white on black); text is
  in `labels`. `ProfileAvatarView` takes your colours and font.
- `deleteOwnPost` deletes the post and nothing else. Social hides it at once
  and keeps it, with its comments, likes, photo and video, for as many days as
  the app decided (30 unless it set something else; `PostDeletion.restorableUntil`
  says until when). After that Social removes the post for good and has its
  photo and video deleted in ScaleMule Photos and Video (unless another post
  of the author uses them); an app that keeps deleted posts for 0 days gets
  that right away. Never delete a post's media from the app
  (`PhotosService.delete`, `VideosService.delete`): a restored post would
  come back without its picture. A deleted video's copies on this phone are
  dropped; a failure keeps the post in the feed and sets `error`.
- Hide is not delete. `SocialService.hidePost(id:)` takes a post away from
  everyone, its author's own page and feed included, for as long as the
  author likes; `unhidePost(id:)` brings it back with its comments, likes,
  photo and video, and `hiddenPosts()` lists them (most recently hidden
  first). A hidden post has no end date. `HiddenPostsModel` is the list for a
  screen, with Unhide and Delete (each takes the post out at once and puts it
  back if the server refuses); `SocialFeedModel.hideOwnPost` and
  `unhideOwnPost` are the post menu's Hide and its Undo. An app that turned
  hiding off answers 403 with a sentence for the person.
- Whether a deleted post can come back is the app's rule, said with every
  delete (`PostDeletion.restorableBy`). Where it is `.team` or `.nobody` the
  post is gone for its author: say so before asking, show no way back
  (`daysToRestore()` is nil), and `deletedPosts()` lists nothing for them.
- `SocialService.deletedPosts()` lists the person's deleted posts that are
  still kept, `restorePost(id:)` brings one back. `RecentlyDeletedModel` is
  the list for a screen: it follows the app's rule (`canRestore` is false
  where only the app's team, or nobody, restores), removes a restored post at
  once and puts it back if the server refuses, and drops a post whose time
  ran out (410 `RESTORE_WINDOW_EXPIRED`, or 404). `SocialFeedModel.showRestored`
  puts a restored post back in the feed; `removeDeleted(postId:)` takes out a
  post another screen deleted.

## Usage analytics for photos and videos

Every app built on the SDK reports how its media is used, with no extra code:

- **Video** (`VideoPlaybackModel`, or `PlaybackAnalytics` for a custom
  player): `play` at the first frame (time to first frame, starting
  quality), `heartbeat` every 10 s, `buffer` after each stall, `complete` at
  each loop, `pause` on pause or leaving, `error`. Running totals: watched
  seconds, watch-through, rebuffer ratio, quality switches, dropped frames,
  bandwidth and segment load time, connection type. They appear in the
  ScaleMule dashboard's Video analytics (views, completions, watch time,
  quality of experience). Turn off with `PlaybackAnalytics.isEnabled = false`.
- **Posts and photos** (`SocialFeedModel`): call `setActivePost(id)` from
  `FeedPager`'s active post. A post seen for a second counts one view in
  ScaleMule Social (total and unique viewers per post); leaving it records
  `feed.post_view` with how long it was on screen. `trackAction("open" |
  "share" | "save", post)` records actions; `flushAnalytics()` when the app
  goes to the background.
- `AnalyticsEvents` sends any other product event to ScaleMule Analytics.

## Push notifications on iOS

`ScaleMulePush` (also exported by `ScaleMule`) handles Apple's permission
prompt, APNs registration, ScaleMule device registration, foreground alerts,
sound and badges. Apps use the same SDK module; no Apple signing key belongs
in the application or SDK.

Create `PushNotifications(app: app)` once alongside your auth service. In a
SwiftUI app, use `@UIApplicationDelegateAdaptor(ScaleMulePushAppDelegate.self)`
and assign `appDelegate.pushNotifications = push` in the root's `onAppear`.
An app with its own delegate instead forwards `didRegister...deviceToken`
to `push.didRegister(deviceToken:)`, forwards the failure callback, and calls
`push.install()` early. The controller owns the notification-center delegate;
apps that already have one should explicitly forward its notification callbacks.

```swift
// Only after the person taps your Enable notifications button:
let allowed = await push.requestAuthorization() // alerts + badge + sound
// When the app becomes active or returns from iOS Settings:
await push.refresh() // no new permission prompt
// Before auth.logout() or permanent account deletion revokes the session:
await push.deactivateBeforeSignOut()
// If deletion fails and the same account remains signed in:
await push.resume()
```

Use `push.setEnabled(false)` for the device's off switch. Re-enabling restores
the server preference as well as registering with Apple. Observe `permission`,
`isEnabled`, `isRegistered`, `isWorking` and `lastError` for your settings UI.
The SDK observes auth changes, uses the user's session, and replaces previous
account bindings on this device. It never logs or persists the APNs token.
Only the server registration ID and local opt-in are retained. Failed cleanup
is surfaced; OS registration stops immediately. Delivery must also respect
server preferences and marketing consent. No broadcast or marketing opt-in is
created by calling the SDK.

Set `onNotificationTap` for app navigation. Cold-start taps wait for auth;
payloads with a different `recipient_user_id` are ignored. Payload URLs are
never opened automatically. Foreground presentation defaults to banner, list,
badge and sound; iOS permission, Focus and sound settings still apply. Call
`clearBadge()` when your app considers notifications seen; that does not mark
server inbox records read. Notifications are cleared from the device on logout.

Quiet hours are a server-enforced preference exposed by the SDK:

```swift
let push = PushNotifications(app: app, defaultQuietHours: .overnight)
// After authentication/registration, observe push.quietHours and its loading/error state.
await push.setQuietHours(PushQuietHours(startMinutes: 22 * 60, endMinutes: 8 * 60))
```

`.overnight` defaults to 22:00–08:00 only if the user has no saved preferences;
re-registering never overwrites a schedule or opt-out. A nil `timeZoneIdentifier`
follows each receiving device. A named IANA zone fixes the schedule to that zone.
`PushService.preferences()` and `setQuietHours(_:)` provide the lower-level APIs.
Use `quietHours.isQuiet()` for local presentation; the server decides delivery.

Continue calling `push.refresh()` when the app becomes active. Registration sends
`TimeZone.autoupdatingCurrent.identifier`, and the installed manager also refreshes
on system timezone changes. Travel is known once the device reconnects; no location
permission is needed. The server rechecks the latest timezone, schedule, opt-outs
and unread state before releasing queued pushes. Routine alerts wait; explicitly
urgent `alert` messages and silent updates follow their existing delivery policy.
Quiet hours do not replace the person's iOS Focus or sound settings.

Enable Push Notifications on the app's Apple App ID and signed target. Keep
the `aps-environment` entitlement consistent with its provisioning profile.
For the application's external ScaleMule vault, configure
`communication/push/apns` with `p8_key_base64`, `key_id`, `team_id`, `bundle_id`
and `is_production`. Development-signed builds use sandbox; TestFlight/App Store
use production. Check the signed archive, not just the source entitlement.

Send from a trusted server or the ScaleMule dashboard. The communication API's
`sound: "default"` requests the standard sound; `sound: ""` omits sound.
`badge: 3` sets an absolute count; `badge: 0` clears it. Custom sound filenames
must refer to a sound actually bundled with the app. This module does not
expose a mobile API for broadcasting or storing provider credentials.

The push resource bundle includes a privacy manifest for its own UserDefaults
usage and device/user identifiers. App privacy disclosures must also cover
the host app, backend and any other SDKs. Verify real background delivery,
sound, badge changes, permission denial and account cleanup on a signed device
before shipping; payload/unit tests are not proof of APNs delivery.

## Auth Credential Model

ScaleMule uses a multi-credential system, not a single bearer token:

- **Session token** — always present after login
- **Access token** (optional JWT) — only when refresh tokens are enabled
- **Refresh token** (optional) — only when refresh tokens are enabled

The SDK handles credential strategy per-endpoint automatically.

## License

MIT

## Server-managed inline placements

For a publisher using ScaleMule Flags, declare the placement once. Bind it to a
JSON flag in the publisher's own project. Give the app only the publishable key.
The standard network-only integration below still takes just a public property ID.

```swift
let slot = TapCactusSlot(publishableKey: key, flag: flagKey, placement: screen,
                         artworkHosts: approvedHosts)
let fill = await slot.load(
    reusing: previous,
    allowNetwork: { publisherAllowsThisGrant() },
    allowHouseCounts: { publisherAllowsHouseCounts() }
)
```

Render a non-nil fill with its ID as the SwiftUI identity. Use
`TapCactusHouseCard` for `.house` and `TapCactusPlacementView` for `.network`.
Call `fill.hide()` when requested, dismiss the card and provide a report path.
Recheck on entry and foregrounding. On a visible screen, wait `fill.refreshDelay`
(30–60 seconds) or 60 seconds for no fill. Cancel the task when leaving.
Never insert a placeholder or fall back from failed network delivery to a house ad.

For a remotely managed screen, retain one slot and await `slot.refreshPolicy()`
before requesting placements, on return and periodically while active. A true
result retires earlier presentations, including any prepared invitations. Clear
them and re-evaluate the screen. Read `slot.inlineMode` after refreshing. Version
2 accepts an optional `inlineMode` of `automatic` (the default, card with
publisher-defined fallback), `rewarded`, `playable` or `off`. Only automatic
loads a card. An invitation requires the corresponding entry in `opportunities`,
a ready result from `prepare` and a deliberate player action. Leave the space
out while unavailable. Full-screen transitions have their own opportunity keys.
An inline choice never grants reporting permission or resets a frequency limit.

Set the global default to `{"version":1,"mode":"off"}`. A production override
has a version, bundle ID in `bundle`, the declared `placement` and one mode.
Disable the flag for an immediate server stop. An already visible card goes away
on the next check. Disabled evaluations are rejected even when they still include
the last override. Scope the flag to this app and placement and do not send user attributes.

* Version 1 `house` requires a reviewed, unpaid App Store card under `house`. Supply
  `id`, `creative` (lowercase alphanumeric, hyphen or underscore, at most 64 characters),
  `advertiser`, `title`, `message`, numeric `storeID`, `explanation`, and a versioned
  `image` URL. HTTPS, approved host, no redirects or query, square PNG, JPEG or
  WebP, 76–4096 pixels and at most 1 MiB. Keep the campaign ID stable across
  edits so a user's hide survives a creative change. There is no auction or billing.
* Version 2 `network` requires `measure: true`, the reviewed TapCactus iOS
  property UUID in `property` and `space` equal to `feed_card`. The planner can
  select a text, illustrated or video card. Disable the flag before a rollout
  if older clients must stop showing the previous card. They reject version 2.
  The original house-only overload does not request network inventory.
  An optional approved `house` card can appear when the network permission
  is absent. A failed or empty planner response removes the slot.
* Capture the local permission grant at the start of the task. Check that the
  same grant is still valid in both closures. When a choice changes, cancel
  the task, discard saved fills and start over. The grant stays on the phone.
  Keep a user's gameplay analytics preference independent of ad reporting.
  In debug or simulator builds, set `TAPCACTUS_TEST_DEVICE` to a registered
  test code for a preview. Those builds reject commercial responses.
* Verify publisher access, destination policies, privacy disclosures and
  inventory before enabling network delivery. A flag cannot register an app.
* `off`, no response, invalid content, an unavailable image or no inventory render nothing.

For a house card, `measure: true` and host permission are both required.
ScaleMule Analytics custom metrics use `tapcactus_house_` followed by
`shown`, `viewed`, `tap` or `hidden`. Debug and Simulator use `tapcactus_preview_`.
The dimensions are placement, campaign and creative. No gameplay or identity fields.
A view requires at least half of the card for a continuous second. Reusing an
unchanged house fill avoids repeat counts. These counters are best effort,
suitable for aggregate reporting, not billing or install attribution.

## Ads in an app (TapCactusKit)

`TapCactusKit` shows TapCactus ads in an app. It stands alone: it needs no ScaleMule account, API key or
`ScaleMule.configure`, only the app's own id, which TapCactus shows under Publishers once the app is approved.

```swift
import TapCactusKit

let ads = TapCactus(app: "…")

ScrollView {
    LazyVStack {
        ForEach(items.prefix(6)) { ItemRow($0) }
        TapCactusAdSlot("feed_card", screen: "feed", from: ads)
        ForEach(items.dropFirst(6)) { ItemRow($0) }
    }
}
```

- **A space has no height until it has an ad**, and none without a connection. It asks once and keeps its ad.
  Only an ad with a daily limit is asked for again when the space comes back into sight.
- **In a `List`** every row has a height of its own, so make the row only when there is an ad:
  `.task { ad = await ads.ads(for: ["feed_card"], screen: "feed")["feed_card"] }` on the list, and
  `if let ad { TapCactusAdCard(ad, from: ads) { self.ad = nil } }` between the items.
- **Several spaces on one screen:** call `await ads.ads(for: ["feed_card", "detail"], screen: "feed")` once and
  draw each with `TapCactusAdCard`, so that one advertiser is not shown twice.
- **Test ads:** add your phone under Publishers, Placements, and pass its code as `testing:` in a build for that
  phone. Test ads are never counted. Leave the code out of a release: with it an app shows test ads only.
- **What counts:** an ad is seen when half of it was on the screen for one second without a break, in the app in
  front and not under a sheet. Do not lay a bar or a button of the app over an ad: the kit cannot see that. A tap opens the advertiser's page outside the app and counts only for an ad that was shown.
- **An ad for another iPhone app** opens the App Store's own sheet inside your app (iOS 16.1 and later). Apple can then tell
  TapCactus, days later, that the app was installed from an ad in yours; it says nothing about the person. For that your app's
  Info.plist lists TapCactus under `SKAdNetworkItems`: Publishers in TapCactus shows the lines to add once Apple has registered it.
  Until then, and when the sheet cannot show the app, the ad opens its page outside the app.
- **Video:** an ad may have a video of up to 30 seconds. The card plays it once, without sound, while at least half of it
  is in sight, with a button to pause it, and streams it only then. It does not start by itself where the person
  asked for less motion or turned off videos that start by themselves, and never loads in Low Data Mode. Then, and when
  it cannot be played, the ad's picture shows instead; an ad with a video always has one. So that it does not stop the person's music, the kit sets the audio session to `.ambient` when the
  app has left it at the system's own `.soloAmbient`.
- **About this ad:** the card's menu opens “Why this ad?” inside the app, alongside Hide and Report.
  It shows the advertiser and the request context for this placement, including device type and daily limits.
  Use only fixed screen and placement names suitable for display. Never send a person's name, account ID,
  search query or other private information as a screen name. Recheck the explanation whenever selection inputs change.
- **Your own drawing:** `TapCactusAd` holds the words, pictures, video and label, and the SDK views `TapCactusAdCard` and
  `TapCactusPlacementView` handle viewability and counted links. Always show the label.
- **Privacy:** the kit sends the app's id, the names of the screen and space, "iphone" or "ipad", and what happened
  to the ad, and says "TapCactusKit (iPhone)" in place of the app's version and the system's. No advertising id,
  device id, cookie or account, and no tracking permission is needed. For an ad limited to so many times a day for
  one person, the kit keeps the day's count in a small file among the app's caches, and names that ad in the next
  request so that it is left out; it says nothing about the person. Its privacy manifest declares Advertising Data, not linked and not used for tracking: say
  the same in the App Store privacy answers.

### Preparing one placement for the next screen

Use the standalone `TapCactusKit` product for SwiftUI. None of the other ScaleMule
products require it. Choose a fixed placement at the publisher and keep the format
under the app's control. A creative cannot turn a small slot into a popup.

- Create one `TapCactusPlacement(client: ads, space: "today_after_puzzles", screen: "today")`
  on the main actor during an eligible pause. Keep it in the view model.
- Call `prepare(.compact)` or `prepare(.illustrated)` once. The preparation budget
  defaults to 600 ms, with an upper bound of two seconds. A prepared ad expires after 30 seconds.
- At navigation call `take()` synchronously. Render `TapCactusPlacementView` only
  for a non-nil presentation. Put any spacing and dividers in that conditional too.
  Do not wait, refresh, or insert a late answer. Cancel if the user leaves or backgrounds the app.
- Removing the presentation on hide is the publisher's responsibility. Handle a failed
  complaint using the publisher's support channel. Keep preview actions local.
- A successful live take reserves one opportunity per app, origin and space for the
  process and local day, even if nobody scrolls to it. Actual visibility is measured separately.
  Keep the same presentation identity until removed and use `.id(item.id)` when swapping items.

The other layouts are `.banner` for a short message, `.rectangle` for an article,
`.feed` for larger art, `.app` for app discovery, `.video` for a muted, tap-to-play
movie and `.offer` inside a publisher-opened `TapCactusOfferSheet`. The SDK requires
media appropriate to the layout and does not convert an incompatible response into text.
The current live app creative supports a logo and one main picture. A local preview can
also show up to three screenshots. The separate `TapCactusRelevancePicker` writes a local
selection only.

For an offline walkthrough, use `TapCactusPresentation.preview` with bundled images and
an optional file URL. It has no ad client and cannot open a counted link. To exercise timing,
use `TapCactusPlacement(previewSpace:)` and call `preparePreview` with a closure returning
that presentation. A configured test phone is a different mode that does reach the service.
Replies missing the test flag are rejected on test phones.

## Digital gifting with StoreKit

Configure Catalog, Money Pricing, restricted Money Assets wallets and the app's
Apple products/server key first. The feature is disabled until configured.
Use the existing authenticated `ScaleMuleApp`; never embed an Apple private key
or an internal platform credential.

```swift
import ScaleMuleCommerce

// Keep these @MainActor objects alive for the signed-in session.
let commerce = CommerceService(app: app)
let purchases = AppleGiftStore(commerce: commerce)
let delivery = GiftDeliveryStore(commerce: commerce)

// After authentication, without blocking the app's first content load:
await purchases.start()
await delivery.start(userID: signedInUserID)

// Present from a deliberate user action:
GiftPickerView(store: purchases, delivery: delivery,
    recipientID: authorUserID, recipientName: authorDisplayName,
    contextType: "social_post", contextID: postID)
// Keep a catalog entry visible even on the user's own posts and from Settings.
// The host supplies real, authorized public identities and excludes self/blocks.
GiftPickerView(store: purchases, delivery: delivery, loadRecipients: {
    GiftRecipient.eligible(try await loadSocialRecipients(), currentUserID: signedInUserID)
})
CommerceWalletView(store: purchases)

// Tell the receiver. Refresh once `purchases.environment` is known and on
// every return to the foreground; present the arrival once, then mark it seen.
let received = ReceivedGiftsModel(commerce: commerce)
received.start(userID: signedInUserID)
await received.refresh(environment: environment)
if !received.unseen.isEmpty {
    let presented = received.unseen
    GiftArrivalView(gifts: presented, person: { await publicIdentity($0) }, seeAll: showReceivedGifts)
    // on dismiss: received.markSeen(giftIDs: presented.map(\.id))
}
ReceivedGiftsView(model: received, person: { await publicIdentity($0) })

// Brand every gift and credit screen once, on an ancestor of the views above.
// `onAccent` is the text color on accent buttons: a light accent needs a dark one.
.giftTheme(GiftTheme(accent: brandMint, onAccent: brandEvergreen))

// Foreground recovery:
await purchases.retryUnfinished()
await delivery.retryPending()

// Logout/account switch:
purchases.stop()
delivery.stop()
received.stop()
```

`AppleGiftStore` derives Production/Sandbox from Apple's verified app transaction
or a verified purchase with matching durable server fulfillment,
uses the server-issued `appAccountToken`, displays StoreKit's localized price,
and finishes a purchase only after matching durable server fulfillment. Pending
approval and cancellation grant nothing. Local Xcode StoreKit receipts cannot
fund server wallets; use Apple Sandbox/TestFlight for an integration test.

`GiftDeliveryStore` persists each operation before sending. An uncertain response
keeps the same operation for retry after relaunch. Do not create a new operation
for the same intended gift. The queue is partitioned by app key and user; stop
both stores before switching identities. App key rotation requires recovering
any old queue before dropping the old namespace.

An unavailable app-download receipt no longer blocks catalog browsing or the
normal StoreKit purchase sheet. `catalogProducts()` browses the production catalog
until Apple identifies the environment; this read-only choice never selects a
wallet or authorizes sending a gift. Balances and owned gifts wait for a verified
environment. Hosts should expose the shop based on Catalog configuration, not
on whether Apple has already verified the app receipt.

When the app receipt is unavailable, the SDK checks both purchase contexts and
offers only packs enabled with identical credit quantities in both environments,
with the same app, currency and account-token binding. `Product.purchase` can then
perform Apple's normal authentication. An explicitly unverified receipt or local
StoreKit environment still blocks checkout. Verified purchase transactions are
bound to the app/account and independently verified by the server before delivery;
test money never becomes production money. If either environment is disabled,
Apple must identify the environment before checkout can be enabled.

`needsAppStoreConnection` stays true until verification succeeds. The wallet offers
an optional **Check Apple account** action for existing balances. Custom views
must call `connectToAppStore()` only after an explicit tap: Apple's
`AppTransaction.refresh()` may display its sign-in sheet. Automatic `start()`
never invokes that prompt. Product-loading failures remain retryable. Xcode and
TestFlight installations still use Apple's testing environment; publication uses
production. A server flag cannot change an installation's signing/distribution.

`ReceivedGiftsView` pages through the full history and supports pull-to-refresh.
Custom collection views can use `hasMore`, `isLoading`, `errorMessage` and
`loadMore()`. A failed refresh preserves the last loaded collection. Acknowledge
the IDs captured when presenting an arrival, so a later gift stays unread.
Refresh on a matching `PushNotifications.onForegroundNotification`, on a tap,
and on foreground resume. If notification permission is off, a bounded refresh
while active can keep the collection current; stop it in the background.

`CommerceService` is usable without the provided views. The shared views inherit
your app tint, keep artwork visible, and offer optional muted MP4 gift animation
with Reduced Motion support. Owned gifts do not have monetary redemption value.
Inventory confirms receipt; this module does not itself send gift push messages.

### Durable notification Inbox and badge policy

`NotificationInboxService(app:)` reads `/v1/communication/notifications`, gets the unread
count, and marks an individual item or the whole Inbox read using the signed-in
session. `NotificationInboxModel` supplies published items, pagination, unread
count, loading/error states and optional polling. Attach it with the signed-in
user ID; reset it at sign-out. In-flight responses from an earlier account are
ignored. Load/refresh do not mark anything read. Call `markRead(id:)` only when
an item is viewed or its push is tapped; failures retain its unread state.
For an Activity screen that acknowledges updates on entry, call `markAllRead()`
once when it becomes visible (or from Mark all as read). This clears the whole
server backlog, including unloaded pages, while retaining browsable history.
It does not change chat read receipts. `isMarkingAllRead` supports progress UI.
First-page refreshes retain earlier pages, and responses started before a bulk
acknowledgement are refetched to avoid reviving stale unread rows.

The OS icon and the Inbox are independent. `push.clearBadge()` sets only the
home-screen icon to zero. `push.setBadgeCount(count)` sets an absolute,
nonnegative count and reports success. Neither method marks messages or Inbox
items read. An app that clears on activation should omit `.badge` from
`foregroundPresentationOptions` and refresh its Inbox on foreground delivery.
A general push should navigate to its Inbox content, not an unrelated feed.

On the server, a direct push for a registered user creates one durable item per
send/user, shared across their devices. Its `notification_id` travels with the
push. Apple alerts for durable items default to the current unread notification
count; native events with separate read state use an attention badge. Explicit
server `badge` values (including `0`) take precedence. Badge permission, sound
preferences and Focus remain controlled by iOS. None of this is an aggregate
read count across separate chat, social and gift stores.

### Gift tray caching

`AppleGiftStore.catalogProducts()` coalesces requests and caches catalogue pages
for five minutes, scoped to the store (tenant/session), environment and cursor.
`GiftPickerView` renders a fresh cached first page immediately. Call `stop()` on
sign-out as with transaction handling; this clears catalogue pages and prevents
in-flight requests from repopulating them. Checkout reconnection retains the
catalogue. Balance and delivery calls remain uncached, and the server validates
expected price and availability when sending a gift.

Gift artwork loads on demand, with at most three downloads/decodes at once and
ImageIO downsampling off the main thread (320 pixels for tiles, 960 for detail).
Decoded images use a 16 MB / 64-entry memory cache; transparent PNG thumbnails
use a 32 MB / 64-file disk cache. Artwork expires within 24 hours; shorter CDN
`max-age` and `no-store`/`no-cache` directives are respected. Memory warnings drop
decoded images. No catalogue or artwork prefetch is added to feed startup.

## Private game profiles

Use `ScaleMuleLeaderboard.LeaderboardIdentity` for generated public names,
contact validation and identifying the viewer's own row. The catalogue has
1,000 adjective/noun pairs, stable numeric suffixes, and 100 symbol/colour
avatars. It uses an opaque player ID, never an email or phone number.

`ScaleMuleProfiles.LeaderboardAvatarView(url:playerId:)` accepts only scanned
ScaleMule profile photo URLs; otherwise it shows that player's stable avatar.
`ProfilePhotoEditor` supplies the shared photo crop, pan, zoom and adjustments.
Its header moves the title above the actions when long labels or larger text
need more space. Use `ProfilePhotoEditorStyle.Shape.square` for tiled puzzle
pictures; circle and rounded-square profile/logo guides remain available.
Apps save only the explicitly chosen board name and optional team through
`LeaderboardService.updatePlayer`; do not copy the authentication name into it.
Sanitize public reads with `LeaderboardIdentity.shown(_:id:)` as well.

Use `LeaderboardSubmissionLedger(namespace:defaults:)` to scope a local
submission marker to the board, account and period. The server remains the
authority on first attempts and retries. Clear displayed profile/standing state
when the authenticated account changes.
## Foreground and conversion measurement

Create one `AppUsage` on the main actor per app. Use the same client as the
feed. The shared writer owns the session and delivery queue. Create it only
where analytics collection is enabled. Do not send test activity as traffic.

```swift
let usage = AppUsage(events: .shared(client: app.client))
```

- Call `usage.activate()` when the scene becomes active. It counts the first
  measured open once and each later activation. Call `usage.pause()` on
  inactive and background transitions. Await `usage.flush()` on background.
  Apps migrating an existing marker can instead use `resume()` and, only if
  it returns true, emit their own `app_viewed` with the `visit` field and
  `app_first_viewed` for a previously unmeasured installation.
- Call `usage.viewed("feed")` on a tab change. Use `presented(_:id:)` and
  `dismissed(id:)` with one stable ID for each overlay. The clock splits
  time at transitions and every 15 seconds. Gaps over 30 seconds are
  discarded. Foreground time is a measure of app visibility.
- Set `usage.userId` to the signed-in ScaleMule user's identifier on auth
  change and clear it at sign-out. Record successful outcomes with
  `usage.track("sign_up_completed", ["method": "apple"])` or other stable
  event names. Record pending and canceled actions separately. Do not include
  contact details, free text, access codes or content in properties.
- Pass an incoming URL to `AppCampaign(url:webHosts:appScheme:)`. Supply the
  app's allowed hosts and scheme. Hand the result to `usage.opened(_:)`.
  Only source, medium and an optional campaign are accepted on dedicated
  entry routes. Use a separate explicit source and medium for push taps.
  These events identify an observed referral, without install attribution.

The dashboard reads version 1 of this measurement contract. Open Engagement
and choose an ordered sequence of events starting with `app_first_viewed`.
The SDK retries persisted batches with stable keys. Release the matching
analytics migration and ingestion service before rolling out this version.
The queue holds at most 1,000 events per application and gateway. An invalid
event can be rejected. Delivery is not guaranteed across uninstall, queue
overflow or a process exit before persistence.

### Optional iOS install measurement for Meta

Link the separate `ScaleMuleInstallMeasurement` product only to an iOS app
that has chosen this integration. It uses Apple's StoreKit, AdSupport and
AppTrackingTransparency frameworks. Other SDK products have no dependency
on it. Credentials and dataset configuration stay on the ScaleMule server.

Keep one instance on the main actor. At each foreground activation use the
same installation marker that decides whether to emit `app_first_viewed`.
Keep that marker across app and SDK upgrades. Never mark the first use of
this feature as a new install.

```swift
import ScaleMuleInstallMeasurement

let installs = InstallMeasurement(client: app.client, distribution: .appStore)
await installs.activated(firstOpen: firstOpen, applicationOptIn: allowAdMeasurement)
```

Set the host's `NSUserTrackingUsageDescription` and review the tracking and
device ID disclosures before enabling. The host controls app-level consent.
The default leaves prompting to the host. To ask for ATT while the app is
active, pass `requestPermissionIfNeeded: true` only at an appropriate point.
Call again with `firstOpen: false` after a deferred decision. Opting out
clears pending local work. No identifier is read from AdSupport before
authorization. Only the attempt count, build and clocks persist locally
for up to five attempts on foreground activations within the first day.

The SDK requires a verified StoreKit app transaction, the production
ScaleMule gateway, and a physical device. The only tracking domain is
`measure.scalemule.com`. It must be provisioned before use. The install
request uses an ephemeral session without redirects or login tokens. Use `.sandbox` with a sandbox
transaction and a server test destination. Live installs require a release
build and an original App Store purchase on this build within the previous
day. This intentionally excludes some delayed first opens. A current
authorization and usable IDFA are required on each attempt. They let the
SDK send one install to ScaleMule's dedicated attribution endpoint without
placing the IDFA in general analytics. A ScaleMule receipt confirms storage.
Check Meta Test Events separately before running acquisition campaigns.

### Optional Apple Ads measurement

On production iOS devices, an app can call
`try await AppleAdsMeasurement.resolve()` close to its first measured open.
If a result has `fields`, send them through
`usage.track("apple_ads_attributed", fields)`. Persist completion at app
scope and bound any retries to the first day. Nil means no usable response.
A negative attribution with no fields is a completed check. Never fabricate
a paid source from a missing or negative response.

The [Apple attribution token](https://developer.apple.com/documentation/adservices/aaattribution/attributiontoken())
goes directly to Apple. The helper disables redirects and persistent URL
caching, excludes simulator and debug attempts, and returns a constrained
set of campaign fields for positive matches. Keep this optional integration
separate from Firebase automatic first-open collection. In apps using both,
initialize Firebase independently and send product analytics to ScaleMule.
Review privacy disclosures and test with a real eligible device install.


A single-client app can call `LedverySignInPreferences.application.arrival(url)` in
its existing universal-link handler and pass `preferences: .application` to the card.
Apps with an existing verified login history may supply `lastUsed` and preserve
their UI test identifier with `contactIdentifier`. The contact action receives
the matching enabled method. Only include Facebook after checking registration,
the callback and the application's ability to finish a Facebook system sheet.

### Daily picks and member reward progress

Use `EngagementService(app: app).dailyPick(locale:)` for the public daily pick. Resolve the optional listing through the published app directory. Decode `DailyRewardProgress` from the progress object returned by your authenticated backend. It is a view of confirmed play days. Only the backend can award a win, redeem an item or authorize a board color.

`StoreCampaign.link(appleID:consent:)` uses a plain App Store URL by default. Supply a reviewed shared campaign and explicit visitor permission to include campaign information. Never use a personal identifier or infer an install from a tap.

### Apple install attribution for an advertised iOS app

Use the separate `ScaleMuleAppleAttribution` product when the app owns its conversion values. Call `AppleInstallAttribution.activated()` when a scene first becomes active and on subsequent foreground transitions on iOS 16.1 or later. Use only one writer across the app and its SDKs. Provision the network's advertised app and confirm its conversion schema before running ads.

This conservative install-only schema requests fine value 0, coarse low, leaving the window open. StoreKit bridges the update to AdAttributionKit where supported. A verified production App Store purchase on the current original build within one day is required. This excludes upgrades, older purchases, late opens, debug, Simulator and TestFlight. A failed attempt may retry on a later foreground transition, up to three attempts per process. One local completion bit suppresses subsequent updates. No IDFA, login, event upload or purchase receipt leaves the app through this module.

Success means Apple accepted an update. Only eligible ad interactions can generate network postbacks. Reconcile network reports independently from App Store Connect downloads and ScaleMule product analytics. This component neither imports conversions into an ads account nor connects an ordinary website tap to an install. The optional identifier-based Meta product has separate permissions and setup.

### Measuring acquisition without assigning unverified credit

Keep first measured use, Apple conversion updates, partner delivery and paid attribution separate.
For an app with no verified individual channel, pass `AcquisitionRoute.none` to
`ProductActivity` or merge its `fields` into `AppUsage` metadata. Permission
for first-party analytics does not permit advertising. A new permission grant
may start a new measurement cohort. Never count it as an App Store install.

Use `AcquisitionRoute.diagnostic` only with a debug build flag and validated
per-app bindings. An absent or ambiguous selection closes both routes.
Use Firebase DebugView alone or the sandbox install client alone. Do not emit a
custom Firebase first_open. Do not combine server delivery with another
install sender for the same partner. The app must enforce the returned route.
The optional `InstallMeasurement.onIngress` callback distinguishes a recorded
ScaleMule request, a terminal rejection and an uncertain attempt. Count server
jobs by their stable event identity, never by callback count. Check destination
receipts separately. A receipt provides no evidence of an ad click.

Apps that own a conversion schema may retain one `AppleMilestones` instance
instead of calling `AppleInstallAttribution.activated()`. Call `record(.open)`
when active. Use `published()` for a successful publication or `record` with
catalog, checkout and verified purchase for the gifts schema. Disable competing
conversion-value writers. Updates carry only numeric and coarse values.

### Screen topics and diagnostics

Pass `topics: [.puzzles, .education]` to a client or slot for a puzzle screen.
Use at most four topics that describe the content. Never derive them from a
person's activity. Leave topics empty if the screen is general. A placement
must still pass the publisher's current permission check.

The optional `observer` closure runs on the main actor. It distinguishes a
disabled slot, denied request, test/live mismatch, no fill, invalid response,
HTTP failure and accepted or rejected reports. Keep diagnostics local.
An accepted report only indicates transport success. Ads verifies billable
events separately. For a live video the player reports start, quarters,
completion and playback failure once per showing. Test ads do not report.

### Optional full-screen spaces and estimated view revenue

Use a separate reviewed space named `interstitial` between activities or
`app_open` on a returning visitor's existing loading screen. Each uses the
native app feed creative contract. Neither name is created by default. A
`feed_card` response cannot take over the screen. Do not call these methods
on first launch, during gameplay or after normal content is visible.

Keep the instance on the main actor while the host prepares its own transition.
Use `load(video: true)` for a video with an approved poster. Call `show`
once at the permitted break and continue immediately if it returns false.
A loaded ad expires after 30 seconds. Cancel on navigation or withdrawal.

```swift
let interstitial = TapCactusFullScreen(client: ads, kind: .interstitial, screen: "results")
interstitial.load()
// On the later transition, from the visible view controller
if !interstitial.show(from: host, during: .betweenActivities,
                      onReportFailure: showReportError, onDismiss: continueToMenu) {
    continueToMenu()
}
```

The close button and accessibility escape are always available. The same
native creative, frequency limits, report menu and original destination
remain in use. No reward or click is issued for closing.

Pass `onRevenue` to the consent-aware client or managed slot to receive a
`TapCactusViewRevenue` after an accepted view. The amount is a provisional
publisher list-rate estimate in millionths of USD. Deduplicate downstream by
showing ID. A client suppresses repeats and stops sending callbacks once its
8,192-entry session limit is reached. Missing estimates are unknown. Never
issue a reward, bill, or payout using this value. The publisher statement
includes corrections and takes precedence. Test devices, owned placements,
click orders and install orders have no view estimate.
