# Belfry for iPhone: notes for agents

Native SwiftUI client for a community's belfry (self-hosted community server). The protocol is in
[SPEC.md](SPEC.md) (platform-neutral; section 19 = the additions since milestone 1, written by
the Android app and ported here). The web chat (`village-app`, branch `belfry-chat`; also
`commonshub/collective-belfry` branch `chat-source`) is the reference implementation: read it,
don't guess. The Android app (opencollective/belfry-android) is a second reading. What is done:
[PARITY.md](PARITY.md). What the server must add: [SERVER-NEEDS.md](SERVER-NEEDS.md).

`vectors/` is the contract shared with Android: keep both repos' files identical (copy, don't
edit one side). SPEC.md differs from Android's only in the paragraph that opens section 19 and the (iOS) notes
that end 19.19, 19.20 and 19.26, the iOS-only 19.28 and 19.29, 19.30 (deleted and archived groups, written here 2026-11-16: Android has not got it yet), 19.34 / 19.35 (categories; deleting an empty channel, 2026-11-17), and 19.31 / 19.32 / 19.33 (five places, names, roles; the charter; e-mail threads in a channel, written here 2026-11-16; `vectors/charter.json` and `vectors/mailthreads.json` are ours: copy them to Android) (Android's 19.21 to 19.25 and 19.27 copied 2026-11-15; what the iPhone app does of them is in PARITY.md). `vectors/guestmode.json` and `vectors/readstate.json` are Android's.

## The panes version (branch `panes`, Xavier, 2026-12-24)
The app in the web's shape (`docs/panes.md` in open-belfry/chat): five places in the system's tab bar
(Today, Calendar, Messages, Groups, Town), each its own NavigationStack; a row with › pushes,
a sheet is only for something short. There is no ☰ and no drawer: what older notes
below say about them is history. All channels (`PanesUI.swift`) is pushed from Town's top left;
Contacts are never a place of their own (Xavier, 2026-12-31): people are listed where somebody is
chosen (a message, a group, an invite) and in a channel's Members; accounts, Me and
the belfry's settings are behind your picture. A list's search field is its first row
(`ListSearchField`), never the bar's.
**One look for the five places (Xavier, 2026-12-31: "Lot of inconsistencies").** Every place has
`placeBar` (`Tabs.swift`): its name at the left, the community with ⌄ under it, at most ONE button, your
picture; the same in Town with a chip picked. Filters are chips in `chipsBar`, which stay while the list
moves. Lists are `.plain`; a line starts at the words (`rowLine`); a conversation, a group or an event
opens without › (`opens`). What is made in Today, Calendar and Messages is made with the round plus
(`PlusSheet.swift`, EV-122): no ＋ or pen in their bars. Never a title of a place's own making.
Town (`TownUI.swift`): no chip picked (`selection == nil` on the phone) = `TownFeed`, every channel as
one conversation; a chip = that channel's own `ChannelView` under `TownChips`. Town has no field (Xavier,
2027-01-01: "Town square should use the new input"): the round plus writes, to the Town square or the picked
channel, with the app's one field in its card (`PlaceField`, same draft). What asks for a channel's field
where none is on screen goes through `PlusAsks`. A group, a conversation, a thread and a channel opened on
its own keep the field. Only town channels are Town's root: groups and events are pushed or open in their place.

## Layout

- `SPEC.md`: what a correct Belfry chat client does. Update it when behaviour changes; mark
  unknowns as open questions (section 18).
- `vectors/*.json`: shared test cases. Generated from the web chat's own code:
  `VILLAGE=~/agents/belfry/work/village-app node tools/vectors/build.mjs` (needs the village-app
  checkout with node_modules; `tools/vectors/gen.ts` defines the cases, `stubs/` replace its
  IndexedDB/relay modules). `channel-refs.json` and `push.json` come from `tools/vectors/channel-refs.mjs` / `push.mjs`
  (Android's; the web's nostr-tools). `nip44.json` is the official NIP-44 file (sha256 269ed0f6…5040).
- `Package.swift` → `Sources/BelfryCore`: everything that is not UI.
  - `Crypto/`: hex, HMAC/HKDF, ChaCha20, NIP-44 v2, BIP-340 + ECDH via swift-secp256k1 (P256K,
    pinned 0.23.2; only `Keys.swift` imports it: P256K and CryptoKit both define SHA256), bech32.
  - `Nostr/`: events (canonical serialization, ids), `Signer` protocol, `LocalSigner`.
  - `Model/Derive.swift`: port of `src/core/model.ts`. `Derive` is a **final class snapshot** of
    the log + `WorldContext` (me, domain, community admins, groups key, groups relay, belfry.json
    `agents`, whois `kinds`, pending outbox ids, time zone); every view is computed on first use
    and cached (lazy vars / per-group dictionaries; not thread-safe, the app reads it on the main
    actor). Groups, messages (author's latest edit, specials, event refs), reactions, threads,
    feed + `feedRows`, guests, pins, to-dos, drop links, inbox state, labels, extras, search.
    Extensions: `Events.swift` (calendar, rule B, tickets, my state, lists), `Proposals.swift`,
    `ChannelLine.swift` (the one line, pod shapes), `ChannelRefs.swift` (naddr references),
    `Access.swift` (guest / agent / inChannel / invite text), `People.swift` (tags, places),
    `GroupRoles.swift` (SPEC 19.29: stewards and check-ins from the groups key's 1985 labels,
    event roles, event days, `TicketScan` for scanned texts and event / ticket links).
    `Actions.swift` + `Actions2.swift` (+ `EventActions`): the events each action queues.
    `Text.swift`: hashtags, mentions, JS-like regex helper (`Rx`, UTF-16 offsets).
  - `Mail/`: mail-thread keys, MIME read/write. `Markdown/`: the subset as a tree + e-mail HTML.
  - `Outbox/`: outbox items, error classes, one flush pass (pure, tested).
  - `Net/`: discovery + PKCE sign-in (belfry.json revalidated with ETag), `NativeSignIn.swift`
    (SPEC 19.20: `MemberAddress`, the two signed calls, `NativeSignInFlow` over a `Vault`), `Relay`
    (URLSessionWebSocketTask, NIP-42), `BunkerSigner` (NIP-46), `SyncEngine` (relays,
    subscriptions, outbox, watchdog, NWPathMonitor), `Api.swift` (`BelfryAPI`: the belfry's HTTP
    API, NIP-98, `ApiError` with fixed messages per `error` code; `InviteLink`), `EventsApi.swift`.
  - `Crypto/Nip19.swift`: naddr encode / decode.
  - `Store/Database.swift`: SQLite (events, outbox, kv). `DM/`: gift wraps, `DirectMessages`.
- `Tests/BelfryCoreTests`: XCTest against `vectors/` (found via `#filePath`).
- `App/Sources`: the SwiftUI app. `AppModel` (state + actions; `+People`: joining, profiles,
  agents, sessions, follows, drop links; `+Events`). Views: `RootView` (sidebar, routing of sheets
  by `model.openProfile / openEvent / showEvents / messageAuthor / pendingInvite`), `ChannelView`
  (+ `PullDown` line and sheet, `MessageRow` + cards, `MessageActions` menu / delete / edit /
  mail reply, `Composer` with @ and # pickers and the ＋ menu, `ThreadView` + `ChannelSearch`),
  `ChannelDetails` (tabs + invite sheet), `PeopleUI` (profile, edit, Me, devices, save account),
  `SignInView` (address → six code boxes, `CodeBoxes` also used by the Join sheet: no length
  limit, digits via `NativeSignIn.next`; a failed connection keeps the digits + "Try again", only
  wrong / expired codes clear them; the browser as a second row; `AppModel+SignIn`),
  `JoinUI` (guest links signed in), `GuestUI` + `AppModel+Guest` (guest mode, SPEC 19.26: the
  loading screen, the guest bar, the Join sheet), `EventScreen` (the event: three-level header,
  Chat · Photos · People; `ChannelView(embedded: true)` is its chat), `Tickets` (my ticket's QR,
  the check-in screen, the card a ticket link opens), `GroupRoles` (`PersonRow`, "In <group>"
  on a profile), `AppModel+Checkin` (viewer block per event, attendees, check-in, /group-roles),
  `EventsUI` (forms, tickets, RSVP pieces, All events), `Kit` (BusyButton, ActionRow, PodShape, ChannelGlyph,
  Chip, `openChannel` environment). `project.yml` is the XcodeGen spec; the `.xcodeproj`,
  `App/Info.plist` and `App/Belfry.entitlements` are generated, not committed.
- `SERVER-NEEDS.md`: changes the belfry must make for this app (redirect URI, push…). This repo
  never touches the servers.

## Building (no Mac here: CI only)

This Linux box has no Xcode. Push and let GitHub Actions build (`gh run watch`, `gh run view
--log`, `gh run download <id> -n screenshots`):

- What a run does is decided from the changed files (the owner, 2026-11-18: the app job took an
  hour on every push; "only test what could likely be impacted"): the `plan` job runs
  `scripts/ci-plan.py`. **Keep its MAP current** (file → the screens and UI tests it can touch)
  when a screen moves to another file or a screenshot scenario is added; shared files (Kit, Theme,
  RootView, AppModel, the core) get a small smoke set.
- A push never runs every UI test (the lead, 2027-01-01): a change to `MenuShots.swift` runs the tests it
  changed. Before a build goes to the PUBLIC group all of them run once: `gh workflow run ci.yml --ref <branch>
  -f uitests=all` (split by `ci-plan.py`, 14 a job). A job cut by its time limit is "not run", never green.
- `core`: `swift test` on the xcode-27 runner (Xcode 27; macos-15 until 2026-12-15, when it gave no runner five times in a day), only when `Sources/`, `Tests/`,
  `vectors/` or the package changed. Core is Swift language mode 5.
- `sim` (xcode-27 runner, Xcode 27; the TestFlight job too, Apple requires the iOS 27 SDK from April 2027): boots the simulator, `xcodegen generate`, `xcodebuild …
  build-for-testing` (the simulator boots meanwhile), then `scripts/screenshots.sh` with `SHOTS`
  (a regex on the screen names, "all", "none"), `SHARD` (i/n), `UITESTS` (names, "all", "none")
  and `UIMODES`. The script only lists the screens; `scripts/shots.py` captures them: one launch
  per screen (after one warm-up launch), its dark picture by switching the appearance without
  launching again, a fixed 6 s per launch (ending the wait on a still frame took unfinished screens). The UI tests (`App/UITests/MenuShots.swift`)
  tap what only a touch opens and write their own PNGs. Artifacts `screenshots-<part>`, merged into
  `screenshots`. A branch: `gh workflow run ci.yml --ref <branch>` (optionally `-f shots='invite.*'
  -f uitests='testTodoAssign'`).
- **No full suite** (Xavier, 2026-11-24: "Stop this full screenshot on iOS and android. It takes too
  long. Remove that from the process."): no trigger takes every screen (no tag, no version change,
  no input; `shots=all` asks for nothing). A run holds only the screens its change touched; take
  others only when a reviewer or Xavier needs them (`-f shots='…'`). belfry.sh/ios/screenshots is no
  longer kept up to date.
- Keep expressions small: Xcode 26 gives up type-checking long `+` chains of optional strings (move
  them into functions).
- `testflight`: on main, **after the core tests only** (it no longer waits for screenshots or UI
  tests: its own archive is the compile check; the owner, 2026-11-18), and only when these repository secrets exist (Xavier adds them):
  `APPLE_TEAM_ID`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (App Store Connect API key with
  App Manager or Admin role; contents of the .p8). Signing is automatic through the API key
  (`-allowProvisioningUpdates`); the app record `sh.belfry.app` must exist in App Store Connect.

Demo mode: launch argument `-demo` (or "Try the demo" on the sign-in screen) seeds a made-up
community on the device (`App/Sources/Demo.swift`: edits, a pin, to-dos, a closed pod, a
proposal under vote, two Belfry events, a channel reference, an announcement, guests and an
agent), local-only. `-screen <name>` opens a screen for the screenshot job (`scripts/
screenshots.sh` lists them: feed, thread, details, invite, messages, conversation, mail, search,
channels, pulldown, menu, delete, edit, threadscreen, chsearch, add, pod, proposal, event,
profile, editprofile, me, members, todos, files, events, eventhost, eventform, and since
2026-11-15 composer, drawer, pullfull, mentions, group, requests, log, settings; and event (the
event screen at half), eventup, eventfull, eventphotos, eventpeople, ticket, checkin (with a
result card), checkincard (a ticket link opened), eventrole (a profile with "In Repair café"),
membersinvite; and since 2026-11-16 groupcards (the cards of a deleted and an archived group),
groupdeleted, grouparchived, archivedlist; and since 2026-11-16 home, calendar, groups, groupsall,
create, town, towndrawer, mytodos, charter, whoagreed, agreement, myprofile, addagent, meplace;
`-guest home|calendar|drawer|apply` for a guest's places; and since 2026-11-17 homedrawer,
settingschannels, chsettings, pinned, membersinvitech, pullemptyclosed, and `-member` (Sam is
not a belfry admin; the screenshot script's `member-<screen>`)). In the demo Sam is an admin of the belfry (settings, roles, requests show), and
the steward of today's Repair café (Dev hosts, Emma co-hosts; two ticket types; Sam holds a
Volunteer ticket; Ana and Ben checked in; photos drawn on the device by `DemoPictures`). `-join` (no
`-demo`) opens a demo guest link signed out (the loading screen, then guest mode). `-guest
opening|feed|join|code` shows guest mode's screens (the loading screen; #general read as a
guest; the Join sheet; its code step), demo code 123456. `-signin code` / `-signin older`
show the sign-in's code screen / the older-belfry state with made-up values (nothing is sent).

## Offline first (the owner, 2026-11-15: "cache everything locally… opening any channel should be instant")

- Every Nostr event is kept in SQLite (no cap today; if one is ever needed: the newest 5 000 per
  group, and always the replaceable / state events 0, 39000–39003, 9000–9009, 30078, 1985 still
  referenced, events and proposals; never outbox items or my unsent work). Decrypted DMs are
  stored once (`dm-items`, `dm-seen` saved every 20 as it goes): a known gift wrap never goes to
  the signer again (`OfflineFirstTests`).
- A channel, a thread, Messages and a conversation draw from the local log in the same frame as
  the tap: no spinner, no relay, signer, discovery or HTTP call on that path. Cold start reads
  belfry.json, roles, membership, read state from their stored copies and refreshes them in the
  background; it reopens the last screen (`belfry-last-screen`, per account).
- `Derive` caches per snapshot (feed rows, messages, reactions, threads…) and a new snapshot
  carries the untouched channels' views (`carry`, SPEC 19.22); regexes are compiled once (`Rx`).
  `PerformanceTests` (≈ 20 000 events) has the budgets and prints `perf:` lines (debug and
  release builds in CI): keep them passing.
- Pictures go through `CachedImage` (memory, then Caches/images, then the network once); sizes
  from imeta `dim` so nothing jumps. URLCache has 512 MB on disk.
- Subscriptions ask `since` the newest stored event (minus an hour); opening a channel never
  fetches.

## UI rules (the owner's, not negotiable)

- Every button locks the moment it is tapped and shows progress until its work is done: use
  `BusyButton` / `ActionButtonRow` (Kit.swift), never a bare `Button { Task { … } }` for work.
  A double tap never sends twice.
- Menus are lists with an icon per row. Since 2026-11-15 (the owner, after the first TestFlight:
  "compare with iMessage or WhatsApp… they don't feel native") they are the system's own: the
  composer's ＋ is a `Menu` of `Label`s, a held message opens `.contextMenu` (`MessageMenu`:
  quick reactions in a `ControlGroup`, then the web's message menu); the full sheet list
  (`MessageActions`) stays for "More reactions" and the delete confirmation. Sheets are
  `List`/`Form` sections with native rows; no hand-made pills (`.buttonStyle(.brand)` for the
  filled button, `.bordered`, `ShareLink`, `CopyRow`).
- Copy gives feedback (a checkmark + the success haptic, `CopyRow`). The keyboard goes down
  before any sheet opens (`hideKeyboard()`).
- No horizontal scrolling of a screen. A back button never pushes.
- Text fields ≥ 16 pt (`.font(.body)`).
- Never render text from a URL (a link gives only its domain and token / link); server errors →
  fixed messages by `error` code (`ApiError.message`).

## Decisions

- Bundle id `sh.belfry.app`, redirect `sh.belfry.app://connect`, client_id `belfry-ios`, client
  tag `["client","belfry-ios"]`.
- Push (collective-belfry `docs/push.md`, SPEC 19.19): target `NotificationService` (bundle
  `sh.belfry.app.notifications`, App/NotificationService) decrypts `b` with the device key K
  (BelfryCore `Push.open`, `PushKeyStore`); K lives in the keychain group
  `$(AppIdentifierPrefix)sh.belfry.app.shared` (Info.plist `BelfryKeychainGroup`; falls back to
  the app's own group on an unsigned build); App Group `group.sh.belfry.app`; `aps-environment`
  from `APS_ENVIRONMENT` (development / production). `AppDelegate` (in AppModel+Push) gets the
  token and the taps. The portal set-up Xavier must do is in SERVER-NEEDS 3.
- Sign-in (SPEC 19.20): native by default (`name@domain` → code by e-mail), the endpoint from
  belfry.json `sign_in.sessions.api`; the browser (`ASWebAuthenticationSession`, SPEC 2) is the
  second row and the fallback for a belfry without that key. The pending request (address,
  session key, later the bunker address) lives in the Keychain (service
  `sh.belfry.app.session.keys`, account `native-signin`) for at most 15 minutes. Never test it
  against a live belfry with a real member's name: it mails that person a code.
- Universal links: `applinks:chat.belfry.sh`, `chat.enspiral.eu`, `chat.belfry.brussels`, `chat.opensourcevillage.org` (2026-11-17; the staging host left), `chat.votc.commonshub.dev` (2026-12-14) (project.yml
  entitlement) for `/join/<token>`, `/events/<link>`, `/login/…`, `/g/…`, `/u/…` and `/start` (a community's
  homepage QR, CommunityLink; the root `/` is not claimed); the chat hosts must serve
  apple-app-site-association (SERVER-NEEDS 5). A guest's join session key lives in the Keychain
  (service `sh.belfry.app.session.keys`, account `join-<token>`) until the join works.
- Join sheet code step: after an attempt whose answer was lost (offline / failed), an expired /
  wrong_code / not_guest answer first checks the relay for the save (`GuestJoinSaved`, 6 s) and
  counts it as joined (web guestjoin.ts savedOnRelay).
- Guest mode (SPEC 19.26): `GuestModeGate` (BelfryCore) is the one check; `SyncEngine.guestMode`
  and `BelfryAPI(guestMode:)` carry it. Any new write path must go through the outbox or
  `BelfryAPI.signed` / `SyncEngine.signedRequest`, or check the gate itself. Automatic writes
  (seen marks, push registration) are skipped while reading, not refused (a refusal opens the
  Join sheet).
- iOS 17+, built with the iOS 27 SDK (Xcode 27 in CI since 2026-12-08): glass (`.glassEffect`, `safeAreaBar`)
  behind `#if compiler(>=6.2)` + `if #available(iOS 26, *)`, material before (`Theme.swift`:
  `glass(in:)`, `topBar`, `bottomBar`).
- iPhone layout (2026-11-16, the owner's canvas "One belfry, five places"): a bottom bar Home ·
  Calendar · Create (＋) · Groups · Town (`Tabs.swift`: `AppTab` in `model.tab`). Since 2026-12-23
  the bar is the system's `TabView` (Xavier: "use as much as possible the native components"):
  never draw our own bar, badge or selection. A pushed screen covers it with `coversTabBar()`
  (`placeDestinations` and `overRoot()` do it), the keyboard by itself; a tap goes through
  `model.tabTapped`. One `DrawerContainer` around it. Each place is a `NavigationStack` (built
  when first opened, then kept as it was left; its path stays in RootView) with
  `placeDestinations()` (profiles, events, group pages, `ChatRoute` chats, `PlaceRoute` screens,
  conversations); `RootView.push` appends to the place on screen, so `openProfile / openEvent /
  openGroup / messageAuthor` and `openChannel` (outside Town) push there. Home (`HomeView`),
  Calendar (`CalendarView`), Groups (`GroupsView`), Create (`CreateMenuSheet`, the forms open in
  the same sheet). Town = the old phone layout: the open channel with ☰ (unread town channels)
  and the drawer under it (`DrawerContainer` + `TownDrawer`: Today, the town's places, the
  categories, you → Me pushed, ⇅ → accounts). Home has the same ☰ and drawer (2026-11-17; a
  drawer row other than Today switches to Town). Guests: Home · Calendar · Town. No own face in
  any header. Calendar and Groups have the same ☰ and drawer (2026-11-17; the "Belfry ⌄" pill is
  gone: accounts are on the drawer's person row). iPad: the old
  sidebar (`ChannelDrawer.sidebar`) in a split view, no bar.
- Deleted and archived groups (SPEC 19.30, `Model/Archive.swift`, `ArchiveUI.swift`,
  `AppModel+Archive`): `Derive.groups()` = the listed ones (not archived, not deleted);
  `group(id)` / `allGroups()` include archived ones; `groupState(id)` = unknown / open /
  archived / deleted. Deleted by absence comes only from the relay's answer (`groupsAbsent`,
  stored as `groups-absent`; asked after the groups relay's EOSE and for unknown ids; #general
  is the proof of an answer; never as a guest). A group's page (`GroupRoute`) and an archived
  group (`ChannelRoute` → `ChannelScreen(pushed:)`) are pushed on the main stack; `ChannelScreen`
  is what any route to a channel shows (the channel, or `GroupGone`). Any new write in a channel
  must be hidden when `model.locked(id)`; `SyncEngine.setLocked` + `GroupLock` refuse it anyway.
  Every 9002 goes through `Actions.groupMeta` (keeps every setting and `archived`).
- Every row of the drawer opens an open screen (☰ top left, the row highlighted), never a
  sheet: Today (Home), channels, Members (requests on top), the Charter, Archived; the gear in
  its header opens Belfry settings; you (the last row) push Me. Home's tiles push Messages, @Mentions, My to-dos. Sheets are for short tasks started from
  a screen (invite, a new event, editing a profile).
- Layout that can freeze the main thread (the event-chat freeze, 2026-11-16, found with the
  watchdog `LoopWatch` + `sample` in the screenshot job): never write view state from
  onGeometryChange / onScrollGeometryChange / preferences on a hot path (use a plain reference such
  as `FeedPosition`); no GeometryReader around content that ignores the safe area (reach under
  the bar with a background decoration only); give the event screen's header, handle, tabs and
  panes frames fixed in BOTH width and height (a flexible child makes every stack around it measure
  the chat and the composer's text view at several sizes, multiplied level by level); the
  composer's field is `fixedSize(vertical)`; feeds scroll to their end by edge (`FeedScroll`,
  iOS 18 ScrollPosition), never by the id of a lazy row; an event's chat is a plain stack. The UI
  test `testEventChatTyping` focuses, types and dismisses three times and fails with "it hangs"
  when a query takes over 20 s; on a stall the job saves `sample-<mode>-*.txt` and `watchdog-*.txt`.
- A row's `body` (and everything it calls: computed properties used in `.accessibilityActions`,
  labels, `enabled`) does no work that grows with the log: no sort or scan of events, no per-row call
  into an uncached `Derive` view. Work it out ONCE in the list and hand it to the rows; anything a
  list asks `Derive` for is a cached view of the snapshot. Long lists are lazy stacks. (2026-12-20:
  a channel's To-dos with ~70 rows stopped answering to scrolling on Xavier's phone: every row
  sorted every 2101 of the phone on every redraw, in a plain VStack. The demo's three rows never
  show this: think in hundreds of rows and tens of thousands of events.)
  And never put a whole list inside ONE row of a `List` (the To-dos column was a single List
  row: one self-sizing cell holding every to-do, measured again on each change, its row swipes
  inside the List's own gestures): a screen that is one custom column is a `ScrollView`.
- Never scroll a feed for the person while they move it (2026-12-21, "swiping to scroll sometimes
  gets stuck", Xavier): every automatic scroll goes through `FeedPosition.toEnd`, which drops it
  while the scroll view is tracking, dragging or decelerating (`mine: true` only for the person's
  own act: a send, the composer focused). The timed scrolls after an opening stop once a finger
  has touched the feed (`userTook`), and new messages do not move a feed away from its end.
- A SwiftUI gesture that is CANCELLED never calls `onEnded` (the scroll view takes the touch, a
  system gesture starts): any state it set stays (`axis`, `dragging`: the drawer's page then took
  no touch at all). Pair every drag that keeps state with a `@GestureState` flag and clean up
  when it falls back to false.
- Views inside animated containers stay in the tree (opacity / allowsHitTesting /
  accessibilityHidden), never inserted mid-animation (drawer shade fix 4c549e1, pull-down).
- An event is one screen, pushed on the stack (`model.openEvent` → `EventRoute`; an `ev-` group
  chosen in the drawer opens it as the root), and ONE page (Xavier, 2027-01-01: "Remove this concept of
  drawer from the top"): the cover, its words, then Updates · Attendees · Chat · Photos. Scrolled, the
  title goes into the bar and the parts stay under it. The part is a pane of a fixed height with its own
  scroll view, which takes the finger only once the page is at its end (`compact`; its bounce is off, so a
  pull at its top moves the page again). Never let the page's height follow the chat's. No field there: the
  round plus (`EventPlus`) writes, in the Chat too. "Hosted by"
  has me only when I made it or was asked (`EventStatusControl.hosting`, EV-14), never as a steward. The rest is its Details, pushed. The cover is drawn upwards under
  the bar from a clear gap. (A proposal still has the three levels, `EventLevel`.)
- The feed's end is a 1 pt anchor with NO padding: the composer is the scroll view's safe-area
  inset, and scrollTo / defaultScrollAnchor(.bottom) stop above it (a pad of the composer's
  height showed as an empty band, fixed 2026-11-15).
- A channel's feed stays on its end while rows change height under it (`stickToEnd`, Theme.swift:
  lazy rows measured after their estimates, previews and pictures arriving) and never rests past
  its last row; never while the finger moves it or a message is being jumped to. (2026-12-03:
  channels opened on a blank page, the end below the last row, until scrolled up by hand.)
  That was not enough on a phone (a long real channel stayed blank until touched; never
  reproduced in the simulator, `testTownOpensAtEnd` passes on the old code too). Tried and
  REJECTED: the newest rows as a plain stack under the lazy one (the scroll to the end then
  stopped at the end of the lazy part: run 47213118495). Now `FeedPosition.settleAtEnd` sets the
  UIScrollView's own offset (`ScrollViewFinder`) after every unanimated `toEnd`.
- About Belfry (version, build, TestFlight, Diagnostics) is reachable from Me, Belfry settings
  and Accounts. The app has no way to know a newer build exists (no source for it yet).
- Names (SPEC 19.31): `WorldContext.placeNames` (true in the app) shows general as "Town square"
  while its own name is the default (`vectors/placenames.json`); since 2026-11-17 nothing else is
  renamed (Square / Fairground / Assembly / Scriptorium are gone). A belfry may have only #general:
  never assume #events / #proposals / #website exist; members+requests = "Members" (was "Gates" until 2026-11-17); roles Steward (admin) · Member · Guest; the check-in role
  `steward` reads "Door". Display only: never write these names back.
- The charter (SPEC 19.32, `Model/Charter.swift`, `CharterUI.swift`, `AppModel+Charter`): group
  `charter`, agreements = 2100 with `each`, ticks per author; only belfry admins' rules count.
- Add an agent (`AgentUI.swift`): on my own profile, a modal by the owner's request.
- My agent's prompt (SPEC 19.79, `AgentPromptUI.swift`, `AppModel+AgentPrompt`, `Net/AgentPrompt.swift`):
  Name and Prompt rows under the owner's view of the agent's profile, each pushing its screen (Rename, a
  sheet before, is pushed now); kv `agent-prompt:<pubkey>`. Screens `agentprompt`,
  `agentpromptedit`, `agentprompterror`, `agentpromptlong`, `agentpromptdiscard`, `agentpromptempty`,
  `agentpromptemptyedit`.
- Round 2 (2026-11-16, `AppModel+Apply`): a guest's request (`POST /applications {"apply"}`,
  `applyState` stored per account), the public charter (`publicCharter`, `charterRules` = the
  group's own or the public copy), guests' public events (`publicEventsRaw`), a new member's first
  minutes (`WelcomeUI.swift`, `welcomeDue` = the web's rule). E-mail threads (SPEC 19.33):
  `Model/MailInbox.swift` + `MailUI.swift`; `ThreadView` hands an e-mail's thread to
  `MailThreadView`; answers go out from `Derive.mailLocal` (the plain alias); "Full e-mail" =
  `model.fullMail` → `FullMailSheet`. Screens `mailfeed`, `mailthread`, `mailreply`, `fullmail`,
  `welcome`, `welcomecharter`, `welcomeprofile`, `-guest applied`.
- People lists of a channel / group / event: `PersonRow` (face, name, role there as secondary
  text), never a label icon; the profile opened from them gets the group (`ProfileKey.group`).
- The channel header (2026-11-17): the name, then the subtitle lock/globe · "N active" · photos ·
  groups (`ChannelSubtitle`); the line under it (`ChannelLineBar`) only while
  `Derive.attentionLine` returns one. The pull-down comes FROM THE TOP (`PullDownPanel`: one
  surface with the navigation bar; handle drag, tap outside): description, the address, the
  pinned message not hidden, then `PDRow`s that PUSH the channel's screens (`ChannelPlace` →
  `ChannelPlaceView` in `ChannelPlaces.swift`, via `navigationDestination(item:)` on ChannelView):
  Pinned, Events, To decide, To-dos, Photos, Files, Groups, Topics, Members (Invite inside),
  Notifications, Log, Settings (canAdmin). Never a sheet, never a list unfolded in place. Channel
  info (the tabbed sheet) is gone; its tab views (`MembersTab`, `FilesTab`,
  `LogTab`, `SettingsTab`, `FollowBell`) are the screens' contents. The header's right side is
  search only.
- Channel categories (SPEC 19.34, `Model/Categories.swift`): the drawer's categories are one
  `List` section with header rows (so `onMove` crosses categories; belfry admins only, header
  rows `moveDisabled`); every change publishes the order event at once
  (`AppModel.setChannelLayout`). Belfry settings → Channels (`ChannelsSettings`). Demo: Sam's
  (and, for `-member`, Ana's) order event puts the repair café in "Making & mending".
- Look: neutral like the web's Belfry theme (ink on white / near-white on black) unless
  belfry.json `branding.primary` is set; then that colour is the tint (`Theme`, `Color.brand`,
  `Theme.onAccent` for text on it, `Theme.toggle` for switches: system green when neutral).
- All communities at once (UI-117, 2027-01-01; `AllCommunities.swift`, core `KeptLists`): Today, Calendar,
  Messages and Groups show every account on the phone. One engine is live, as ever; every other account's
  rows are what its lists were when it was last open, written whole by itself into its OWN database (kv
  `kept-lists`, so they go wherever the store goes) and read from there off the main thread. Each says
  "… · as of 14:05", a tap switches the account and opens the thing there, and nothing acts on it from the
  row. Each place keeps its own choice of all or one (`showsAll(place)`, as on the web); Town is always one community's. With one account none of it shows. `-demo -all` has two others.
- An event from its web page (EV-122, EV-61, 2027-01-01; core `EventDetails`, `PlusSheet`'s `EventStep`): the belfry
  reads the page (`GET /event-details`), never this app; of the address only the domain is shown; its picture is the
  belfry's copy, uploaded as the cover; the call's link never comes from a page.
- The plus is a deck of cards (UI-137, `PlusDeck`, the event's own plus too): the type in front, the others behind it as a
  few points of their colour; a tap on the title or those edges spreads them with their names. The card in front never
  moves: the names' room is there from the start, clear (a tap there closes), and only the others are offset. It is NOT the
  system's sheet (`PlusCover`, a clear full-screen cover): from iOS 26 a sheet draws its glass wherever it is empty. In it
  `\.closeCard` closes, never `\.dismiss`; `\.cardLock` while something is made. The plus stands at the bottom right.
  A sheet inherits `.refreshable` from the view it hangs on: put `.refreshable` right on the list, every `.sheet` after
  it; a sheet opened from inside a row gets `.noPull()`. Rows of Messages never name a community
  (MSG-118); it stands on the profile.
- The version only goes up: TestFlight offers a build only above the one installed, version first,
  then build number (2026-12-31: main's 0.9.0 builds never reached phones that had the trial's 0.10.0).
- Calendar's row of days (EV-121, 2026-12-31): the rules are `CalendarDays` (core, tested), the row
  is `DayRow`. The row goes along with the list while that is scrolled
  (`ListTop.look`, iOS 18; only `DayRow` watches it, never the list itself), and nothing is chosen by it. The chosen
  day (tapped, or the first on show once the row was moved) is always the list's first heading, every heading
  is a date (never "Later"), and "+" and "Add an event" start from it (EV-126). No pull to refresh there.
- An event's Updates are `ChannelView(only: announcement)`, written by the group's admins only.
- Join online (2026-12-31): one way in, `EventShape.joinOpen` (an hour before until the end) and
  `AppModel.joinsEvent` (going, or creator / co-host); never the link anywhere else, the live card included.
- Composer (UI-100; MSG-117; UI-138, 2027-01-01): one tall rounded field (56 pt at rest); a paper clip and ONE button
  INSIDE it at its end: the microphone while there is nothing to send, Send at the same place and size as soon as there
  is; in a message's field never disabled (to-dos keep a Send that is off); no voice there = Send alone. Neither the
  text nor the marks move or change their width between rest, focus and typing. No ＋. A to-do, an event, a meeting, a
  drop box link, an announcement: "Add…" (`AddHereItems`) in the menu under the bar, through `model.addHere`. Never move the
  text view or the clip into an `if` branch: a moved text view loses the keyboard, a moved clip its picker state. `PublicLine` (PRIV-54) sits right
  above the field while it is focused. Lists whose rows change section use ONE `ForEach` of
  headings and rows (the to-dos column, 2026-12-22: stale rows otherwise). Drafts per channel (`c:<id>`) and thread (`t:<group>:<root>`) and per form
  (`Drafts`, UserDefaults; cleared on sign-out).
- Several accounts (SPEC 19.24, 2026-11-15): `AccountList` (BelfryCore Model/Accounts.swift,
  core-tested) in UserDefaults `belfry-accounts`, no secrets. Per account a slot ("" then "a2",
  "a3"…, a numbered slot never given twice): Keychain session `session` / `session@<slot>`
  (`Keychain.slot` = the open one), SQLite `belfry-<domain>.sqlite` / `belfry-<domain>@<slot>.sqlite`,
  drafts prefix `belfry-draft:` / `belfry-draft@<slot>:`, per-account defaults via
  `AppModel.perAccount`. Slot "" keeps every earlier name, so a device of an earlier version
  migrates by writing the list only (`restoreAccounts`). One account live; `switchAccount` stops
  the engine and signer (`closeLive`) and opens the other. Sign out = the open account only, then
  the next. Add an account = `SignInView(onCancel:)` as a full-screen cover; `store(_:)` gives the
  slot (an identity already here keeps its own). The demo is not in the list and never touches a
  Keychain session. An account's place (SPEC 19.111, `AccountPlace`, `AppModel+Places`): a new per-account
  setting goes through `perAccount` AND into `AccountPlace.settings`; anything kept elsewhere on the
  phone goes into `emptyPlace` or `forgetTraces`. After an `await`, never write to the open account's
  store what was asked for another: calls through `api` are safe, check `self.engine === e` elsewhere.
- Push per account: K per slot (`PushKeyStore` account `device-key` / `device-key@<slot>`); each
  account registers the same APNs token with its own K when it is open (the belfry keeps one
  row per identity). The extension tries every K (`PushKeyStore.loadAll`, `Push.openAny`) and
  puts `account` = the slot in the notification; a tap switches to that account first. Signing
  out removes that account's row; the stored token goes only with the last account.
- Read state across devices (SPEC 19.27): `BelfryCore/Read` (`ReadState` = the web's readcore.ts,
  vectors/readstate.json; `ReadSync` = store, merge of my `belfry:read` events, publish through
  the outbox only after the community relay's EOSE, 3 s debounce / 10 s gap, flushed on
  background; local only for guests, guest mode and the demo). Marks: a channel on screen
  (`markChannelRead`), a thread, a conversation, @Mentions opened. Drawer rows bold + count,
  "N new" on thread lines, delivered notifications of a read channel removed.
- SQLite instead of SwiftData: plain tables, same shape as the web's IndexedDB, no schema magic.
- Relay events are signature-checked before storage; seals always.
- Never render text from a URL; server errors are mapped to fixed messages by their `error` code.
  A code this app has no words for: the belfry's own `message` beside it (the lead, 2026-12-24),
  through `Answer.message` only (a 4xx; plain, one line, cut short, never with an address),
  instead of "Try again". Show it with `Text(variable)`, never as Markdown.

## Rules

- Push freely to `opencollective/belfry-ios`. Ask before: GitHub secrets, TestFlight/App Store
  submissions, other repos, anything on the Belfry servers. Never modify `village-app` or
  `collective-belfry` from here.
- Never print secrets. Commit messages end with the Co-Authored-By / Claude-Session lines.

## Known debt

- A new key made here is written to the phone BEFORE it is held or used (`EncEngine.keepNew`, 2027-01-02); `saveLock` is taken before
  `lock`, and `lock` is never held during a write. Known limit: two quick first messages in a new conversation can send the same
  key's envelopes once or twice too often (extra events, no leak).
- NSLock is used from async functions in `Net/` and `DM/` (warnings "unavailable from asynchronous
  contexts" in Swift 5 mode, errors in Swift 6). Move SyncEngine / DirectMessages / Relay state
  into actors before switching the package to Swift 6 language mode.
- A form over an event that exists writes only what it shows; every other tag goes back as it was
  (`KeptTags`, SPEC 19.92). A new field in a form: add its tag to `owned`, and a case to
  `KeepsUnknownTagsTests`. Never rebuild an event's tags from the ones this app knows, and never copy them raw: `KeptTags.carried` first (`notify` / `changed` belong to one save).
- Native first (Xavier, 2026-12-23). The filled button is `.buttonStyle(.brand)` = the system's
  borderedProminent with our colours; a round button over a picture or the menu is `.glassButton()`;
  a filter is a `FilterChip` (bordered, filled when picked). Never draw a button's shape by hand.
  Left ours on purpose: the Members search field (the system's stayed over the page under a back
  swipe, Xavier 2026-12-07), the composer, the pull-down.
- A feed is "at its end" (`FeedPosition.atBottom`) until the PERSON leaves it (a finger, the status
  bar) or a jump does (`leaveEnd()`: call it before any `scrollTo` a message). Never read it from
  the offset: with several rows at once SwiftUI lost its place and showed the oldest ones.
- Speed (Xavier, 2026-12-23: "the app is quite sluggish"). The next `Derive` is built OFF the main
  thread (`AppModel.prepareNext` → `Derive.prepared`), from `Derive(frozen:)`, and what the bar,
  the menu and the open channel read is worked out there. A `Derive` fills its caches while it is
  read: NEVER share one between threads, hand over a frozen copy. A new cache goes into
  `init(frozen:)` and `carry`. On the main thread one is built only for my own action (the outbox
  changed) or a changed context; a `version` bump alone (a read mark…) reuses it. The menu is
  built only while it is open. The screens are therefore always a little BEHIND the log: what
  decides about encryption reads the log itself, at the moment of the send (`EncEngine.freshen`,
  and `writeMode` again right before a clear publish). Never decide it from `model.derive`. That
  read builds a snapshot on the calling thread: the engine's `…ForSend` functions, `groupMode` and
  `groupEncrypts` are for the way out only, never from a view, a row or a filter (those take
  `…OnScreen`). What the bar, ☰ and the menu ask (`unreadIn`, `mentionsOfMe`, `menuChannels`,
  `channelSections`) is kept per snapshot and warmed in `Derive.prepared`: a new count on the bar
  goes there too, never a scan per redraw. `testABurstInTheApp`: 50 messages build none on the main thread.
- Nothing has run on a device or against a real belfry (see PARITY.md). The UI has no XCTest
  (only the core); screenshots are the check.
- Day and time labels in the channel line are fixed English / 24 h (as Android).

## Notes

- 2026-11-17 round 3 (branch ios-r3, the owner's TestFlight remarks): Home = the date + ☰ + one
  layout; drawer Today / Members / categories with ＋ / gear / steward drag; Settings → Channels;
  categories on the wire (SPEC 19.34, vectors/categories.json: copy to Android, the web
  implements the same format); the channel header's subtitle, the attention-only line, the
  pull-down as a menu of pushed screens, Channel info removed, drop box link in the ＋ menu.
  UI tests `testDrawerDrag` (long press + drag, asserts the move) and `testHomeDrawer`.
- 2026-11-17 round 4 (branch ios-r4, web 44df470 + collective-belfry 784d1a4): only #general is
  renamed (Townsquare); a belfry may have only #general (Community life shows empty to members:
  `Categories.shown(admin:member:)`, vectors/categories.json gains `shown_guest`); Settings →
  Channels → a channel: Delete (empty, `POST /group-delete`) or Archive (SPEC 19.35,
  `ChannelEnd.swift`); ☰ + drawer on Calendar and Groups; `applinks:chat.opensourcevillage.org`;
  to-dos made from a message: "Open its thread". vectors/categories.json changed and
  vectors/placenames.json is new: copy both to Android. Screens `channelend`, `channelendconfirm`,
  `channelarchive`, `calendardrawer`; demo channel "Tool library" (`tools-2b8e`) has no messages.
- 2026-11-17 round 5 (branch ios-r5): buttons on messages (SPEC 19.36, `Model/Buttons.swift`,
  `MessageButtons.swift`, `vectors/message-actions.json` = collective-belfry docs/actions-vectors.json
  unchanged; `vectors/actions.json` is the older user-actions file), links (`Markdown/Links.swift`:
  underlined in the tint, chat links of this belfry handled in the app by the OpenURLAction in
  RootView / ChannelView; never put a tap gesture over a whole row with text: it eats link taps),
  channel settings saved through the outbox (SPEC 19.37: `SettingsQueue`, outbox target `api` =
  `HttpCall` signed at send time, `SyncEngine.transport` for tests; every 9002 keeps the relay's
  unknown 39000 tags, `Group.metaExtra`). belfry.json `nostr.pubkey` / `groups_key.pubkey` →
  `BelfryConfig.belfryKey / groupsKeyHex`. Screens `website`, `settingsfailed`, `settingsfailedalert`.
  Also round 5: deleted by absence follows the web (SPEC 19.30 revised): a group with its own
  metadata here is live and never asked; prop-/ev-/ws- never by absence; the question is answered
  to EOSE or it is unknown. Cause of the false "deleted" proposal: Create opened the new channel
  before the model's debounced bump, so the stale snapshot had no group, `lookFor` asked the relay
  before the 9007 left the outbox, the "nothing" was stored, and the relay's 39000 of the same
  second did not clear it (`<=`). The snapshot now follows `SyncEngine.outboxVersion` at once.
- 2026-11-18 round 6 (branch ios-r6, the owner's mock-ups after build 7c2d037): the pull-down's
  Notifications row opens `NotifySheet` (the ONE row that opens a sheet, the owner's choice);
  Settings → "Who can read it" (SPEC 19.38, `vectors/visibility.json`: ours, copy to Android) and
  closed channels (`Derive.needsJoinBar / readOnlyClosed`, `PodJoinBar`, requests on the channel's
  Members); e-mail threads as message rows with tags and the Reply / Comment segments
  (`MailUI.swift`, `Composer(tint:)`); `ProposalScreen` (SPEC 19.39: `ChannelScreen` sends prop-
  channels with their 30023 there; the event screen's levels, `EventScreenBody.PageBox / Heights`
  reused); pictures belong to their address (`PictureSlot`, SPEC 19.40). Demo: closed channel
  #Board (`board-5d1e`, Emma its steward, Ben asking). Screens `notify`, `chvisibility`,
  `chpublic`, `closedask` (with `-member`), `closedrequests`, `proposalup`, `proposalfull`,
  `mailcomment`.

- 2026-11-18 round 7 (branch ios-r7, the owner's remarks from phones): to-dos claim / assign /
  unassign (SPEC 19.41, `vectors/todo-assign.json`: ours, copy to Android; new 2101 actions
  `assign` / `unassign` + `p`, Android's 19.40 format), every to-do row = its tick (own target) + the rest pushing `TodoScreen` (comments,
  delete in ⋯, Assign to… pushed); member links (SPEC 19.43: `MemberInviteScreen`, the link read
  before it is used, `becameMember()` drops every piece of guest state, `memberAlready()` on
  `not_guest`); a channel's name before its metadata = id without its random ending, metadata
  always subscribed without `since`, `SyncEngine.catchUpFromStart` after access changed (19.42).
  `kinds` (whois) is stored per account (`db "kinds"`). Screens `todo`, `todoassign`, `join-member`.

- 2026-11-20 encryption screens (branch `encryption`, boards messages/encryption-*; held for the
  lead's review, not for main): SCREENS ONLY on demo data. `Sealed.swift` (`model.sealed`: my
  devices, the sealed conversations with a count per other person, device lines, the Allow
  question; filled by `Demo.sealed` and nothing else) and `EncryptionUI.swift` (the lock, device
  lines, `EncryptionScreen`, the new-device banner and its three steps, `AllowPrompt` over the
  root, `ShareHistorySheet`); `DevicesView` asks before Remove; `LinkDeviceScreen(linked:)`.
  `SealedWords` (core, tested) has the wording. No key, crypto or wire work until the lead's
  contract (collective-belfry docs/sealed.md + vectors): outside the demo nothing is sealed and
  no lock shows. Screens `encthread`, `encdevices`, `encgroup`, `encmail`, `encmaildevices`,
  `encnewdevice`, `enchow`, `encallow`, `enclinked`, `encshare`, `encremove`.
- 2026-11-21 `belfry:request-close` (canvas channels/buttons-request-close, collective-belfry
  belfry-sh 02afda6, vectors/message-actions.json sha256 31b45437…ecf9): a known action with its
  own question (`Buttons.confirmParts` = title + line), "Closing" while locked; the filled message
  button is `.brand` (borderedProminent was white on white in dark mode). `belfry:offer-decide`
  (ids offer-50 / offer-75 / offer-100 / offer-no) is known since the next commit: its own question, "Answer". Demo channel #requests;
  screens `reqclose`, `reqcloseconfirm`.

- 2026-11-21 release 0.7.4 (MARKETING_VERSION follows Android's number since 0.7.1, the lead):
  the connection manager (SPEC 19.64 = Android 19.50: `BunkerSigner.relay` is the one signer
  socket, owned by `SyncEngine` with groups/main; 5 s probe, 25 s quiet ping, pre-send ping after
  10 s, a timeout drops its socket, 1/2/4/8/16/30 s, outbox lanes `OutboxPass.lane`, the send line
  `SendLineView` + `SendState`, `SendTrace` → About → Diagnostics); pictures, files and audio in
  DMs (SPEC 19.65, kind 15, AES-256-GCM, `DmFiles` + `DirectMessages+Files`, `DmFilesUI`,
  vectors/dm-files.json = Android's); the inbox switch per channel (`belfry:inbox:<group>`);
  Copy link · Share… as `LinkButtons`. Screens `sendstill`, `sendnotyet`, `diagnostics`, `dmfiles`, `dmfilessending`,
  `eventaddress`.

- 2026-11-23 printed cards (SPEC 19.68; collective-belfry docs/cards.md; canvas "Belfry · Group
  cards"): `Net/Cards.swift` (`CardLink`, `CardInfo`, `CardFailure`, `Cards`, the API calls,
  `CardTopicWords`), `AppModel+Cards` (`pendingCard`, the demo's cards K7Q2MX / T9PC4H free,
  CXAWMS / TPCHAT claimed, RETRDX, ARCH9V; demo code 123456), `CardUI.swift` (`CardScreen`: the
  root signed out, a sheet signed in; `GuestTopicComposer`; `TopicCardView`; `CardSettingsSection`).
  `Derive.signedFor / authorOf` + `Message.pubkey` = the person the groups key signed for (`by`);
  use `m.ev.pubkey` only for what the relay checks (edit, delete, reactions' `p`).
  `GuestModeGate.cardTopic` lets exactly `Cards.guestTopicPost` through while reading.
  `Group.followsIt / peopleTitle / peopleCount`: followers in a channel, members elsewhere.
  `-card <id>` (with or without `-demo`); screens `card-<ID>`, `card-in-<ID>`, `card-code`, `card-taken`.

- 2026-11-26 encryption format 3 (branch `ios-enc3`; collective-belfry docs/encrypted.md §1–§28, SPEC
  19.70; web enc/core.ts + runtime.ts at chat c8703b4; Encrypted canvas JrubHFFVtgRHFCGp1ePTqq):
  `Enc/EncCore.swift` (the pure rules, `vectors/encrypted.json` = the web's, sha256 16efbbc8…42fe,
  `EncVectorTests` rebuilds envelopes / messages / packs byte for byte) and `Enc/EncEngine.swift`
  (keys held in kv `enc-keys`, lists only from belfry.json's belfry key, reads after AUTH,
  `encrypt` throws `Held` = never sent clear, private groups wrapped in `SyncEngine.send` through
  `groupWrap`, files encrypted before upload, packs / asks / answers, removed check). Writes format 3
  only when belfry.json `encrypted.format` is 3 (or this device once saw it: one way); version 1
  stays readable and writes nothing after the switch (`SealedEngine.writesStopped`). Screens:
  `Enc3UI.swift` + `AppModel+Enc.swift` (`refreshEnc3` fills `model.sealed` with `format3`):
  Notes' subline, Who can read this, the card (Share / Remove), Earlier messages · Ask, held
  messages with Try again · Delete, the not-before line. Demo screens `e3notes`, `e3noteswho`,
  `e3who`, `e3card`, `e3cardremove`, `e3earlier`, `e3earlierthread`, `e3asked`.

- 2026-12-03 one belfry under several names (SPEC 19.71, belfry.sh → openbelfry.org):
  `BelfryConfig.primary / also / redirects` (`primaryDomain`, `ownDomains`, `isOwn`,
  `shownAddress`), `AppModel.myAddress` is what is shown and what mail goes out From;
  `config.domain` stays the name the session signed in under (endpoints, the SQLite file's name).
  `AccountEntry.names`, `AccountList.have(address:) / have(pubkey:…) / duplicates(of:) / drop`;
  `store(_:names:)` answers false when the account was here (`alreadyHere`, the toast);
  `mergeDuplicateAccounts` at start (oldest working stays, never with an outbox, revoke before
  forgetting). `ReadState.deviceSince` (kv `read-since`, set by `ReadSync.state`): nothing before
  this device's first open is unread. Not done: links, references and the other `isOwn` call
  sites for the old name (the list is in the agent's STATUS.md), `applinks:chat.openbelfry.org`.

- 2026-12-04 receipts in people conversations (SPEC 19.72, receipts.md §3): 8576 is READ
  (`DirectMessages.placeReceipts` → `onReceipt` → `ReceiptBook.take(conv:)`, key `d|<conv>`;
  `AppModel.dmReceipts` gives a direct message's mark and steps). SENDING
  (`DirectMessages.sendReceipt`, `AppModel.writeDmReceipts`; a private group: an 8576 in its
  8572, no 38576 there) is ON since 2026-12-04 by Xavier's word (`Receipts.privateSending`).
  A receipt that fails in the outbox is dropped silently (`OutboxItem.isReceipt`).

- 2026-12-16 discount codes for an event (EV-73, SPEC 19.80, branch `ios-codes`; server docs/sales.md
  §18): `Net/EventCodes.swift` (`EventCode`, `EventCodeDetail`, `CodeCheck`, `EventCodeDraft`,
  `EventCodeMath` in cents, the calls; `ApiEvent.codes`), `AppModel+Codes` (`mayManageCodes` = host /
  co-host by role only, kv `event-codes:<d>` / `event-code:<d>:<CODE>`, the demo's codes on the garden
  work day), `CodesUI.swift` (`EventCodesScreen` pushed from the event's ⋯ and host rows,
  `EventCodeScreen`, `NewCodeSheet`, `YourOrderSheet` opened by Buy). Buy needs `can_pay` + a
  `checkout_url` on the belfry's own names (`checkoutPage`); members' events get them from the
  viewer refresh's `GET /events/<link>` (`EventSales`, kv `event-sales:<d>`). Pay adds `code` and
  `count` (1–20). `/codes/check` passes the guest-mode gate. `CodesRoute` (a place destination) pushes the list or a code
  directly: the codes screenshots use it rather than pushes chained through the event screen. Screens `codes`, `codesempty`,
  `codesnew`, `codesnewtaken`, `codesdetail`, `codespaused`, `codesdelete`, `checkoutcode`,
  `checkoutcodeapplied`, `checkoutcodepaused`.
- 2026-12-16 mail client access (SPEC 19.78; server docs/imap.md; Home canvas boards
  home/mail-client-*): `Net/MailClient.swift` (belfry.json `imap` → `BelfryConfig.imap`, reading 5;
  the API calls; `MailClientWords`), `AppModel+MailClient.swift` (`mailClientShown`, kv
  `imap-status`, demo data), `MailClientUI.swift`. The app password is shown once and lives only in
  `MailPasswordFlow`'s @State; the `unlock` password only in its SecureField's state: never the
  model, the store, the outbox, a log or Diagnostics. Screens `mailclientaccount`, `mailclientoff`,
  `mailclientname`, `mailclientmore`, `mailclientpassword`, `mailclientcopied`, `mailclientsetup`,
  `mailclienton`, `mailclientturnoff`, `mailclientdetails`, `mailclientdevices`, `mailclientunlockwrong`,
  `mailclientremove`, `mailclientremovelast`. RootView seeds the demo state and pushes each one's whole stack
  at once (`.mailClient` + `MailShotRoute.steps`); only the alerts wait on the pushed screen.
- 2026-12-17 a community's own backdrop (UI-87, SPEC 19.81; server docs/branding.md §2; Branding canvas
  boards branding/backdrop-*): `Net/Backdrop.swift` (`Backdrop.parse` / `fill` / `saveBody` / `safe`,
  `BelfryConfig.backdrop` = own hosts only, `BackdropWords`; `Branding.backdrop`, belfry.json reading 6),
  `BackdropView.swift` (`BackdropLayer` behind an empty `ChannelView` as a `.background` decoration,
  `BackdropPicture` bottom-centre fill + veil, `LoopingVideo`, `BackdropFiles` video cache),
  `BackdropUI.swift` (the Backdrop row in Branding, the kinds, `BackdropEditor`, `BackdropPreviewScreen`,
  `BackdropVideoPrep`), `AppModel+Backdrop.swift` (upload, save, the demo valley). Never a web view: a live
  page is never loaded, an SVG never drawn (plain background). Screens `backdropchannel`,
  `backdroplivechannel` (Tool library, empty), `backdroprow`, `backdropkind`, `backdroppicture`,
  `backdroppicturecustom`, `backdropsaving`, `backdropvideo`, `backdroplive`, `backdroppreview`
  (`BackdropShotRoute.steps`, pushed over Belfry settings in one go).
- 2026-12-16 a profile's To-dos (boards todo-column/phone-profile, -phone-one-person): the summary
  (at most 3 rows) and the pushed one-person column (`PersonTodosScreen` = `ConvTodosPulled(person:)`,
  `TodoColumnSource`) read the same to-dos (`AppModel.personTodoSummary / personColumn`: channels
  via `Derive.personTodos / personTodosToday`, plus the conversations' I share with them, place
  "dm:<conv>"); `AnyTodoScreen` opens either kind. Add goes in our DM (`personAddConv`). Screens
  `profiletodos`, `profiletodosall` (Lina, `Demo.demoPersonTodos`).
- 2026-12-20 (Xavier's remarks on TestFlight 29962569): a channel's / group's To-dos screen is the
  To-dos column (`ConvTodosPulled(channel:)` inside `TodosTab`); every To-dos screen adds with THE composer at the foot (`TodoFootComposer`: a
  channel's screen, the one-person screen, a conversation while its to-dos are pulled down; a face picked
  = "New to-do for Ben", on them; 300 rule; no ＋ for files yet); the drawer's Groups section folds (`drawer-groups-folded`)
  and shows five (`TownDrawer.groupsShown`, new ones first) with "N more"; the ☰ count stays inside
  the label (the bar's glass cut it); application threads and hosts' groups read by their record
  (EV-94: `Model/AppGroups.swift`, `WorldContext.appGroups`, `AppModel+AppGroups`, kv `appgroups`;
  unnamed until the record is known, never the relay's "Application" / "Hosts"). The screens of an
  application thread: Xavier's go came through the lead on 2026-12-23 ("3. Yes" to showing
  applications with their answers on the phones). Built in three steps, each to the lead before
  main (`ApplicationUI.swift`, `Enc/GroupKeys.swift`, `Model/Forms.swift`; contract: the server's
  docs/event-applications.md): 1. reading only (done on the branch); 2. Approve / Decline / Mark
  paid; 3. making, wrapping and rotating the hosts' key. Until step 3 an iPhone NEVER makes or
  rotates a group or thread key. The hosts' screens and every read behind them sit behind ONE
  switch, `HostApplications.on` (the lead, 23 Dec): off in every uploaded build (Release), on in
  debug and so in the UI tests; never turn it on for an upload before step 3 and the lead's word.
  Off, the event page keeps its Asking section with Approve / Decline. In every build: applying
  opens the event's web page in Safari's view (`openWebPage`), and NOTHING is written in a
  pod-apply-… / pod-hosts-… group, whatever the config says (`AppGroups.refuses` in the outbox;
  the composer is "Answer in the web chat for now" + Open; a new automatic write must not go
  around it). Every
  check of §5–§6 applies when reading: what fails is treated as not there. Never log an answer.
- 2026-12-20 later (CH-110…113, SPEC 19.82; Xavier through the lead): the column opens on Nobody (first face;
  `chosen` in `ConvTodosPulled`), no Show all bar; a channel's foot composer is the one `Composer(todoTitle:)`
  with its ＋ (files on the 2100, `Derive.todoTitleAndFiles`, `TodoTask.media`, `vectors/todo-files.json` ours);
  conversations too (a rumor's files: sealed imeta, content the title alone; `ConvTodos.files(of:)` / `imeta`,
  `DirectMessages.sealTodoFile`, `TodoFilesBlock`; vectors/dm-todos.json "files" is ours); rows swipe right with
  `TodoAssignSwipe` (Me, then resting open on recent faces + Other…; `AppModel.todoRecentPeople`,
  `Derive.recentAssignees`); `TodoScreen` / `ConvTodoScreen` are one feed and the top bar is the assign menu
  (`TodoHeader`; `WhoIsOnItCard` stays for e-mail threads only). An outbox item may name another queued one
  by its local id in `e` (`SyncEngine.resolveLocal`, kv `outbox-sent`).
- 2026-12-20 the Lock Screen card of an event I'm going to (Xavier's own ask; `EventLive.swift`, target
  `BelfryLive` = `sh.belfry.app.live`, a Live Activity; `App/Live` is compiled into both): scheduled 30 min
  before the start (iOS 26 `Activity.request(… start:)`, asked only while the app is on screen), the next two
  events; buttons are links `sh.belfry.app://live/<open|directions|join|ticket|record>` handled by
  `AppModel.handleLive` (`eventAsk`, `recordIn`). No server part: nothing takes the card away at the event's
  end until the app is opened (a push-ended activity needs the lead). Screen `eventlive` = the cards drawn in the app.
- 2026-12-21 (Xavier's round after TestFlight 29963437; SPEC 19.84, 19.85): a to-do's who changes at
  once and is dimmed until sent (`TodoTask.whoPendingFrom`); the open to-do's bar is "To-do: …" with
  every action in ⋯ (`TodoWhoRows`, one wording per action; `TodoHeader` is a label, not a menu);
  `TodoAssignSheet` (Unassigned, Everybody, Me, counts); Everybody (`TodoTask.everybody / doneBy`,
  `Actions.assignEverybody`, `vectors/todo-everybody.json` ours); a profile's picture opens the
  `Lightbox(tapCloses:)`; "Message" pushes the conversation where you are; `AppGroupContext` at the
  top of an application's / hosts' group.

- 2026-12-21 night (Xavier's second round of the day; SPEC 19.86): `faceOpens` (Kit) on every message
  face; `Links.shown` for bare addresses; a place of the pull-down is pushed with the menu left open
  and `ChannelView` goes to its end only when it opens (`opened`); `FilesScreen.swift` (chips, the
  square grid, ⋯ with the drop box links; `FilesTab` is gone); a new meeting's video link is a field
  (`VideoLink`); a group's hashtags (`GroupTags`, `Group.tags`, `Actions.groupMeta(tags:)`,
  `editGroupMeta(tags:)`), the Groups chips (`FilterChip` / `FilterChipRow` in Kit, also Files);
  `Group.parentAssumed / knownParent` and `Derive.appGroupEvent` (EV-97). Screens `filesimages`,
  `photos`, `groupstag`; `files` now opens Files (it opened Photos).

- 2026-12-22 (Xavier through the lead; SPEC 19.87): no group in the menu (CH-124: `TownDrawer` has no
  Groups section, `channelSections` nests proposals only, `Derive.pods(id)` = created from or shared in
  that channel via `Group.sharedIn`; ☰ no longer counts groups, the bar's Groups count does); to-do
  edits by anyone (CH-106: `todoEdits` takes any author, `TodoTask.title` follows the newest edit,
  `todoVersions`, `TodoChange`, `TodoEntry.What.edited`, `AppModel.editTodo`, `TodoEditScreen` with a
  Title field, `TodoVersionScreen` from a tapped line); the Lightbox always shows "2 of 4".
- 2026-12-22 the open to-do after Android's (CH-125, SPEC 19.87): `TodoScreen` is one `List` (`TodoItself`
  first, then the feed); `TodoBarTitle` = the bar's two lines (who · how far · where, `TodoAttached`);
  `TodoLevel`, `TodoTop` and the title block under the bar are gone for a channel's to-do (`TodoTitleBlock`
  stays for a conversation's, without its who line). Screens `todo-text`, `todo-text-open`, `todo-files`,
  `todo-everybody` (`-todo <pick>[-open]`); `todo-pulled` = the short one after "Show more".
