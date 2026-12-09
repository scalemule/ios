# Community chat on iOS

Use the app’s normal ScaleMule client and signed-in user with the `ScaleMuleChat` product. Install `CommunityRoomView(room:app:userId:displayName:)` for one room or `CommunityDirectoryView(endpoint:app:userId:displayName:)` in a NavigationStack for a whole directory. Key the view by account and room so signing out discards the previous reader’s state. The host supplies public display names and can supply its existing block-list predicate. Community chat starts its own realtime subscription when the reader enters. A game can keep its puzzles entirely offline.

The directory is public HTTPS JSON with a `rooms` array. Each entry has an official room UUID, a stable slug and a display title. A channel’s server name is its exact slug. The app checks the UUID and public visibility against its own Chat service before showing the conversation. Keep a separate authenticated client for each owning application. Link to another app’s own HTTPS community page to move between tenants. Use `CommunityRoomWebLink(directory:slug:label:)` in satellite apps. It shows the link only when the owning directory publishes a same-origin HTTPS `webURL` for that room.

## Opening an official room

1. Sign in as the intended staff owner in the target application. Set the target application key and staff session through the local secret manager as `SCALEMULE_API_KEY` and `COMMUNITY_STAFF_SESSION`.
2. Run `python3 Tools/provision-community-room.py zenmath --environment dev --owner-email "$STAFF_EMAIL"` to check. Add `--create` to provision if absent. Use the production environment only for an approved staffed room. The tool checks the authenticated staff identity, public visibility, creator and owner role. It emits the verified channel UUID.
3. Set the game website’s `COMMUNITY_CHANNEL_ID` to that UUID. For the Bay Area network, configure `COMMUNITY_CHANNEL_IDS` as a JSON object mapping regional room slugs to their UUIDs in the network tenant. Its catalog comes from the publication registry.
4. Before public enrollment, use two signed-in QA accounts to check join, realtime receipt, reconnect, report delivery to the assigned queue, block, deletion and leave. Test suspension and the staff takedown flow. Review support contact, game age ratings, privacy disclosures and store submissions for the public-text feature.

Removing a directory entry stops discovery on the next refresh. Use server-side room permissions or suspension for an immediate shutdown. Device text filters reduce exposure. Enforcement against all clients requires platform-side moderation and responsive staff review.

## Ownership

| Community | Owning application | Public entry |
| --- | --- | --- |
| ZenMath and Daily Slider | Each game's own application | Game leaderboard and each game's /community page |
| Bay Area, local publications and Lazy Tensor Technology | Bay Area News Network | Network /community and /community/{slug} |
| Cars, homes, pets and Christmas | Network for the shared regional rooms | ZettaCar, ZettaHome, Bay Area Paw and Bay Area Christmas link to their network room when enabled |
| YouSnaps creator and fan messages | YouSnaps | YouSnaps private inbox |

Open rooms as moderation coverage and participation allow. Start with the two games and one regional discussion. Add a dedicated publication or topic room when there are recurring conversations and a named moderator. A future directory app can sign in to the regional application and link to the games. Daily puzzles are shared challenges. Synchronized turns or head-to-head scoring require a game-session protocol of their own.
