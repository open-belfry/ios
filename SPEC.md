# Belfry chat client specification

Version 0.1 (2026-11-09). Platform-neutral: what any client (iOS, Android, web) must do to be a
correct chat client for a **belfry**, a community's self-hosted server. Derived from the web chat
(the reference implementation: `village-app`, branch `belfry-chat`, files named below) and the
belfry's server code (`collective-belfry`, `services/onboarding/belfry_onboarding/`).

Conformance is checked with the shared test vectors in [`vectors/`](vectors/) (section 17).
Where the web pattern and a platform's conventions differ, section 16 lists the choice each
native app made; the protocol rules (sections 1 to 15) are the same everywhere.

Words: MUST / SHOULD / MAY as in RFC 2119. "Group" and "channel" mean the same thing (a NIP-29
group). Times are Unix seconds. Keys are 64-char lowercase hex unless written `npub…`.

Open questions are collected in section 18 and marked **(Q n)** where they arise.

---

## 1. Discovery

A client asks the person for one thing: the community's **domain** (e.g. `belfry.sh`). An app
built for one community MAY ship with its domain.

1. `GET https://<domain>/.well-known/belfry.json` (no auth; CORS open). Cache it; on failure use
   the cached copy (the app MUST open offline). (iOS, SRV-129, 2026-12-18) When the root gives no
   usable answer (a network error, a timeout, a status other than 2xx / 304, not JSON, or JSON
   without `relays`), the same path at `https://belfry.<domain>`: a belfry can be set up before its
   root domain points to it. The root wins whenever it answers; the name that answered is remembered
   per domain until the app is next cold-started (then the root first again). The same order for
   `/.well-known/nostr.json?name=` (a root's "no such name" is an answer; so is a root that answers nostr.json with JSON of its
   own, such as an old site's NIP-05 file: it wins by the rule, accepted for now, same on the web). The domain stays the one
   given (endpoints, own names). Tests: `BelfrySubdomainTests`.
2. Endpoints, with the fallback when a field is missing (`src/config.ts`):

| What | belfry.json | Fallback |
|---|---|---|
| Community name | `name` | the domain |
| Groups relay (NIP-29) | `relays.groups` | `wss://groups-relay.<domain>` |
| Community relay | `relays.community` | `wss://relay.<domain>` |
| Signer (bunker) relays | `relays.signer[]` | `wss://bunker.<domain>` |
| File server (Blossom) | `blossom` | `https://blossom.<domain>` |
| API base (NIP-98) | `api.base` | `https://belfry.<domain>/api/v1` |
| Guest links | `api.channel_invites` | `<api base>/channel-invites` |
| Sign-in authorize | `sign_in.connect.authorize` | `https://belfry.<domain>/connect/authorize` |
| Sign-in token | `sign_in.connect.token` | `https://belfry.<domain>/connect/token` |
| Sign-in logout | `sign_in.connect.logout` | `https://belfry.<domain>/connect/logout` |
| Community admins | `admins[]` (64-hex only; drop anything else) | none |
| The chat on the web | `apps[]` entry named `Chat` → `url` | `https://<domain>/chat/` |

   Today's live documents (belfry.sh, enspiral.eu) have no `api.base` or `api.channel_invites`
   and their `api.*` entries point at `pass.<domain>/api`. The web chat uses
   `https://belfry.<domain>/api/v1` regardless; clients SHOULD do the same until `api.base`
   is published **(Q1)**.
3. Well-known keys, from NIP-05 on the apex (`https://<domain>/.well-known/nostr.json?name=…`),
   cached, refreshed at start:
   - `_smtp`: the **mail bridge** key (sends/receives e-mail as Nostr Mail, section 10).
   - `_groups`: the **groups key**, which posts e-mail cards in shared inboxes and guest joins.
   - `<username>`: a member's key (resolving `name@<domain>` when starting a DM).

## 2. Sign-in (OAuth 2.0 code + PKCE → NIP-46)

The member's secret key never lives on the device. Sign-in yields a **bunker URL**: a NIP-46
remote signer session on the belfry's signer (Keycast) that signs as the member.
(`src/core/auth.ts`, server `connect.py`.)

1. Make `state` (24 random bytes) and `code_verifier` (48 random bytes), both base64url without
   padding. `code_challenge = base64url(SHA-256(ASCII(code_verifier)))`, method `S256` (the
   server rejects challenges shorter than 43 chars).
2. Open, in the system browser session (not an embedded web view):
   `GET <authorize>?client_id=<id>&redirect_uri=<uri>&scope=policy:belfry-event&state=<state>&code_challenge=<challenge>&code_challenge_method=S256`
   Optional `prompt=none` for a silent attempt (the server answers `error=login_required`).
3. The person types their e-mail and a mailed 6-digit code (or is already signed in to
   `belfry.<domain>` in that browser). The server redirects to
   `<redirect_uri>?code=…&state=…` or `?error=…&state=…`.
4. Check `state` equals the one sent. `error=access_denied` → "Sign-in was cancelled."; any
   other error → a fixed "Not signed in" message (never echo the URL's text).
5. `POST <token>` with JSON `{grant_type:"authorization_code", code, client_id, redirect_uri,
   code_verifier}`. `client_id` and `redirect_uri` MUST be byte-identical to step 2.
   Answer: `{"bunker_url":"bunker://<signer pubkey>?relay=wss://…&secret=…", "token_type":"bunker",
   "pubkey":"<member hex>", "npub":"…"}`. Errors: `{"error":"invalid_grant" | "app_not_approved"
   | "own_key" | …}` with 4xx; map each to a fixed message.
6. Generate a **client key** (random secp256k1 secret) for this device, kept in secure storage
   and reused for this session. Connect to the bunker (NIP-46, section 3).
7. Cache the member's pubkey (`pubkey` from the token answer, else `get_public_key`) so the
   app opens offline.

**Which apps may sign in.** `connect.py` gives a session only to approved apps: the belfry's own
web apps (`https://<domain>/<app>/`) and addresses an admin approved. A return address MUST be
`https://` (or `http://localhost`). A native app's custom-scheme redirect is therefore refused
today: see `SERVER-NEEDS.md` **(Q2)**.

**Sign-out**: forget the bunker URL and client key, `POST <revoke>` `{token, client_id}` (best
effort, 3 s; the connect endpoint just answers ok), wipe all local data (events, outbox,
decrypted messages), optionally open `<logout>?return_to=<redirect_uri>` to end the browser
session.

## 3. The remote signer (NIP-46)

- Parse `bunker://<remote-signer-pubkey>?relay=<wss>&relay=…&secret=<s>`.
- Requests are kind 24133 events from the client key, `p`-tagged to the remote signer, content
  = NIP-44 v2 encrypted JSON-RPC `{"id","method","params"}`; answers likewise
  `{"id","result"|"error"}`. Subscribe on the bunker relays to `{kinds:[24133], "#p":[client
  pubkey]}`. (nostr-tools' `BunkerSigner` also accepts NIP-04 answers; clients SHOULD try
  NIP-44 first and MAY fall back to NIP-04 for decrypting answers.)
- First `connect` with params `[remote-signer-pubkey, secret]`; answer `"ack"` (or the secret).
- Methods used: `get_public_key`, `sign_event` (param: the unsigned event JSON as a string, with
  `pubkey` = member), `nip44_encrypt [peer, plaintext]`, `nip44_decrypt [peer, payload]`,
  `nip04_decrypt [peer, payload]` (old DMs only).
- Every request has a **20 s timeout**. On a timeout the connection is rebuilt and the request
  fails (the outbox retries later). A phone that slept may hold a dead socket without knowing.

## 4. Relays

Two relays carry the chat (`src/core/sync.ts`):

- **groups** (NIP-29, zooid): channels and everything in them.
- **main** = the community relay (members only): profiles (kind 0), calendar, proposals' texts,
  and the member's DMs and e-mail (gift wraps), delivery reports.

Connection rules:

- NIP-42: when a relay sends `["AUTH", challenge]`, sign kind 22242 with tags
  `[["relay", url], ["challenge", c]]` and send `["AUTH", event]`; after `["OK", id, true]`
  re-send the subscriptions. A publish answered `auth-required:` → authenticate, publish once more.
- Reconnect with backoff `min(30 s, 0.8 s × 2^attempt)`; reset attempts on wake-ups.
- Wake-ups: network back online, app back in the foreground, a **15 s watchdog** while signed
  in (reconnect closed relays; flush if anything is queued). Going offline drops the sockets.

Subscriptions (resent after every (re)connect and AUTH; `since` overlaps to catch late events):

| Relay | Filter |
|---|---|
| groups | `{kinds: KINDS_GROUPS, since: latest(KINDS_GROUPS) − 3600, limit: 2000}` |
| main | `{kinds: [0, 31922, 31923, 31925, 30023, 5], since: latest − 3600, limit: 2000}` |
| main | `{kinds: [1059], "#p": [me], since: latest(1059) − 3 days, limit: 1000}` (wraps are back-dated up to 2 days) |
| main | `{kinds: [4], "#p": [me], since: latest(4) − 3600, limit: 500}` and the same with `authors: [me]` |

`KINDS_GROUPS = [0, 39000, 39001, 39002, 9, 1111, 7, 9007, 9002, 9008, 9000, 9001, 9005, 9021, 9022, 1068, 1018, 5, 1985, 30078, 2100, 2101, 2102, 2103, 8534, 8535, 8536, 8538]`.
A chat-only client MUST subscribe at least to `0, 39000-39002, 9, 1111, 7, 5, 9000, 9001, 9002, 9005, 9007, 9008, 9021, 9022, 1985, 30078`.

Access: the groups relay decides whether someone is in. A `CLOSED` or refusal whose reason starts
with `restricted` or `blocked`, or mentions `pass`/`member`, means "no access (yet)"; after the
groups relay's first EOSE the person is in. Guests (section 13) are in on the groups relay and
refused by the community relay: only the groups relay's verdict counts.

First channel: if after the groups relay's EOSE there is no 39000 at all, the client creates
`general` (9007 then 9002 `name=general`, `about="Everything about <name>. Say hi 👋"`), once.

Events are stored locally by id (dedupe) and every view is derived from the local log (section 6).

## 5. The outbox

Every write is saved locally **before** anything goes on the network, and shows at once
(`src/core/sync.ts`, `store.ts`):

- An outbox item: `localId`, `target` (`groups` | `main`), `kind`, `content`, `tags`,
  `created_at`, attachments, `status` (`queued` | `failed`), `tries`, `error`, optionally a
  pre-signed event (`signed`, gift wraps) and the DM it carries (`dm`).
- `created_at` MUST strictly increase per client: `max(last + 1, now)`.
- Every queued event gets the client tag appended: web `["client","osv-village"]`; native apps
  `["client","belfry-ios"]` / `["client","belfry-android"]`.
- Unsent items show in the feed as if published, marked: "Sending…" (never tried), "Waiting for
  connection…" (tried), or "Not sent: <reason> · Retry" (failed). Retry → `queued`, flush.
- **Flush** (one at a time; a request during a flush runs it again after): walk items by
  `created_at`; skip `failed`; skip items whose target is **stalled** in this pass; sign (if not
  pre-signed), upload attachments, publish (15 s for the connection, 15 s for `OK`).
  - `OK true` → remove the item; the signed event joins the log.
  - Error starting `duplicate:` → counts as sent; remove.
  - **Permanent** (`^(blocked|invalid|restricted|pow|duplicate|error):` or
    `/not allowed|denied|unauthori[sz]ed/i`) → `failed`, `tries+1`, keep the reason; does not
    block later items.
  - Anything else (timeouts, `auth-required:`, `rate-limited:`, no connection, upload errors) →
    stays `queued`, `tries+1`, and its target is stalled for this pass (order kept per relay;
    other relays continue).
- Flush runs on: enqueue, relay connected, online, foreground, and every 15 s while something is
  queued. The outbox and its attachments MUST survive app restarts.
- Pre-signed gift wraps (DMs, e-mail) go through the same outbox (`enqueueSigned`). A DM counts
  as sent once no wrap for **someone else** is left (the self-copy may follow).
- Attachments (Blossom BUD-02): `PUT <blossom>/upload` with the bytes, `Content-Type`, and
  `Authorization: Nostr base64(kind 24242 {content:"Upload <name>", tags:[["t","upload"],
  ["x",sha256hex],["expiration",now+600]]})`. Then add
  `["imeta","url <url>","m <mime>","size <n>","x <sha256>","dim <w>x<h>","alt <name>"]` and
  append the URL on its own line to the content.

Vectors: `outbox.json` (error classes, a multi-round sequence).

## 6. Event log and derived state

Everything is a pure function of the local event log plus queued outbox items.
Ordering everywhere: `created_at` ascending, ties by `id` ascending (string compare).

**Deletion** (`deleted()` in `model.ts`): an event id is deleted if a kind 5 by **the same
author** lists it in an `e` tag (or its address in an `a` tag, `kind:pubkey:d`), or a kind 9005
(moderator removal; the relay only accepts those from moderators) lists it in an `e` tag.

**Profiles** (kind 0, latest per pubkey): `name = display_name || name`, `picture`, `nip05`.
A guest's name comes from the 9000 that admitted them (`name` tag, ≤100 chars) until they have
a profile. Display name: "You" for me; else name, else the nip05's local part, else the first 12
chars of the npub + "…". `realName` (for e-mail From lines and mentions): never "You".

## 7. Channels (NIP-29)

Derivation (`groups()`), processing events in log order; the group id is the `d` tag for
39000-39003, the `h` tag otherwise:

- Metadata `name`, `about`, `picture` from 9007, 9002 and 39000: per field, the latest wins.
  Access `closed` / `open` tags and `prompt` likewise. Default name = the id.
- Admins: the author of any 9007 (the creator; Belfry's relay patch) plus every `p` of 39001.
- Members: the `p` tags of the latest-processed 39002 replace the set; then 9000 adds `p`, 9001
  removes `p`; any kind 9 author is added; 9021 adds its author (open group) or files an
  application (closed group); 9022 removes its author.
- Applications (closed groups): the latest 9021 per person, unless they are a member or a 9000 /
  9001 for them is at least as recent.
- Type by id prefix: `ws-` or `ev-` = event, `pod-` = pod, `prop-` = proposal, else channel.
- Parent (pods, proposals): the `h` of the first kind 9 carrying `["pod", id]` or
  `["proposal", id]` outside the group itself; default `general`.
- `lastActivity` = latest kind 9 in it (else its first event).
- A 9008 (delete group) with that `h` removes the group.
- Order: `general` first, then by `lastActivity` descending.

Actions (vectors `actions.json`): create = 9007 `[["h",id]]` then 9002 `[["h",id],["name",…],
["about",…]]`, id = `slug(name) + "-" + 4 hex`; edit = 9002; join = 9021 (content = answer to
the prompt for a closed group); leave = 9022.

Vectors: `groups.json`.

## 8. Messages, reactions, threads

**Messages**: kind 9 with `["h", group]`, not deleted, by log order. Media: each `imeta` tag
(fields `"key value"`); keep only `url` starting with `http:`/`https:`; the URLs are cut out of
the text, which is then trimmed. Topics: `t` tags, lowercased, deduplicated.
Special posts: a message with an `a` tag of a calendar event (31922/31923) is an event card; with
`["pod",id]` a pod card; with `["proposal",id]` a proposal card; `["client","belfry-mail"]` is a
member's e-mail posted by the bridge ("via e-mail", `subject`, the leading `**<subject>**` line
removed from the text); from the groups key with `mail-from` an inbox card; from the groups key
with `["client","belfry-mail-out"]` an answer sent as the channel. A native client MAY show
cards as plain messages at first (they carry readable text).

**Posting** (`postMessage`): `kind 9`, content = text, tags `["h",g]`, then `["t",x]` for: the
open topic (if any), `announcement` (admins only), and each hashtag in the text (deduplicated,
in that order); then mention `p` tags (section 9).

**Day separators**: a separator before the first message and whenever the local calendar day
changes. **Grouping**: a message starts a new block (avatar + name + time) after a day change, a
different author, or more than 300 s since the previous message.

**Reactions** (NIP-25): kind 7 in the group, `["h",g],["e",message],["p",author],["k","9"]`,
content = the emoji. Interpretation: target = the **last** `e` tag; `+` or empty = 👍;
content longer than 16 UTF-16 code units is ignored; per message, per emoji, the set of
reacting keys; sorted by count descending (ties: first seen first). Tapping my reaction again
removes it: kind 5 `[["h",g],["e",<my reaction id>],["k","7"]]` (if my reaction is still in the
outbox, it is not sent at all). Default emoji row `👍 ❤️ 😂 🎉 🙏 👀`, the person's most used first.
A reaction on a **reply in a thread** (2026-11-18) is the same event with `e` = the reply's id,
`p` = its author and `k` = "1111": `k` is always the kind of the event reacted to (NIP-25), never
hard-coded. Readers key on the last `e` tag and never filter on `k`; a reply shows its reactions
under it, and holding it offers the same reactions as a message.
Vectors: `reactions.json`, `reply-reactions.json` (ours: copy to Android and the web).

**Threads** (NIP-22, `postThreadReply`): kind 1111 in the group:
`["h",g],["E",root.id,"",root.pubkey],["K","9"],["P",root.pubkey],["e",root.id,"",root.pubkey],
["k","9"],["p",root.pubkey]`, then hashtags, then mention `p` tags (skipping the root author).
A reply belongs to the root named by its **`E`** tag. Replies never show as channel messages.
Per root: count, latest time, distinct authors in order.

- **Inline thread**: long-press a message → react or **Reply**. Reply unfolds the thread under
  the message: the **latest 3 replies**, "Show N earlier replies" for the rest, a reply box, and
  Hide. A message with replies shows a chip: up to 3 faces, "N replies", time of the latest.
- **Resurfacing**: an older thread shows again in the feed **at its latest reply** when at least
  one channel message came strictly between the root and that latest reply: a line "<last
  author> replied to <root author>: “<root snippet, 80 chars>”" with the reply's first 140 chars.
  Tapping it unfolds the thread there. Feed order: by time; at equal times messages first.
- Guest joins (section 13) are feed items too.

Vectors: `threads.json`, `messages.json`.

**Delete my message**: kind 5 `[["h",g],["e",id]]`.

## 9. Mentions, hashtags, Markdown

**Mentions** (NIP-27): in the text as `nostr:npub1…`. On send, every valid npub in the text
becomes a `["p",hex]` tag (deduplicated, first appearance order; invalid ones skipped).
Belfry e-mails mentioned people (`mentions.py`). Composer: typing `@` plus up to 30
letters/digits/`_.-` right after a space or at the start opens a picker of people whose name has
a word starting with the query; a pick inserts `@Name ` and on send each picked `@Name` (longest
names first) becomes `nostr:<npub>`. Shown as `@<realName>` (highlighted when it is me).

**Hashtags**: `(^|[^\p{L}\p{N}_&/])#([\p{L}\p{N}_][\p{L}\p{N}_-]{0,48})`, lowercased,
deduplicated. Pinned topics of a channel: the latest kind 1985 with `["L","#t"]` in the group;
its `["l",topic,"#t"]` tags in order.

**Markdown subset** (never rendered as HTML): blocks = paragraphs (single newlines are line
breaks), `#`..`###` headings, `-`/`*`/`+` and `1.`/`1)` lists, `>` quotes, ``` fences; inline =
`**bold**` `__bold__` `*italic*` `_italic_` `` `code` `` `~~strike~~` `[text](url)` (only
`https?://` and `mailto:` become links; others stay literal) and bare `https?://` URLs (trailing
`.,;:!?'")` not included). The exact algorithm (regexes, precedence, the quirks it keeps, e.g. a
fence right after a paragraph line stays text, `snake_case` italicizes) is pinned by
`markdown.json`; compare after merging adjacent text nodes. Plain text nodes in chat messages
are further split into mentions and #topics (same file).

Vectors: `mentions.json`, `markdown.json`.

## 10. Direct messages and e-mail

(`src/core/dm.ts`, `mime.ts`.) All on the **community relay**; decrypted messages are kept on
the device only and wiped at sign-out.

**Receiving**: for each kind 1059 `p`-tagged to me: decrypt the content with NIP-44
(`peer = wrap.pubkey`) → a seal (kind 13; MUST verify its signature) → decrypt its content
(`peer = seal.pubkey`) → the rumor. Drop it if `rumor.pubkey ≠ seal.pubkey`. Kind 4 (NIP-04,
read only) from or to me: peer = the other side. Remember processed wrap ids. If decryption
times out (signer away) stop and try again later; other failures mark the wrap as seen.

**Conversations** (`Conv` key):
- Nostr: `n:` + the sorted pubkeys of everyone in the rumor (author + `p` tags) minus me,
  comma-joined (`n:<me>` for notes to self).
- E-mail: `m:<address>|<subject key>`; `m:<address>` alone = a new e-mail not yet sent.

**NIP-17 send** (kind 14 rumor: `pubkey=me`, `tags=[["p",peer]…]`, `content=text`, id computed,
unsigned): seal = kind 13 signed by me (through the signer), content =
`nip44_encrypt(recipient, rumor JSON)`, `created_at` random up to 2 days in the past, no tags;
wrap = kind 1059 signed by a fresh one-time key, `["p",recipient]`, content = NIP-44 of the seal
with the one-time key, `created_at` back-dated likewise. One wrap per recipient **and one for
me** (other devices see what I sent). All wraps go to the outbox (target main); the message
shows at once as pending.

**E-mail (Nostr Mail)**, through the bridge (`_smtp` key):
- Incoming: a 1301 rumor from the bridge with `mail-from` (sender address), `email-id`,
  `subject`, `belfry-auth` (`pass` = DKIM/SPF aligned, shown as verified), content = the RFC 2822
  message, or empty with `x`, `url`, `decryption-key`, `decryption-nonce` for a large one stored
  on Blossom (AES-256-GCM; key and nonce base64).
- Text = the new part of the mail (section 10.1); `fromName` from the `From` header.
- **Thread key**: base subject = the subject with leading `re fw fwd aw sv tr wg antw rif r`
  prefixes removed (case-insensitive, optional `[n]`, any spaces before `:`, repeated); subject
  key = `encodeURIComponent(lowercase(base) with whitespace runs → one space)`, or `-` when
  empty. A mail joins the thread that its `In-Reply-To` (first) or `References` (last to first)
  names among known mails **with the same address**; else the thread of its subject key.
- Sending: needs my address (`<username>@<domain>`, from my nip05) and the bridge key. Build the
  mail (section 10.1); rumor kind 1301 tags `[["email-id",uuid],["mail-from",me@domain],
  ["rcpt-to",to],["subject",s]]`, content = the raw mail; wrap to the bridge and to me. In a
  thread: answer its last mail with `Re: <base subject>`, `In-Reply-To` = that mail's
  Message-ID, `References` = its references + its id. A new mail needs a subject and becomes
  the thread `mailThreadOf(to, subject)`.
- Delivery reports: kind 7679 from the bridge on the community relay, `["r", email-id]`,
  `ephemeral-pubkey` tag; content = NIP-44 (with that ephemeral key as peer) of
  `{status: delivered|failed|delayed|queued, details?, smtp_response?}`. Query
  `{kinds:[7679], authors:[bridge], "#r":[open ids]}` 3, 10, 30 and 90 s after a send is out.
- Unread: per conversation, messages not mine newer than the last read time (local only).
- Starting a conversation: a member's name or nip05, a 64-hex key, `name@<domain>` (resolved
  by NIP-05; else e-mail), or any other address (e-mail).

### 10.1 MIME

Reading: headers (first occurrence wins, folded lines joined), RFC 2047 encoded words (B and
Q), `base64` / `quoted-printable`, `multipart/*` (depth ≤ 8), attachments (a disposition of
`attachment`, or a name on a non-text part). Text = the plain part, else the HTML part as text;
then the new part only: stop at a line `On … wrote:`, `Le … a écrit :` or `----- Original
Message -----`, drop lines starting with `>`, collapse 3+ newlines. Writing: UTF-8,
`multipart/alternative` with the text as written (`text/plain`) and the Markdown rendered as
escaped HTML (`text/html`), both base64 (76-char lines); headers `From: "<name>" <addr>`,
`To: <addr>`, `Subject` (encoded word if not ASCII), `Date`, `Message-ID: <uuid@domain>`,
optional `In-Reply-To`/`References`, `MIME-Version: 1.0`.

Vectors: `mail-threads.json`, `mime.json`, `events.json` (gift wraps).

## 11. Seen events and "active this month"

Opening a channel publishes, **at most every 6 hours per channel** (checked against my latest
seen event and the last one sent from this device), kind 30078 `[["d","seen:<id>"],["h",<id>]]`,
empty content. A closed pod I'm not a member of is not marked.

`recentlyActive(id)`: the people with a seen event for that channel, or a kind 9, 1111 or 7 in
it, in the **last 30 days**; with each one's latest time; most recent first; if the channel has a
member list (members ∪ admins non-empty) only those people. The channel header shows "N active
members this month" (or "Nobody active this month yet") and their avatars. Vectors:
`recently-active.json`. See **(Q4)** about card-posting keys counting as members.

## 12. Admin rights and channel settings

`canAdmin(channel)` = I am one of its admins (section 7) **or** a community admin: a key in
belfry.json `admins` (64-hex only) or in `access.admins`. Unknown channel → false. Vectors:
`can-admin.json`.

Admins see **Settings**: name and description (9002 with `name`, `about`), and the **shared
inbox** switch: kind 30078 `[["d","belfry:inbox:<id>"],["h",id]]` content `{"on":true|false}`; the
setting counts only from the channel's own admins (latest wins). Until 2026-11-21 the `d` was
`belfry:inbox` alone, so one admin's switch for a channel replaced theirs for every other (a 30078
is keyed on kind + author + `d`; OSV's #hello lost its inbox): readers take the new `d`, or the old
`d` whose `h` is the channel, latest wins; writers write only the new `d` (docs/mail.md @73a414f). With it on, anyone can e-mail
`<id>@<domain>`; otherwise members can, and their mail shows as their message.
Announcements: admins may tag a message `["t","announcement"]` ("📣 Announcement", e-mailed to
followers); the tag counts only from the channel's admins.

## 13. Guests and invites

- **Member link**: the web chat's address for the channel, `<chat url>#/c/<encoded id>`. Shown
  as text, QR code and share sheet.
- **Guest link** (30 days, this channel only): `POST <api base>/channel-invites` with JSON
  `{"channel": id}` and a NIP-98 header (`Authorization: Nostr base64(kind 27235 event)`, tags
  `[["u", exact url], ["method","POST"], ["payload", sha256hex(body)]]`, `created_at` now).
  Answer `{url, days, expires_at}`; errors `{error, message}` with `error` in `invalid`,
  `unsupported`, `guest` (guests can't invite), `no_channel`, `not_allowed`, `refused`,
  `unauthorized`: show a fixed message per `error`. Any member may make one (Belfry checks).
- **Guest joins**: a kind 9000 in the group with `invited-by` (from the groups key, `guests.py`),
  tags `["p",guest,"member"]`, `["name",…]`, `["guest",<end date>]`. The feed shows "<name>
  joined as a guest, invited by <inviter>" at its time. A 9001 with `["guest","ended"]` removes
  them.
- An empty channel shows "<name> is new · No messages yet. Bring the people who belong here,
  then say hi." with an **Invite people** button.

## 14. Search

Every word of the query (accents and case folded) must appear in the message text, the author's
display name or an attachment name. Scope: this channel or all channels. Newest first, at most
200. A result opens its channel on that message.

## 15. Errors, privacy, security

- **Never render text taken from a URL** (query, fragment, redirect parameters): show fixed
  messages chosen by a key. Server error bodies are mapped by their `error` code too.
- Never log or display secrets (bunker URL secret, client key, codes).
- The client key and bunker URL live in the platform's secure storage (Keychain / Keystore).
- Verify signatures of relay events before storing them (a relay could forge); verify seals
  always.
- Links in messages: only `http(s)` and `mailto` open; everything else stays text.
- Images from `imeta` load only over `https` (http allowed for local development).

## 16. Platform choices (where native differs from the web)

| Web chat | iOS app | Why |
|---|---|---|
| Hash routes, ☰ drawer, laptop sidebar ≥ 900 px | `NavigationSplitView`: channel list (sidebar) → feed; on iPhone a stack with swipe-back | System navigation |
| Custom pull-down header (peek / full) | Tapping the title opens a **sheet with medium and large detents** (about, active members, members, settings) | Sheets with detents are the iOS idiom |
| Long-press opens a bottom sheet with emojis | `.contextMenu` with a reaction row and Reply / Copy / Delete | System menu, haptics |
| "Search" screen | `.searchable` on the channel list (all channels) and on a channel | System search field |
| Copy / `navigator.share` | `ShareLink`, `UIPasteboard`, CoreImage QR | System share sheet |
| Redirect back to the page | `ASWebAuthenticationSession` with the app's URL scheme | Needs SERVER-NEEDS item 1 |
| IndexedDB | SQLite (SwiftData not used: plain tables, testable) | Offline, survives restarts |
| Enter sends on keyboards | Return adds a line; the send button sends | iOS messaging convention |
| Pull to refresh: none (live) | `.refreshable` reconnects and re-subscribes | Expected gesture |

Android should make its own platform choices against the same protocol rules.

## 17. Test vectors

`vectors/*.json` are generated from the web chat's own code by
`tools/vectors/build.mjs` (needs a village-app checkout); where the logic lives in a component
or private state, `tools/vectors/gen.ts` copies it line for line. Each file has `about`,
`people` (names → pubkey, secret, npub; deterministic test keys) and cases:

| File | Checks |
|---|---|
| `nip44.json` | the official NIP-44 v2 vectors (sha256 `269ed0f6…5040`) |
| `events.json` | event id, BIP-340 verify, bech32, NIP-59 unwrap (DM, e-mail, forged rumor) |
| `groups.json` | channel derivation |
| `messages.json` | feed, deletion, media |
| `reactions.json` | reaction aggregation and undo |
| `reply-reactions.json` | a reaction on a thread reply: the tags written (`k` = 1111) and how it is read |
| `threads.json` | thread grouping, inline window, feed with resurfacing and guest joins |
| `mail-threads.json` | base subjects, thread keys, thread assignment by references |
| `mentions.json` | mention tags, picker, substitution, hashtags |
| `actions.json` | the exact events each action queues |
| `recently-active.json` | active this month, my seen |
| `can-admin.json` | admin rights |
| `outbox.json` | error classes (refused uploads: 19.17, an Android addition), per-relay order, retry, duplicate |
| `markdown.json` | the Markdown subset as a tree |
| `mime.json` | reading e-mails |
| `channel-refs.json` | naddr encode / decode, channel references in previews (19.14; Android addition, made by `tools/vectors/channel-refs.mjs` with the web's nostr-tools) |

Rules for comparing: ids and keys are hex; sets are given sorted; `_label` fields are for humans.

## 18. Open questions

1. **API base.** Live `belfry.json` documents have no `api.base`/`api.channel_invites`; the web
   chat hard-codes `https://belfry.<domain>/api/v1`. Will belfry.json publish `api.base`, and is
   `pass.<domain>/api` still valid for `channel-invites`?
2. **Native redirect URI.** `/connect` accepts only `https://` return addresses of approved apps.
   A native app needs either a custom scheme (`belfry://connect`) approved by default, or a
   universal link on a domain Belfry controls. See `SERVER-NEEDS.md`.
3. **Refresh / expiry.** The token answer has no refresh token and no expiry; the web stores
   `refresh_token` if present. How long does a bunker session live, and how does a client learn
   it was revoked (signer answers an error? which one)?
4. **Card keys as members.** `recentlyActive` says it excludes "the keys that post e-mail or
   drop-box cards", but `groups()` adds every kind 9 author to the members, so the groups key
   counts as an active member once it posted a card (`recently-active.json` pins today's
   behaviour). Should 9 authors who are the groups key or bridge be excluded?
5. **Member link for native apps.** The member invite link is the web chat's URL. Should a native
   app claim it (universal links on `<domain>/chat/`) so links open in the app?
6. **Markdown quirks.** `snake_case_word` renders italic and a fence right after a paragraph
   line stays text. Keep (all clients identical) or fix in all clients?
7. **Push notifications.** None today. A native app needs a push relay (APNs/FCM) fed by the
   belfry for mentions, DMs and e-mail. See `SERVER-NEEDS.md`.
8. **NIP-46 encryption.** Does Keycast answer in NIP-44 only, or may it answer NIP-04?
9. **Client tag.** Should native apps send `["client","belfry-ios"]` or reuse the web's value?

---

## 19. Additions since the iOS spec

Written for the Android app (2026-11-10) from the web chat's source at `belfry-chat` 85ccbd4
(`src/core/model.ts`, `actions.ts`, `people.ts`, `ui/Chat.tsx`, `ui/MailPost.tsx`). Everything
here is protocol, not layout, and is meant to be ported back into sections 7 to 13. The Android
core implements it in `core/src/main/kotlin/sh/belfry/core/model/` (`World`, `Actions`); the iOS
core in `Sources/BelfryCore/Model/` (`Derive` + its extensions `Events`, `Proposals`,
`ChannelLine`, `ChannelRefs`, `Access`, `People`, `Actions2`), since 2026-11-11. `vectors/` is
kept identical in both repositories (open-belfry/ios, formerly opencollective/belfry-ios, and opencollective/belfry-android)
and this file differs only in this paragraph and the (iOS) notes that end 19.19 and 19.20:
change both in both. Android's 19.21 (web changes of 2026-11-11 / 12) and 19.22 (snapshots built
on the one before), 19.23 to 19.25 are not ported here yet. 19.26 (guest mode) is Android's text
with the (iOS) notes at its end. 19.31 (five places, names, roles), 19.32 (the charter) and 19.33
(e-mail threads in a channel) were written here on 2026-11-16 for the web and Android to follow.

`KINDS_GROUPS` (section 4) now also has **1010** (edits).

### 19.1 Message edits (kind 1010)

- Edit **my own** message (kind 9) or thread reply (kind 1111): a kind 1010 event in the group,
  `[["h",g],["e",<message id>],["k","<kind of the message>"], <kept imeta tags…>, ["t",topic]…,
  <mention p tags of the new text>]`, content = the new text, then the kept media URLs, one per
  line (`[text, ...urls].filter(non-empty).join("\n")`).
  - Kept from the **original** event: every `imeta` tag, and every `t` tag that the text shown
    before the edit did not spell as a #hashtag (the topic it was sent in, `announcement`).
    `t` tags = those kept ones, then the hashtags of the new text (deduplicated, lowercased).
- Reading: per message id, the edit with the greatest `created_at` (ties: greatest id) that is
  not deleted and **whose author is the message's author**. The message is then shown with the
  edit's content, `imeta` and `t` tags (parsed exactly like a message), keeps its own id, author
  and time (reactions, threads and links hang off the original id), and is marked "edited"
  (with the edit's time). Clients that do not know kind 1010 show the first version.
  (The web picks the latest 1010 of any author and then drops it if the author differs, so a
  later foreign 1010 hides the author's own edit there; Android ignores foreign edits first.
  Suggested for all clients.)
- An edit can be deleted by its author (kind 5): the previous edit, or the original, shows again.
- Only a plain message can be edited: mine, already sent (not in the outbox), with text, and not
  an event / pod / proposal card, an e-mail, an inbox card or an answer sent as the channel.

### 19.2 Deleting my message

Kind 5 `[["h",g],["e",id]]` as before. The client MUST ask first, in the app (no system
dialog), showing the message: author name and the first 240 characters of the text with
`nostr:npub…` runs replaced by `@…` (or "A photo or file" / "N photos or files" when it has no
text), and "It disappears for everyone, with its reactions. This can't be undone."

### 19.3 Guests: labels, agents, lines that disappear

- The join event (kind 9000 with `invited-by`, section 13) may carry `["agent","1"]` (an agent
  invited by a member: "joined as an agent") and `["unsaved","1"]` (an account without an e-mail
  yet: "guest · not saved").
- The belfry labels a guest with kind 1985 events in the same group:
  `["h",g],["L","belfry/guest"],["l","saved","belfry/guest"],["p",guest]` once they proved an
  e-mail address (clears "not saved"), and `["l","member","belfry/guest"]` once an admin made
  them a member (`POST /admins`): from then on they are **not called a guest** anywhere (chips,
  profile, members list); their join line stays in the feed.
- A guest who was removed (9001 for them, at or after the join) **without ever writing** in the
  group (no kind 9 or 1111 by them) leaves no join line.
- "Am I a guest": some join of mine, in any group, without the `member` label. Guests cannot
  create guest links; a guest's profile has no "Message" button; a guest cannot be made admin while every join of
  theirs is unsaved ("This guest has no e-mail yet…"); an agent never ("An agent cannot be an
  admin."). The server answers the same with `guest_not_saved` / `agent` / `not_member`.

### 19.4 Guest links without a code

(`src/core/auth.ts` inviteInfo / joinAsNew, `src/core/sync.ts` joinWithAccount, `src/ui/Login.tsx`
JoinScreen, `src/ui/Invite.tsx`; server `guests.py`.) This replaces the hand-off code of earlier
versions: there is no `/api/guest-sessions` any more.

- **The link**: `https://chat.<domain>/join/<token>` (the web chat also reads `…/#/join/<token>`).
  `<token>` matches `[A-Za-z0-9_-]{20,}`. A native app registers for these links (Android App
  Links, iOS universal links) and MUST take only the domain and the token from the address;
  nothing else of the address is ever shown.
- **Making one** (any member, not a guest): `POST <api.channel_invites>` (NIP-98) with
  `{"channel": id, "people": 1 | 50, "link_days": 1 | 7 | 30}` (defaults 1 and 1). Answer
  `{url, agent_url?, days, people, link_days, expires_at}`; `days` is how long a guest stays
  (30). Errors as in section 13. The invite sheet offers "How many: one person / up to 50" and
  "Link works for: 1 day / 1 week / 1 month", shows the link as text, QR code and share sheet.
- **Reading one** (no sign-in): `GET <api.channel_invites>/<token>` →
  `{community, channel, channel_name, about, inviter, state, days}`; `state` is `open`, `used`,
  `expired` or `revoked` (fixed messages: "This invite was used already / has expired / was
  withdrawn. Ask for a new one."). 404 → "This invite link is not known here. Ask for a new one."
- **Joining as someone new** (not signed in): the device makes a **session key** (a fresh
  secp256k1 secret), and sends `POST <api.channel_invites>/<token>/join` with body
  `{"name": "<their name>"}` and a NIP-98 header **signed by that session key** (not by a
  member key: there is none yet). Answer `{bunker_url, channel, pubkey?}`: the belfry made the
  account in its signer and bound its first NIP-46 session to the session key, which is from
  then on the client key of section 3. The guest is in `channel` only, `saved: false`.
  - **One session key per invite**, kept in secure storage until the join succeeds: the server
    is idempotent per signing key, so a second tap, a retry after a timeout or an app restart
    gets the **same** account, never a second one. Forget the key after success.
  - `409` (the key is another account's in the signer): forget the key; the next try makes a new
    one. Other errors by `error` code: `name_needed`, `closed`, `unsupported`, `relay`, `failed`.
- **Joining with an account** (signed in, member or guest): the same `POST …/join` with body
  `{}` and a NIP-98 header signed **as the member** (through the bunker). Answer
  `{channel, already, guest?}`: the account gets the channel (a member: a 9000 in the group; a
  guest: one more guest pass on the same person); `already: true` when they were in (the link
  is not used up). No second account is ever made. A link opened while signed out is kept
  (pending invite) through sign-in and used right after.
- A guest saves their account with `POST <api>/guest/save` `{email}` then
  `POST <api>/guest/save/verify` `{email, code}` (both NIP-98 as the guest); the groups key then
  labels them `saved` (19.3).
- **Since 2026-11-12 a client opening a link signed out sends `{}`, not a name** (guest mode,
  19.26). The `{"name"}` body still works (older clients).

### 19.5 Profiles: tags and places (kind 30078, `d` = `belfry:profile`)

- One replaceable event per member on the **community relay** (members only):
  `[["d","belfry:profile"]]`, content JSON
  `{"tags":[…],"share":"city"|"country"|"none","place":{"id","name","region","country","lat","lon"}}`.
  The newest per author counts. Other keys may be there (the server and website write
  `headline`, a string, and `links`, `[{url, label}]`): saving starts from my latest event's
  parsed content and overwrites only `tags`, `share`, `place` (`place` removed when not shared);
  every other key is kept as it is (lead, 2026-11-21; iOS told).
- Tags: trimmed, lowercased, leading `#` removed, whitespace runs → `-`, only letters, digits,
  `_`, `-` kept, at most 32 characters each, deduplicated, at most 30.
- `share`: anything but `country` / `none` reads as `city`. `none` → no place. `country` → only
  `{country}`. A place needs `country` matching `^[A-Z]{2}$`; `id` ≤ 40, `name`/`region` ≤ 80
  characters, `lat` (|x| ≤ 90) and `lon` (|x| ≤ 180) rounded to 2 decimals. A place is a city's
  point from the belfry's list (`GET <api>/places?q=&limit=8`, no auth; answer
  `{places:[…], attribution}`) or one a member added (`POST <api>/places` NIP-98
  `{name,country,near:<id of the nearest listed city>}` → `{place}`; error `bad_country`).
  Never the device's GPS.
- Suggestions when adding tags: every member's tags by use (ties alphabetical).
- Name, about (Markdown), picture stay in kind 0 on the community relay: saving keeps the other
  fields of my latest kind 0 and sets `name` = `display_name` (≤ 100) and `about` (≤ 2000);
  a new picture is uploaded (resized to 512 px, JPEG) and set as `picture`.
- "Admin of the belfry" switch on a profile (belfry admins only): `POST <api>/admins` NIP-98
  `{pubkey, admin}`; errors `not_member`, `guest_not_saved`, `agent`, `last_admin`,
  `not_admin`, each with a fixed message. Afterwards reload `belfry.json` (its `admins`).

### 19.6 Special posts (precise rules)

A kind 9 message is, in this order of precedence:

1. **Inbox card**: author = the groups key, has `mail-from` and `["client","belfry-mail"]`.
   Tags: `mail-from`, `mail-name`, `subject`, `message-id`, `belfry-auth` (`pass` = verified),
   optional `["mail-original", https url, key, nonce]` (the whole mail, AES-256-GCM on Blossom).
2. **Sent as the channel**: author = the groups key with `["client","belfry-mail-out"]`; tags
   `e` (the card it answers), `mail-to`, `subject`, `sent-by` (the member who wrote it).
3. **Event card**: first `a` tag starts with `31922:` or `31923:`.
4. **Pod card**: `["pod", id]` with id starting `pod-`. 5. **Proposal card**: `["proposal", id]`
   with id starting `prop-`.
6. **Member's e-mail**: `["client","belfry-mail"]` (not from the groups key): "via e-mail",
   `subject`, optional `mail-original`.

For 1 and 6 the text shown drops a leading `**<subject>**` line. Cards 3 to 5 always show
their author with the line "Created an event / a pod / a proposal". A message with
`["client","belfry-drop"]` from a key without a profile is named "Drop box".

**Inbox card state** (per card id = the `e` tag of the events below, in log order, deleted ones
skipped): kind 1985 with `["L","belfry/inbox"]` and `["l",x,"belfry/inbox"]`: `open` / `closed`
set the status, `assigned` sets the assignee to its `p` tag (none = nobody); each "sent as the
channel" post counts as an answer and turns `open` into `waiting` (shown "Answered").
Actions: `[["h",g],["L","belfry/inbox"],["l","open"|"closed","belfry/inbox"],["e",card]]`;
assigning adds `["l","assigned","belfry/inbox"],["e",card],["p",assignee]`.

### 19.7 Feed layout rules (shared by clients)

- With a topic open the feed has only that topic's messages (no joins, no resurfaced threads);
  the topic `announcement` shows admins' announcements only.
- A message starts a block (avatar, name, time) on a new day, after a non-message item, after
  another author, after more than 300 s, right after a message whose thread is unfolded, and
  always when it is an announcement, an e-mail or a card.
- "Topics a message carries but does not spell" (sent inside an open topic) are shown as chips
  under it, except the open topic and `announcement`.

### 19.8 Pods, events, proposals, drop links, task list (events as the web writes them)

- **Pod**: id `pod-` + slug(name)[:24] + `-` + 4 hex. 9007 `[["h",id]]`; 9002
  `[["h",id],["name",…],["about",…],["open"]]` or `…,["closed"],["prompt",question]`
  (default question "Why do you want to join, and what would you bring?"); then in the parent
  kind 9 `⬡ New pod: <name>[ · <about>]` with `[["h",parent],["pod",id]]`. Admit an applicant:
  9000 `[["h",id],["p",pk,"member"]]`; decline / remove: 9001 `[["h",id],["p",pk]]`.
- **Event (the older shape: still read, no longer written; a new event is a Belfry event, 19.18:
  `d`, chat `ev-<d>`)**: `x` = 8 hex; chat `ws-<x>` (9007 + 9002, about = first line of the description or
  "Chat for this event"); on the **community relay** kind 31923 (timed) or 31922 (all-day):
  `[["d","session-<x>"],["title",…],["h","ws-<x>",<groups relay>],["start",…],["start_tzid",tz],
  ["end",…],["end_tzid",tz],["location",…],["r",https link]]` (all-day: ISO dates, no tzid),
  content = description; then in the channel kind 9 `📅 <title> · <when>[ · <location>]` with
  `[["h",channel],["a","<kind>:<me>:session-<x>",<community relay>]]`.
  Reading: latest per coordinate; deleted by kind 5 `a`; `channel` = the `h` of the first
  non-deleted kind 9 linking it outside `ws-` groups (default `general`); group = its `h` tag or
  `ws-` + d without `session-`. RSVP: kind 31925 on the community relay
  `[["d",sha256hex("<me>:<author>:<d>")[:30]],["a",coord],["e",event id],["status",
  "accepted"|"tentative"|"declined"],["p",author]]`, latest per person. Delete: kind 5
  `[["a",coord],["e",id]]` on the community relay. Upcoming = end (or start) ≥ today 00:00 local.
- **Proposal**: `x` = 6 hex; chat `prop-` + slug(title)[:24] + `-<x>`; text = kind 30023 on the
  community relay `[["d","proposal-<x>"],["title",…],["summary",…],["t","proposal"],
  ["h",chat,<groups relay>],["version","1"],["status",s],["published_at",now]]`; card in the
  parent: kind 9 `📝 Proposal: <title>[ · <summary>]` with `[["h",parent],["proposal",chat],
  ["a",coord,<community relay>]]`. New version: same `d`, `version` + 1, and in its chat kind 9
  `📝 Version N[: note]` with `[["h",chat],["a",coord,relay],["version","N"]]`. Status: the
  latest kind 1985 in its chat `[["h",chat],["L","belfry/proposal-status"],["l",s,
  "belfry/proposal-status"],["a",coord]]` by the author or an admin of the chat or of its
  parent (`draft feedback voting passed rejected closed`; before any label, the text's `status`
  tag). Vote: kind 1068 in its chat `[["h",chat],["a",coord],["version",N],["polltype",
  "singlechoice"],["option","yes","Yes"],["option","no","No"],["option","abstain","Abstain"]]`,
  content `<title> (version N): do you approve?`, opened when the status becomes `voting` (and
  again for a new version under vote); answers kind 1018 `[["h",chat],["e",poll id],
  ["response",option]]`, latest per person; the latest poll counts and voting is open only
  while its version is the text's version.
- **Drop box link**: kind 30078 in the group `[["d","drop:<token>"],["h",g],["expiration",ts],
  ["login"]?,["alt",…]]`, token = 16 random bytes base64url; live while not deleted (kind 5 by
  its author with `e` and `a` = `30078:<author>:drop:<token>`) and `expiration` > now. The page
  is `https://<domain>/drop/<token>`. Choices: 1 day / 1 week / 1 month; anyone / signed in.
- **Pinned topics**: `[["h",g],["L","#t"],["l",topic,"#t"]…]` (kind 1985), the whole list each
  time; any member may pin.
- **Member labels** (per channel): kind 1985 `[["h",g],["L","osv/member-label"],
  ["l",label,"osv/member-label"]…,["p",member]]`, latest per member. (The namespace keeps the
  web's historical name.)
- **Task list** (tasklist.sh): list id = `sha256hex("osv-village:"+group)[:16]`; kinds 2100
  (task, content = title ≤ 300), 2101 (`["e",task],["action","claim|unclaim|done|undone|delete"]`;
  since 2026-11-18 also `assign` / `unassign` with `["p",<hex>]`, 19.41),
  2103 (comment), each with `["t",list id],["h",group]`.
- **Following a channel by e-mail** is not an event: `GET/POST <api>/me/follows` (NIP-98).
- The web chat has **no unread count per channel** (only for direct messages and e-mail).

### 19.9 Engine rules the Android app adds or pins down

- **Subscriptions** follow today's web chat: `KINDS_GROUPS` includes `1010`, and the community
  relay gets one more filter, `{kinds:[30078], "#d":["belfry:profile"], since: latest − 3600,
  limit: 2000}` (19.5). After a disconnect the `since` values are computed again from the log.
- **Mail threads do not depend on arrival order.** Wraps are back-dated at random and read newest
  first, so an answer can be decrypted before the mail it answers. After each batch every
  incoming mail is placed again, oldest first, with the rule of section 10 (the web places a
  mail once, when it is read).
- **Demo mode** (`localOnly`): no relay and no HTTP at all. A flush signs with the local key and
  adds the event to the log; a 9007 / 9002 also yields the 39000 / 39002 a relay would write;
  attachments stay on the device and are addressed as `https://blob.local/<key>` (never
  fetched); e-mails report "Demo mode sends no e-mail."
- **Sign-out**: the app ends its own session with `POST <api>/me/sessions/revoke`
  `{bunker_pubkey: <the bunker URL's key>}` (NIP-98, best effort, 3 s): `/connect/token` gives
  no refresh token to revoke.
- **Signed GETs** to the same address are spaced by more than a second: the belfry refuses a
  NIP-98 event id it has seen, and two identical GETs in one second share an id.


### 19.10 Pinned messages (kind 1985, `L` = `belfry/pin`)

(Web: `model.ts` `pinned`, `actions.ts` `pinMessage`, village-app 30e775b.)

- Pin or unpin: kind 1985 in the group, tags
  `[["h",g],["L","belfry/pin"],["l","pinned"|"unpinned","belfry/pin"],["e",<message id>]]`, empty
  content.
- A label counts only when its author is one of the channel's admins (section 7) or a community
  admin (section 12). Per message the label with the latest `created_at` wins (ties: the one
  processed later). Labels with another `l` value are ignored.
- The pinned messages of a channel are its kind 9 messages (not deleted) whose winning label is
  `pinned`, most recently pinned first. Only channel messages (kind 9) can be pinned, not thread
  replies; a queued message cannot be pinned.
- "Got it, hide" is local to the device (a list of at most 200 message ids): it only stops the
  pin from being the summary line; the pull-down still lists it.

### 19.11 To-dos made from messages

The task list of 19.8 is called **To-dos** in the interface. "Turn into a to-do" on a message
queues a kind 2100 with the list's tags plus `["q", <message id>]`; its title is the message's
text with each `nostr:npub…` mention written as plain words ("@Sam Rivera" as the device names
that person then, "@Somebody" when it has no name; never a key, no `nostr:` address, no `p` tag;
the lead's ruling for the three apps, 2026-12-22: before, mentions were dropped), whitespace runs
collapsed, 300 characters at most with the names counted (nothing
is offered when that is empty, when the message is still queued, or when a to-do with that `q`
exists already). The message then shows a mark: "To do", "To do · <assignee>" or "Done"; tapping
it queues a 2101 `done` (or `undone` when it was done).

### 19.12 A pod's mark

A regular polygon with one side per member: `max(3, members)` sides, point up; 13 members and
more draw a circle. (`icons.tsx` `PodShape`; in a 24-unit box: radius 9.5 around (12, 12), a
triangle around (12, 13.5); the circle has radius 9.)

### 19.13 The one line under a channel's name

(`ui/ChannelLine.tsx`.) Facts of a channel: its pods and its **open** proposals (sub-channels
whose parent it is; open = status draft, feedback or voting — the web's list says `draft`,
`review`, `voting`, and `review` is not a status, so a proposal open for feedback is missing
from the web's line until `belfry-chat` 956e3d2, which fixed it), its upcoming events (ending today or later), its pinned
messages, its to-dos not done, the people active this month (section 11).

The line is the first of these that applies:

1. The feed is filtered on a topic: "Showing **#topic** only" (or "announcements"), pill "Show all".
2. The channel is a proposal's chat: while voting on the current version "**Voting** · N yes ·
   N no" with my vote or a "Vote" pill; else "**<Status>** · version N · by <author>".
3. A pod I may administer with applications: "**N people ask to join** · N members", "Review".
4. An open proposal I have not voted on (voting, poll of the current version): its title, "Vote".
5. An upcoming event I have not answered (no state, 19.18; not cancelled) that starts within 7
   days: "**<day> <time>** · <title>", "RSVP".
6. A pinned message I did not hide: its first line without Markdown marks, mentions as "@…".
7. The next event: as 5, with my state ("Going", "Maybe", "Can't go", "Applied", "Hosting"…) or "RSVP".
8. An open proposal: "**<title>** · <status>".
9. A pod: "N members · open to join" / "by application" (shown muted).
10. "N people active this month" / "1 person active this month" / "Nobody active this month
    yet" (shown muted).

At the right, counts above zero: events (minus one and written "+N" when the line shows an
event), open proposals (likewise), pods, to-dos. With a topic filter no counts.

Pulled down, in this order: (pod or proposal) "Pod in # <parent>"; a proposal's own state; the
people asking to join; **Pinned** (each with author, day, "Show in the channel", "Got it,
hide"); **Coming up** (3 events, then "All N events"); **To decide** (open proposals, "Vote" /
"Voted"); **To do** (4 to-dos with a box that ticks them off and who is on it, then "All N
to-dos"); **Pods** (shape, name, members); **Topics**; the people line leading to members,
files and settings; the first line of the description.

**(iOS, 2026-11-17: the owner's header.)** The iPhone app no longer shows the line in normal
times. Under the channel's name a short subtitle: a lock (members only) or a globe (public),
"**N active**" (the people of section 11), then a photo icon + the number of photos and a group
shape + the number of groups (sub-groups of 19.8), each only above zero; no other words. The
line comes back only while something asks for my attention, first match (Derive.attentionLine):
1 (a topic filter), 2 only while the vote is open and mine is not cast, 3, 4, 5, 6, then **to-dos
on me** ("On you · <title>" / "N on you · …") and **to-dos nobody took** ("N to-dos nobody
took · <title>"), both opening the to-dos; never 7–10 and no counts on it. The pull-down is: the
description; the channel's address (19.33, a tray when it is a shared inbox); "Pod in …"; a
proposal's own state; the people asking to join; the pinned message I haven't hidden (its line,
author and day, "Hide"); then a menu, each row with an icon, a title, a count and a chevron,
pushing its own screen (never a sheet, never a list unfolded in place): **Pinned**, **Events**,
**To decide**, **To-dos** (count = open ones), **Photos**, **Files** (other files + drop box
links), **Groups**, **Topics**, **Members** (always; the screen has Invite at its top and top
right, the people active in the last 30 days, Join / Leave the group), **Notifications** (members
who can follow: the e-mail of its announcements and the push level), **Log**, **Settings** (those
who may edit the channel: name, description, who can join a group, the shared inbox, archive).
Rows other than Members, Notifications, Log and Settings show only with at least one item.
Channel info (the tabbed sheet) and the pull-down's "Invite someone" are gone. A drop box link
is made from the composer's ＋ menu ("Drop box link") or the Files screen.

### 19.14 Channel references (`nostr:naddr1…`)

(Web `belfry-chat` 4d5682d: `model.ts` channelRef / channelOfNaddr / plainRefs / NADDR,
`Topics.tsx` ChannelRef, the composer's # suggestions. Vectors: `vectors/channel-refs.json`.)

- A channel picked after "#" in the composer is written in the text as `nostr:` + the NIP-19
  `naddr` of the group's metadata: kind **39000**, author = the key that signed the group's
  latest kind 39000 (the relay's), identifier = the group id, one relay hint = the groups relay.
  TLVs 0 identifier (UTF-8), 1 relay, 2 author (32 bytes), 3 kind (u32 big-endian); nostr-tools
  writes them in the order 3, 2, 1, 0 (clients should too, so both produce the same string).
  A channel whose 39000 was never seen has no reference (not offered by the picker).
- Found in text by `nostr:(naddr1[02-9ac-hj-np-z]{20,400})`. It is a channel reference when it
  decodes to kind 39000; the group is its identifier. It is no topic: a picked "#Name" is
  replaced by the reference before hashtags (`t` tags) are read; a "#word" typed by hand stays
  a topic.
- Picker: opens on `(^|[^\p{L}\p{N}_&/])#([\p{L}\p{N}_-]{0,30})$` before the caret (not while the
  @ picker is open); offers channels that are not events' chats, whose id starts with the query
  or whose name has a word (split on spaces, `_`, `-`) that does; most recently active first; 6.
  A pick writes "#<name> " and remembers name → reference; sending replaces each picked
  "#<name>" (longest first) by its reference. Editing shows each reference again as "#<name>".
- Shown in a message: "#<name>" that opens the channel. The web shows the id for a channel it
  does not know and the raw text for an naddr that is not a group's; Android shows "#channel"
  (muted, not tappable) and "Nostr address" instead: a raw naddr is never shown.
- One-line previews (thread lines, delete confirmation, pinned line, to-do titles, search,
  drawer, Messages): `plainRefs` = mentions as "@…" (or the caller's text), references as
  "#<name>", "#<id>" when the channel is unknown, other naddrs as written.

### 19.15 Inviting someone who is here already

(Web `core/invite.ts`, `ui/Invite.tsx`, `ui/Chat.tsx`, commits 1834584 and 453684b; server
`guests.py` `/api/channel-guests`.)

- Who someone is: a **member's own agent** when belfry.json `agents` maps their key to a member
  (`{agent key: member key}`, absent when there are none); a **guest** when they have a guest
  join (19.3) that is not "member" and are not a member's agent; an **agent** when either a
  member's agent or a guest join carries `["agent","1"]`.
- Can read channel G: its members and admins; nobody else in a closed group; in an open one
  everyone but guests (of other channels).
- The invite search lists everyone with a name (members, guests, agents), me left out, a word of
  the name starting with the query, 5 at most, each marked "<owner>'s agent", "Agent, a guest",
  "Guest" (or nothing for a member) and "Already in" / "Can already open it" / "Not in this
  channel".
- A **guest** is added: `POST <api>/channel-guests` `{"channel","pubkey"}` (NIP-98) →
  `{"added","already","member"}`; when the answer says `member`, carry on as for a member. Errors:
  `invalid` 422, `unsupported` 409, `guest` / `agent` 403 (the caller is one), `no_channel` 404,
  `not_allowed` 403 (`may_invite`: only people who have the channel), `unknown` 404.
- A **member** gets one NIP-17 DM: "<my name> invited you to <# name | pod/event/proposal name>:
  https://chat.<domain>/#/c/<id>" (my name as others know it, else "A member"). In a closed group
  I administer they are admitted first (9000 `["p",key,"member"]`); in a closed group I do not:
  "<my name> thinks you should join <name>. It takes an application: <link>".
- The composer marks "not in this channel" in the @ picker and, for each picked person who cannot
  read the channel, says so above the field with Invite ("Add as a guest" for a guest).
- **The register decides when it can** (belfry-sh 5cbab04): `POST <api>/whois` `{"pubkeys":
  [hex…]}` (NIP-98, at most 500 per call) → `{"people": {hex: "member" | "agent" | "guest"}}`;
  keys holding no active pass are left out; errors `not_here` 403 (the caller holds no pass),
  `invalid` 400. Ask it for every key brought in by a link (9000 with `invited-by`) or listed in
  belfry.json `agents`: once per session in batches, again for the people of a profile or members
  list when it opens. Its answer overrules the events: "member" or "agent" = not a guest (a guest
  join counts as "member since"), "guest" = a guest even if a label says member; a key it leaves
  out, an old belfry (404) or no connection: the events decide as above.
- **belfry.json is revalidated, never trusted from a cache**: request it with `Cache-Control:
  no-cache` and `If-None-Match: <the ETag of the copy held>`; 304 = the copy is current. Since
  5cbab04 the belfry sends `Cache-Control: no-cache` and an ETag itself (it used to allow a
  300 s cache). Clients re-read it at start, after changing admins or agents, and when a profile
  or members list opens (at most every 30 s).

### 19.16 Members' own agents

(Web `access.ts` agentOwner, `invite.ts` myAgents / setMyAgent, `Profile.tsx`, `Invite.tsx`;
server `agents.py`.)

- `POST <api>/agents` (NIP-98): `{}` → `{"agents":[{"pubkey","name","since"}],"limit":n}`;
  `{"pubkey","mine":true}` makes a guest agent mine (only the member who invited it, or an admin
  for themselves, within the limit); `{"pubkey","mine":false}` removes my agent (its member or an
  admin). Errors: `not_member` 403 / 409; making it mine, 409 with the reason (belfry-sh
  a6c9a69): `unknown` (nobody has that key), `taken` (someone's agent already),
  `not_guest_agent` (did not join as a guest agent), `not_inviter` (invited by someone else),
  `limit`; `refused` on older belfries; `not_agent` 404, `not_yours` 403, `invalid` 400,
  `unsupported` 409. The answer is the new list; belfry.json `agents` follows.
- Profile: a member's agent shows the chip "agent" and "agent of <owner | you>"; no admin
  switch. "Make it my agent" when it is a guest agent, I am a member (not a guest, not an agent)
  and I invited it or am an admin. "Remove this agent…" (its member or an admin) asks in the app.
- Join line of a member's agent (its 9000 has `agent` and a `member` label and `invited-by`):
  "<name> joined as <owner>'s agent" (no "invited by").
- "My own agent" in the invite sheet (when `limit` > 0; off when the limit is reached):
  `POST <api>/channel-invites` with `"agent": true` (people 1) → the link to hand over is
  `agent_url` (the instructions, `…/invite/<token>.md`); it works once. Error `agent`: agents
  can't invite.

### 19.17 Outbox: refused uploads

A file the storage refuses with a 4xx other than 401, 408 or 429 (error text
`upload failed (<status>…)`) is **permanent**: the message is failed ("Not sent", Retry /
Discard) and does not hold back later items to its relay. 401, 408, 429, 5xx and network errors
stay retryable. (Web `sync.ts`, 1834584; `vectors/outbox.json` classify cases.)

### 19.18 Belfry events (web belfry-chat ef9e1cc; server events.py; PROTOCOL.md)

New events are **Belfry events**; the older `ws-` ones above are still read and answered.

- **Ids.** `d` = `<year in UTC>-<6 of a-z0-9>` (matches `^\d{4}-[a-z0-9]{6}$`), never recomputed.
  Its chat is the NIP-29 group `ev-<d>`; the creator is its admin, co-hosts are admins added
  with 9000 `[["h",g],["p",pk,"admin"]]`. URL: `https://<domain>/events/<link>`, link = the
  custom name (`slug` tag, `^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$`, not shaped like a `d`, not
  `new|slug|feed|past|mine`) or `d`.
- **Make.** 9007 `[["h",g]]`; 9002 `[["h",g],["name",title],["about",first line[:200] or "The
  event’s chat"],["picture",cover]?,["open"|"closed"]]`; on the community relay 31923 / 31922
  `[["d",d],["title",…],["h",g,<groups relay>],["visibility","members"|"link"|"public"],
  ["start",…],["start_tzid",tz]?,["end",…]?,["end_tzid",tz]?,["location",…]?,["r",https]?,
  ["image",cover]?,["slug",…]?]`, content = Markdown description. No post in any channel: the
  URL is sent like any message. Then `PUT <api>/events/<d>/slug {"slug"}` (409 `taken`).
  Android adds, when "by application" is picked, one ticket type (below) `closed` with the
  question and the group `closed`.
- **Rule B.** Versions are grouped by `d` (any author). Hosts = the group's creator (first 9007)
  ∪ its admins (39001, 9007, 9000 with role `admin`). Versions not signed by a host are ignored;
  the newest host version counts; the coordinate stays `<kind of the creator's>:<creator>:<d>`.
  A host's edit = a new version (keeps `status cancelled` while cancelled) + a 9002 when the
  name or picture changed.
- **Status.** NIP-32 kind 1985 in the group `[["h",g],["L","belfry/event-status"],["l",
  "cancelled"|"scheduled","belfry/event-status"],["a",coord]]`, content = a line for the guests
  (500), plus a new version with / without `["status","cancelled"]`. Reading: the latest label by
  a host wins when it is as new as the version, or when the version says scheduled.
- **Ticket types.** NIP-99 kind 30402 on the community relay `[["d","<d>:<id>"],["a",coord,relay],
  ["h",g],["title",…],["t","ticket"],["position",n],["summary",…]?,["quantity",n]?,
  ["closed"]+["prompt",q]?,["members"]?]`, no price in v1; latest per `d` by a host; deleted by a
  host's kind 5 `a` ending in `:<d:id>`. None: the implicit open ticket `<d>:free`. A closed ticket
  closes the group (9002 `closed`), the last one gone opens it.
- **People.** In the group, by time: 9000 with `ticket` puts a holder, a later 9001 takes them out
  (declined when out after the last decision); 9021 (`ticket`, `waitlist`?, content = answer) is an
  application until a decision or a 9022 after it. Going = holders ∪ accepted RSVPs, minus those
  whose RSVP says otherwise. A 9021 with `ticket` or `waitlist` is not a join of the group.
- **Where I stand** (first match): declined; holder (Maybe / Can't go by my RSVP, else going);
  applied / waitlist; my RSVP; host; none. API events add `me` from the answer.
- **RSVP.** 31925 as above plus `["ticket",d]` when one is held; a guest's (or one for an API
  event) goes on the groups relay with `["h",g]` and no `e`. "Still going?": my RSVP's `e` (else the
  version before it) differs from the current one in start, end or location.
- **Take / apply / decide.** Member + implicit ticket: RSVP. Else `POST <api>/events/<d>/join
  {"ticket"}` (codes `full`, `needs_application`, `members_only`, `cancelled`, `ended`,
  `no_ticket`, `too_many`, `relay`). Apply: a member sends the 9021; a guest signs it and `POST
  <api>/events/<d>/apply {"ticket","request":<signed 9021>}`. Decide: a member host 9000
  `[["h",g],["p",pk,"member"],["ticket",t],["paid","free"],["a",coord],["e",application]?]` /
  9001; a guest host `POST <api>/events/<d>/decide {"pubkey","action":"approve"|"decline",
  "ticket"?}` (403 `not_host`).
- **Read through the API.** `GET <api>/events/<link>` (NIP-98): 403 `members_only`, 404
  `not_found`; the answer has `d, coord, kind, group, link, url, title, description, all_day,
  start, end (ISO), tz, location, online, links (only to those in it), cover (the page's
  /cover), visibility, status, status_reason, hosts [{pubkey,name}], tickets [{d,id,title,
  summary,quantity,left,closed,prompt,members,position,implicit}], going, community, me`.
  Cached a minute. `GET <api>/events/slug?name=&event=` → `{free, suggestion, problem?}`.
- **Cards.** A message's cards = its `a` tags naming 31922/31923 (up to three) and the URLs of
  this belfry's events in its text, deduplicated by `d`; sending a text with such URLs adds
  `["a",coord,<community relay>]` for the ones known. An event's channels = every channel a
  non-deleted kind 9 with its `a` tag or URL is in (not its own chat). The older "📅 …" post
  with only the `a` tag stays the card alone.
- **Co-host link.** `POST <channel invites> {"channel":g,"role":"host","people":1,
  "link_days":1}`. Used by an account: it becomes an admin of `g`. Used by someone new: they join
  as a guest and the answer has `email_needed: true`; once their e-mail is saved and proven, the
  client posts `…/channel-invites/<token>/join` again with the account.
- **Lists.** Past = ends before today 00:00 local; Mine = not past and my state is not none /
  declined / can't go (includes hosting); Your events (drawer) = Belfry events I host or hold /
  ask a place at, ending at most 30 days ago.

### 19.19 Push notifications (collective-belfry `docs/push.md`, 2026-11-11)

The contract is `docs/push.md` in collective-belfry (server, gateway and both apps build against
it; the server is built, its *(built)* notes are folded in here); this section only says what a
client does. The same section is in the iPhone app's SPEC (19.19). Vectors: `vectors/push.json`
(made with the web's nostr-tools by `tools/vectors/push.mjs`; the server's payloads decrypt with
them).

- **Device key.** The device makes a random 32-byte key `K` per belfry and keeps it where its
  notification code can read it (iOS: the keychain group shared with the Notification Service
  Extension; Android: the Keystore-encrypted `Secrets`, read by the FCM service). `K` is used
  directly as the NIP-44 v2 conversation key (no ECDH).
- **Register** on every start once the person allowed notifications (never ask at launch: ask
  where it explains itself, e.g. a "Get notified" row the first time a channel opens, or Me →
  Notifications; Android: Me → Notifications or a push level picked in a channel's bell; the
  Android 13+ `POST_NOTIFICATIONS` permission): `POST <api>/push/devices` (NIP-98)
  `{"add":{"platform":"apns"|"fcm","token":<hex APNs token | FCM token>,"env":"production"|"sandbox",
  "key":<base64 K>,"app":"belfry-ios"|"belfry-android","name":<device model>}}` → `{"id"}`. The
  same token again replaces the old row (Android also registers on a new FCM token). The belfry
  drops a device whose pass closed, on a gateway 410, or after 60 days without a call.
  **Sign-out**: `{"remove":<token>}` before the session is revoked; forget `K`.
- **Payload.** APNs: `aps.alert` is a placeholder, `mutable-content: 1`, `aps.thread-id` =
  collapse, custom key `b` = base64 NIP-44 v2 ciphertext. FCM: data-only, `data.b`, high priority
  when urgent (dm, mention, reply, announcement; not pin, message). Plaintext:
  `{"v":1,"domain","type":"dm"|"mention"|"reply"|"announcement"|"pin"|"message","title","body",
  "channel"?,"event"?,"from"?,"url"}`; a client shows `title` and `body` (≤ 180), groups by
  `dm` / the channel, and ignores a payload whose `v` is not 1, whose `domain` is not the belfry
  the key belongs to, or that does not open (the placeholder stays). As built:
  - dm: `title` = the belfry's name, `body` = "New message", no `from` / `channel` / `event`
    (the belfry can't read gift wraps); `url` = `https://chat.<domain>/#/dm`.
  - pin: `title` = "📌 #channel", `body` = the pinned message's author and text; `event` and
    `from` are the pinned message's. announcement: `title` = "📣 #channel".
  - A thread reply's `url` is its thread, `#/c/<id>/thread/<root id>` (`event` = the reply's
    own id). `title` = the channel's label (`#name`, or a pod's / event's own name). A message
    without text says "📷 Photo" (or "…").
- **Channels / grouping.** Android notification channels: dm → Direct messages; mention, reply →
  Mentions and replies; announcement → Announcements; pin → Pinned; message (and an unknown type)
  → All messages. One notification per conversation (`dm`, else the group id).
- **Own copies.** NIP-17 senders also wrap a copy to themselves, which the belfry can't tell
  apart: a "dm" arriving within 30 s of this phone sending a DM or e-mail is not shown, nor one
  arriving while Messages or a conversation is on screen in the foreground.
- **Tap.** Only when `url`'s host is `chat.<domain>` of the signed-in belfry (and `domain` is
  that belfry): `#/c/<id>/m/<event>` opens the channel at the message, `#/c/<id>/thread/<root>`
  that thread, `#/c/<id>` the channel, `#/dm` Messages; anything else opens the app's home. Ids
  are checked (`[A-Za-z0-9_.-]{1,64}`, 64 hex). `url` is never shown.
- **Settings.** `POST <api>/notifications` `{}` reads, `{"set":{…}}` merges: `dms`, `mentions`,
  `announcements`, `pins` (booleans, default true; `mentions` covers replies too, `dms` covers
  e-mail threads) and `channels` = {group id: `all` | `default` | `mentions` | `off`} (absent =
  `default`). all = every message and thread reply plus what default notifies; default =
  mentions of me, replies to me, announcements, pinned messages (each subject to its switch);
  mentions = mentions and replies only; off = nothing. Me → Notifications shows the four switches
  and each of my channels' level; a channel's bell shows its push level next to the e-mail follow.
- A build without push (Android: no `google-services.json`) says so; the settings can still be
  changed (they apply to the person's other devices).
- (iOS) The Notification Service Extension cannot drop a notification without Apple's
  notification-filtering entitlement, so an own copy that arrives in the background is delivered
  silently (passive, no sound); in the foreground it is not presented.

### 19.20 Signing in without a browser (collective-belfry `sessions.py`, 2026-11-12)

The default sign-in of the phone apps. Section 2 (the browser, OAuth code + PKCE) stays as the
second way ("Sign in with the browser instead") and is what the app offers by itself on an older
belfry. The contract is the module docstring of `services/onboarding/belfry_onboarding/sessions.py`.

- **Screen 1.** One field, the member's address `name@domain` (e-mail keyboard, no
  capitalisation, ≥ 16 pt). Accept it only as: trimmed, lower-cased, exactly one `@`, name
  `[a-z0-9][a-z0-9._-]{0,63}`, domain a hostname (section 1's rule). Fetch
  `https://<domain>/.well-known/belfry.json`; no document → "There is no belfry at <domain>."
  (the domain is the one typed and validated; nothing from an answer is shown).
- **Session key.** The app makes the NIP-46 client key *before* asking (a fresh 32-byte key)
  and keeps it with the address in secure storage until the sign-in ends: the same key signs
  the resend, the verify, and is the client key of the session afterwards (the belfry binds the
  connection to it when it creates it). Keep the pending request across a process death: the
  person leaves the app to read the e-mail. A new address, or `key_taken`, makes a new key.
- **Ask for a code.** `POST <api.base>/session`, NIP-98 signed **by the session key**, body
  `{"nip05":"name@domain","app":"sh.belfry.app://connect","client":"belfry-android"}` (iOS:
  `belfry-ios`; `client` names the session, `app` is the approved native app address).
  - 200 `{"state":"code_sent","to":"x•••@example.org","nip05":"name@domain"}` → screen 2. Show
    `to` only when it matches `^[^\s@•]•••@<hostname>$` (≤ 260 characters); otherwise say "your
    e-mail address".
  - `{"error": key}` → a fixed message per key: 404 `unknown` (no such member here, or the
    belfry answers for another domain), 409 `no_email`, 422 `invalid` (also `app_address`), 429
    `too_many` ("try again in half an hour"), 401 `unauthorized` (a wrong clock is the usual
    cause).
  - 404 / 405 **without an `error` key** (FastAPI's `{"detail":"Not Found"}`, a proxy's page):
    an older belfry → say so and turn the main button into the browser sign-in of section 2.
- **NIP-98 `created_at`.** The belfry accepts each signed event once. Use
  `max(last + 1, now)` for these calls so a resend or a retry in the same second is a different
  event.
- **Screen 2.** Six digit boxes over one numeric field (number pad; typing advances, backspace
  goes back; whatever is typed or pasted is reduced to its first six ASCII digits, so "123 456"
  fills them); the sixth digit submits. "Send a new code" repeats the first request with the same
  key and is locked for 30 s after each send. Back (the system's and a "Use another address"
  row) returns to screen 1 with the address still in the field. The request lives 15 minutes on
  the belfry (a code 10): after that the app forgets it.
- **Verify.** `POST <api.base>/session/verify` `{"code":"123456"}`, signed by the same key.
  - 200 `{"state":"open","bunker_url":"bunker://…","pubkey":"<hex>","npub":"…","nip05":"…"}`:
    accept only with `state` = `open`, a parsable bunker URL and a 64-hex `pubkey`. Connect as
    in section 3 with the session key, then ask the signer `get_public_key` (do not trust the
    answer's `pubkey` for that): it **must equal** `pubkey`, else disconnect, forget the request
    and show the `mismatch` message. Store the session exactly like section 2's. Keep the bunker
    URL with the pending request until the signer has answered: the code is spent, so "Try
    again" after a timeout reconnects without a second verify.
  - 422 `wrong_code` with `tries_left` (int): empty the boxes, "That code is not right. N tries
    left." (0 → "Ask for a new one."). 410 `expired` → screen 1 with a fixed note. 409
    `key_taken` → forget the key, screen 1 (the next try makes a new key). 409 `own_key` (the
    member holds their own key: the app cannot sign them in yet), 409 `mismatch`, 403
    `app_not_approved` → screen 1 with their messages. 429, no connection → stay on screen 2
    with the digits and a "Try again" button.
- The server's `message` field is never shown. Guest links (19.4) are unchanged.
- Android: `core/net/NativeSignIn.kt` (the two calls, the checks), `Onboarding.requestCode /
  resendCode / verifyCode / pendingCode` (vault key `native-signin`), `ui/signin/SignInScreen.kt`
  (`SignInContent`, `CodeContent`, `CodeBoxes`); tests `NativeSignInTest`.
- (iOS) Differences from the text above, to carry back to Android's:
  - **The endpoint is named by belfry.json**: `sign_in.sessions.api` is the full address of the
    session endpoint (`https://belfry.<domain>/api/v1/session`; verify = that + `/verify`). The
    iPhone app posts there (https only), not to `<api.base>/session`. No such key = an older
    belfry: nothing is asked and the browser sign-in is offered; a 404 / 405 without an `error`
    key from the address named is read the same way.
  - **503 `signer`** on verify (since collective-belfry 60c82bf): the belfry's own signer did
    not answer it. The code is spent but the request stands: empty the boxes, say so, and
    unlock "Send a new code" at once (no 30 s wait). Before that commit this case read `own_key`.
  - A signer that does not answer *this phone* after a right code is the app's own `connect`
    failure: screen 2 stays with the digits and "Try again", which reconnects with the bunker
    address kept (no second verify).
  - The code field carries the system's one-time-code hint (`.textContentType(.oneTimeCode)`):
    iOS offers the code from Mail / Messages above the keyboard.
  - `Sources/BelfryCore/Net/NativeSignIn.swift` (`MemberAddress`, `NativeSignIn`: the two calls
    and the checks; `NativeSignInFlow`: the request kept in the Keychain under `native-signin`,
    service `sh.belfry.app.session.keys`), `App/Sources/SignInView.swift` (`AddressScreen`,
    `CodeScreen`, `CodeBoxes`), `AppModel+SignIn.swift`; tests `NativeSignInTests`.

### 19.21 Web changes of 2026-11-11 / 12 as the Android app reads them (chat-source c6579a0)

Short, for the iPhone app to port; the web's code is the reference for each.

- **A to-do being worked on now.** Kind 2101 with `action` = `working` is a heartbeat (agents
  send one every 2 minutes while busy), `idle` ends it. Per person, the latest heartbeat counts,
  on the task it names, and only while that person is the task's assignee: `beat` = its time. A
  to-do `isWorking` when not done and `now - beat < 300`. The stretch began at the first
  heartbeat of the run (a `working` after `idle` / `done`, or more than 300 s after the task's
  last heartbeat, starts a new one): the ring fills clockwise with its minutes (6° a minute, a
  sliver at least), "1h", "2h" inside past an hour; the text says "X is working on it · 14 min"
  ("1 h 05" past an hour). No to-do mark on the message any more.
- **Drafts.** Unsent text per composer, on the device only: key `c:<group id>` (a channel),
  `t:<root id>` (a thread); `{text (≤ 20 000), picked: [[name, pubkey]], chans: [["#Name",
  "nostr:naddr…"]], at}`; older than 30 days = none; an empty box removes it. Not while editing a
  message.
- **A channel's shown e-mail address** = `slugify(name)` (lower case, NFKD without marks, runs of
  anything but `a-z0-9` → `-`, trimmed, 40) when exactly one channel has that slug or that id
  without its `-xxxx` tail (`-[0-9a-z]{3,8}$`); else the full id. Answers go out as the full id.
- **Visibility and the web page**: one NIP-78 event per channel on the groups relay, `d` =
  `belfry:web:<channel>`, `h`, `t` = `belfry-web`, content `{"on", "slug", "visibility":
  "public"|"members", "posts"?}`; the latest by a channel admin or by the key that signed the
  channel's first 39000 counts. A slug must be ≥ 2 characters, not one of the belfry's own paths
  (the web's `WEB_RESERVED`), not another channel's page.
- **Branding**: belfry.json `branding` `{logo, cover, primary, secondary}` (https addresses,
  `#rrggbb`; anything else = not set); `POST <api>/branding` (NIP-98, admins) with any of the
  four ("" clears) answers the four as saved; errors `not_admin`, `invalid`, `no_key`. Primary =
  the accent (text on it white or near-black by luminance > 0.4), secondary = count badges, the
  logo before the community's name, the cover (96 pt high) at the top of the channel list.
- **Staying connected**: when the app comes to the foreground, ask each relay something tiny
  (`{"kinds":[39000],"limit":1}`); no EOSE in 6 s = the socket is dead: drop it and reconnect.
  A live subscription the relay CLOSED (not a refusal, not `auth-required`) is opened again
  after 2 s. A publish without an answer drops the socket. A stalled outbox retries after 1.5,
  3, 6, then every 12 s. A signer request without an answer is asked once more on a fresh
  connection (10 s each). A queued item that was tried says "Sending again…" while the groups
  relay is connected, "Waiting for connection…" when it is not.
- **The line and the pull-down**: the line's fallback is "N members"; its counts are events,
  proposals, pods, photos, then to-dos (done/total). The pull-down starts with the first
  non-empty line of the description (Markdown marks removed, 200 characters).

### 19.22 Engine rule: a snapshot built on the one before (Android)

`World(events, outbox, ctx, prev)`: when the log is `prev`'s plus only *everyday* events (kind
9 without `pod` / `proposal` / `a` tags or an event address, 7, 1111, a `seen:` 30078, 2100–2103,
all in an ordinary channel; 1059 and 4 anywhere), the outbox's unsent items are the same and the
context is equal, the per-channel views of the channels nothing arrived in, and profiles,
extras, calendar and proposals, are `prev`'s own objects. Anything else: everything is worked out
again. `World.feedKey(channel)` is equal across such snapshots for an untouched channel; the
channel screen draws its rows from the snapshot it has until the key changes. The result must be
identical with and without `prev` (`WorldCarryTest`: 400 random steps compared view by view).

### 19.23 The second pass of 2026-11-12 (chat-source c6579a0, collective-belfry 60c82bf)

For the iPhone app to port; the web's code is the reference for each.

- **Form drafts** (web `useFormDraft`, 5ccc71f). A new event, proposal, todo, channel and meeting
  keep their fields on the device until sent: store key `form:<key>`, value
  `{"at": <unix s>, "v": {field: text}}`, thirty days. Keys: `event:<visibility>`,
  `proposal:<parent>`, `todo:<channel>`, `channel`, `meeting:<channel>`. Not for an edit, not
  for a proposal made from a request. The fields as the form opened are not written; only what
  changes after. Sending forgets them.
- **An edit and the channel's draft.** Editing borrows the message box. When the edit is sent
  or cancelled, empty the box *while the edit is still open*, then end the edit: the draft's
  keeper is paused during an edit, so it never takes the emptied box for an emptied draft, and
  the channel's own draft comes back into the box.
- **"To-do"** in everything a person reads since 2026-11-19 (the canvas: "To-do", "New to-do",
  "Turn into a to-do", "Add a to-do"; before: "Todo"). The channel log's lines keep their shared
  words ("made a todo"). The to-do mark on a message is gone (the ⏳ / ☑️
  reactions say it); the web's own code has no clock reaction besides ⏰ in the emoji picker.
- **Photo viewer.** Pinch zooms (1× to 5×), one finger moves a zoomed photo, a double tap zooms
  to 2.5× on the spot tapped and back, a pull down of more than 120 pt closes (the black fades
  with the pull). Zoomed: no page turn; a single tap shows the photo whole before it closes.
- **The pull-down's second level** (web ChannelHeader level 2, ChannelLine `full`). Three
  levels: closed, open, all the way. The handle steps closed → open → all the way → closed; a
  drag down goes a level further, up a level back; "More" and "All todos" go all the way; back
  goes one level up. All the way = the same summary, as tall as the feed: the latest 20 todos
  (newest first; open ones, then done ones; a done one can be reopened) with "Add a todo…",
  12 photos as a mosaic, up to 24 faces with names, then About in its compact form (the whole
  description when it has more than one line, Invite people · Settings, a pod's Leave / Join,
  the e-mail line, the web page, the id). Order of the summary: description, parent, pinned,
  coming up, to decide, to do, pods, photos, members and its links (All members, N files,
  Todos, Log, More), topics.
- **Channel info** (web ChannelInfo.tsx). Tabs About, Members, Todos, Files, Log. A gear in the
  top bar for the channel's admins opens the settings. About has no boxes: description;
  "**active/members** active members · Invite" (faces of the six most recently active; a tap
  opens Members); a pod: "Pod in <parent> · closed: apply, admins admit | open: any member
  joins", its question, Leave pod / Join pod; "✉️ Members can e-mail **<slug>@<domain>**: their
  mail shows as their message." (inbox on: "Anyone can e-mail …: mails land here as cards, and
  the channel's admins answer as the channel."); "Public | Members only · web page:
  <domain>/<slug>"; "Channel id <id>".
- **Log.** Every event with the channel's `h`, newest first, at most 1000, a section per day,
  the days as chips that jump. A line: an icon, **who** what, a short detail, the time; a tap
  unfolds the whole detail, the full date and "Go there". Who = the member's name, or the
  community's name for the key that signed the channel's 39000 (the relay). Words by kind
  (Android: `core/model/ChannelLog.kt`, tested line by line):
  9 → "posted a message" 💬 (with `pod`: "created a pod" ⬡; `proposal`: "made a proposal" 📄;
  imeta `m audio/…`: "posted a recording" 🎙; `image/…`: "posted a photo" / "posted N photos"
  🖼; other imeta: "posted a file" 📎; `mail-from`: "an e-mail came in" ✉️); 1111 "replied in a
  thread" ↩️; 1010 "edited a message" ✏️; 7 "reacted" (its emoji when ≤ 4 UTF-16 units and not
  "+", else 👍); 5 / 9005 "deleted something" 🗑 (`k` = 7: "took back a reaction"); 2100 "made a
  todo" ☑️; 2101 by `action`: claim "took a todo", unclaim "let go of a todo", done "marked a
  todo done" ✅, undone "reopened a todo", delete "deleted a todo" (working / idle: no line);
  2103 "commented on a todo"; 9000 "added someone" 👋 (a `p` with role admin: "made someone an
  admin"); 9001 "removed someone" 🚪; 9021 "asked to join" 🙋; 9022 "left" 🚪; 9002 "changed the
  channel" ⚙️; 9007 "created the channel" ✨; 1985 by its `l`: pinned / unpinned 📌 "pinned |
  unpinned a message", attended ✅ "checked someone in", absent "marked someone not there",
  saved "saved their account", member "became a member", cancelled "cancelled the event",
  scheduled "reopened the event", assigned "assigned a mail", done "closed a mail", open
  "reopened a mail", `L` = `#t` "changed the pinned topics", else "labelled something <l>" 🏷;
  30078 "changed a setting" ⚙️ (`d` = `seen:…`: no line); 31922 / 31923 "set the event" 📅 (`t`
  = meeting: "set the meeting" 👥); 31925 "answered going | can't go | maybe"; anything else
  "kind <n>" •. "Go there": the message in the channel (9, 1010, 7 and labels with an `e`), the
  thread (1111: its `E`), the Todos tab (2100–2103), the Members tab (9000, 9001).
- **Developer mode** (Me, for people who administer something; a flag on the device): in the
  Log a channel's admins get "Inspect the Nostr event": the event as indented JSON, and Copy.
- **Meetings** (web core/meetings.ts, ui/Meeting.tsx; 78d7424, 2215f2a, 6029788). ＋ → Meeting
  (not for guests). A meeting is a Belfry event (19.18) whose NIP-52 event also carries
  `["t","meeting"]`, `["channel",<the channel it was made from>]` and one
  `["p",<pubkey>,"","invited"]` per person invited; visibility `members`; no slug. Its chat
  `ev-<d>` is made `closed` (no ticket) and each member invited is put in it:
  `9000 [["h","ev-<d>"],["p",<pubkey>,"member"]]` by the maker. **Every later version of the
  event must keep those three kinds of tags** (an edit from the event form included).
  - Form: topic (≤ 200), people, when (the next full hour), how long (30, 45, 60, 90, 120 min;
    "45 min", "1 h", "1 h 30"), where (default: the place of my last meeting, else of my last
    event; chips: the last five meeting places; "Add a video link" = a Jitsi link from the
    topic). People: a grid of faces, the 12 first of: most recently active in the channel,
    then in its parent, then their members, never me; a tap picks or unpicks. "+" asks "Name or
    e-mail", lists up to six members whose name matches ("Already here:"), then asks for the
    other of the two (optional). An address alone takes the part before its @ as the name.
  - People who are not on the belfry: after the meeting's events are queued,
    `POST <api>/meeting-guests {"channel":"ev-<d>","name","email"?}` (NIP-98, a member who is an
    admin of that chat) → `{"pubkey","held"?,"member"?}`; the belfry puts them in the chat
    (a 9000 with `invited-by`, `name`, and `unsaved` when there is no e-mail). Tried up to six
    times, 1 s to 5 s apart, while the belfry answers `no_channel`, `not_host`, `signer` or
    there is no connection (the chat may not be on the relay yet). Then one new version of the
    event with their `p … invited` tags. Errors (fixed messages): 422 `invalid`, 403 `not_host`
    / `guest`, 404 `no_channel`, 409 `unsupported`, 503 `signer`.
  - On the event's page, under when and where: "People · N · M there": the maker, the invited
    and whoever answered; under each name "There", else their RSVP, else "Host", else
    "Invited", plus "· account held by you" for a name-only account I made (a guest join in
    that chat with `unsaved`, `invited-by` = me). A host sees per person a button "Confirm"
    ("Check in" from an hour before the start; "✓ There" once marked): kind 1985 in the chat,
    `[["h",<chat>],["L","belfry/attendance"],["l","attended"|"absent","belfry/attendance"],
    ["p",<pubkey>],["a",<coord>]]`; the latest label per person by a host counts. Hosts also
    add someone by name (the call above, then 9000 + a new version) and "Hand over" an account
    they hold: `POST <api>/meeting-guests/transfer {"pubkey","email"}` → `{"transferred":true}`
    (409 `not_yours` / `has_email` / `taken`).
  - Elsewhere: the page's subtitle "Meeting · members only"; rows say "Meeting" and "N people"
    (maker + invited + who answered) instead of "N going"; "Your events" includes meetings I am
    invited to; made from a channel's ＋, its URL goes into that channel's message box.
- **Audio in messages** (59c4b10). An attachment whose imeta `m` starts with `audio/` is a
  player in the feed: play / pause, position / length, one at a time, nothing fetched before
  play. The web records Opus in WebM (Chrome, Firefox) or AAC in MP4 (Safari): play both.
  Recording on Android: 19.25.

### 19.24 Several accounts on one device (Android, 2026-11-12)

Not in the web chat (a browser profile holds one account). For the iPhone app to port.

- **An account** is one identity in one belfry: id `<pubkey hex>@<domain>`. Two identities in
  one belfry are two accounts; so is the same person in two belfries. The demo is an account.
- **Everything is kept per account**, named after the account's *slot* (`""`, `a2`, `a3`…; a
  numbered slot is never given twice): the saved session (session key, bunker URL, community
  document, guest state) under `session` / `session@<slot>`, the push device key K under
  `push-key` / `push-key@<slot>`, and a store of its own (event log, outbox with its files,
  drafts, settings, last channel): `belfry.db` / `belfry-<slot>.db`. The list itself
  (`accounts`: current id, next slot number, and per account id, slot, domain, pubkey, and what
  the switcher shows: name, address, community name, picture, guest) holds no secret.
- **Migration.** A device with the one saved session of earlier versions gets a list of one
  account in the empty slot, whose names are the old ones. Nothing is moved or signed again:
  the person stays signed in, queued outbox items stay queued. An entry whose saved session
  cannot be read is dropped when it is opened.
- **Signing in** to an identity that is on the device keeps its slot and store (a new session
  key replaces the old); a new one gets an emptied store. It becomes the open account.
- **One account is live**: switching stops the open session (relays, subscriptions, signer
  connection) and starts the other from its store. A non-open account's outbox waits until it
  is opened. (A client may do better; say so.)
- **The switcher** is behind "you" at the drawer's bottom-left: the accounts (face, name,
  `name@domain` or "Guest · community" or the community's name; a check on the open one; a dot
  when a notification came for it since it was last open), "Add an account", "Me". Add an
  account = the sign-in screen over the app with a back arrow (address + code, browser, scan
  an invitation, demo); the open account is untouched until the new one is in.
- **Push.** Each account registers the device with its own belfry: the same APNs/FCM token, its
  own K. A payload is tried with each account's K; the one that opens it says whose it is (the
  tap rule of 19.19 then uses that account's domain). The notification carries the account id;
  a tap opens that account first, then the target. With several accounts the notification
  names the account (its address, else its community). Because a belfry keeps one owner per
  token, one account per belfry registers: the open one, else the first; the open account
  registers first, the others once per launch through a short-lived signer connection.
  Signing out removes that account's row; the token itself is deleted with the last account.
- **Links.** A guest link (`chat.<domain>/join/<token>`), opened or scanned: no account in that
  belfry → the join screen, adding an account ("Already have an account? Sign in" leads to Add
  an account and the link is offered after); one account there → it is opened if needed and
  offered "Join with your account?"; several → "Join with which account?", then the same. An
  event link opens in an account of its belfry (the open one first); none: a fixed message.
- **Sign out** signs out of the open account only (revoke, wipe its store, forget its session
  and K) and opens the next account in the list (the one after it, else the one before); the
  sign-in screen only when none is left.

**Scan an invitation** (same date). On the sign-in screen, a row opens a camera scanner. The
camera permission is asked there. Only a QR code whose text the guest-link parser takes
(`https://chat.<domain>/join/<token>`, `/#/join/` too; at most 512 characters) counts; it then
goes exactly where an opened link goes. Anything else: the fixed text "This isn’t a Belfry
invitation." for three seconds, scanning goes on. No text of a code is ever shown. Android:
CameraX + ZXing, no Play services.

### 19.25 Audio recording (Android, 2026-11-12; web 59c4b10 `core/recorder.ts`, `ui/Recorder.tsx`)

What is posted is the web's: a kind 9 message in the channel (or the event's chat) with content
`🎙 Recording · <clock>` (+ ` · N parts`), the files as attachments through the outbox (imeta
`url`, `m`, `size`, `x`, `alt <file name>`; the URLs appended to the content). Clock: `m:ss`,
`h:mm:ss`. File names: `recording-YYYY-MM-DD-HHMM[-partN].<ext>` in the device's time zone.

- **Format.** Record AAC-LC, one channel, 32 kHz, 48 kbit/s as ADTS (`.aac`): frames with their
  own headers, written as they come, so a file cut anywhere is whole up to its last full frame.
  Never record straight to MP4 (its index is written at the end; a cut file does not play).
  To post, make an `.m4a` (`audio/mp4`) from the frames without re-encoding, per part, in one
  go: `ftyp` (M4A / mp42 / isom), `moov` first (mvhd, one trak: tkhd, mdhd with timescale =
  sample rate, hdlr `soun`, smhd, dref, stsd/mp4a/esds with the 2-byte AudioSpecificConfig,
  stts one entry of 1024, stsc 32 frames a chunk, stsz, stco), then `mdat`. `tools/adts2m4a.py`
  is that writer; `core/src/test/resources/audio/` holds a sample and its expected output. If
  making it fails, post the `.aac` (`audio/aac`). iOS may record AAC in a CAF or ADTS file the
  same way, or use fragmented MP4, as long as a kill loses seconds only.
- **Parts.** 30 minutes each (56 250 frames; about 11 MB; Blossom takes 25 MB), each a file
  that plays alone. Up to three parts: one message. More: one message a part, content
  `🎙 Recording · <clock of the whole> · part K of N`.
- **Rules** (`core/audio/Recorder.kt`, `RecorderTest`): one recording at a time. Pause / resume
  by the person. An interruption (a call, an alarm: transient loss of audio focus) pauses and it
  resumes by itself when that ends, unless the person paused meanwhile. Another app taking the
  audio for good pauses until the person resumes. Not started under 50 MB free; stopped and
  kept under 15 MB. A microphone error stops and keeps. Each has a fixed text (`RecNotice`).
- **Keeping it going.** Android: a foreground service of type `microphone` started while the
  app is in front, with Pause / Resume and Stop in its notification, and a partial wake lock.
  The microphone permission is asked at Start. iOS: the `audio` background mode.
- **At the end** (not in an event's own chat, `ev-…`, where it is posted at once): "Which event
  or meeting was it?": Belfry events not cancelled that start within 12 h and ended less than
  36 h ago, the one going on first, then the nearest, six at most; or the channel it was
  started in. (The web also offers "New meeting…"; Android does not yet.)
- **Left on the device.** Each recording has a small state file (id, account, channel, start,
  recorded ms, state). One not posted is offered in the chat, above the message box: "An
  unfinished recording · <clock> · <day>", "Post it" / "Discard" (Discard asks). One whose
  state still says recording was cut short: its length is measured from its frames. A
  recording is deleted from the device only once the outbox holds its files.


### 19.26 Guest mode: opening an invitation reads the channel at once (2026-11-12)

(collective-belfry `docs/guests.md` "Opening it: guest mode", `guests.py`; web village-app
b2e968b `core/guestmode.ts`, `core/guestjoin.ts`, `ui/GuestJoin.tsx`.) Replaces the name screen
of 19.4 for people who have no account on that belfry. Joining with an account (19.4, 19.24's
"which account?") is unchanged.

- **Opening the link, no account here.** No screen asks anything. The device makes its session
  key (one per invitation, kept until the join succeeds: a retry signs with the same key and the
  belfry answers with the same guest) and sends `POST <api.channel_invites>/<token>/join` with
  body `{}` (NIP-98 by that key). 200 →
  `{"channel","new":true,"guest":true,"reading":true,"bunker_url","pubkey"}`. The session's
  pubkey is the answer's `pubkey` (do not ask the signer for it first). `reading` absent or
  `true` → guest mode; `false` (a belfry that still names guests) → a plain unsaved guest.
  Errors by code, fixed texts: 410 `closed` "This invite can’t be used any more. Ask for a new
  one.", 410 `for_agent` "This link is for an AI agent, not a person.", 409 `unsupported` "This
  belfry does not take guests.", 422 `name_needed` (an older belfry) "This belfry is being
  updated. Try again in a few minutes.", 409 `session_taken`: forget the key, make a new one and
  send once more (then give up). The invite's info (`GET …/<token>`) is read alongside for the
  loading line and, when the join fails, to say why (`state` used / expired / revoked → its
  fixed text, 19.4).
- **One loading screen** from the moment the link is read until the channel can be drawn in
  full: a spinner and "Opening # <channel_name>…" ("Opening…" until the info is in). It stays
  while the session is made and until the groups relay has sent its stored events (EOSE) or
  refused the key, at most 10 s after the session exists. Nothing else is drawn in between: no
  empty channel ("… is new · Invite people"), no home. A failure replaces it with the fixed
  "This invite can’t be used" screen (Try again when not closed, "I have an account: sign in",
  Close).
- **Guest mode** (the device's guest record says `reading`; kept with the saved session): the
  channel shows; where the composer would be, a bar "**Guest mode** · You’re reading
  # <channel> as a guest." with **Join**. The thread screen and inline threads show the same bar
  (no reply box). An empty channel says "No messages here yet." (no Invite button).
  **Nothing is sent**: every write (messages, replies, reactions, edits, RSVPs, votes, to-dos,
  profile, invites, follows, the first channel of an empty belfry, any belfry API call that
  changes something) is refused on the device where events are queued and API writes are made,
  and opens the Join sheet instead. No `seen` mark (19.21 / 11) is sent. Allowed: reading,
  `GET`s, push registration, `/guest/save`, `/guest/save/verify`, revoking the own session,
  using another link. Long-press / "add a reaction" on a message opens the Join sheet. The
  relay does not enforce this: it would store what such a key signs.
- **The Join sheet** ("Join # <channel>"): "Your name and e-mail address, and you can write
  here. We’ll send a 6-digit code to your e-mail to confirm it." Fields name (required, ≤100,
  spaces folded) and e-mail (required, `\S+@\S+\.\S+`), Continue, then "Already have an account
  on <domain>? Use its e-mail address." Continue → `POST <api>/guest/save {"email","name"}` →
  202. The code step: title **"Check your e-mail"**, "We sent a 6-digit code by e-mail to
  <the address as typed>. It can take a minute.", six boxes (the sign-in's), the sixth digit
  sends `POST <api>/guest/save/verify {"email","code","name"}` → 200
  `{"saved":true,"joined":bool}`; the guest record becomes saved and not reading, the bar goes
  and the composer is there (the channel then gets the guest's second 9000 with `name`: the join
  line). Under the boxes "Checking the code…" / the error / "Not there? Look in your spam
  folder."; "Send a new code" (locked 30 s after each send; "A new code is on its way to your
  e-mail.") and "Use another address" (back to the fields).
- **Errors** (never the server's text): `invalid` "That doesn’t look like an e-mail address.",
  `name_needed` "Your name is needed to join.", `too_many` "Too many codes for now. Try again in
  half an hour.", `wrong_code` with `tries_left` (int, collective-belfry d2b4c52) "That code is
  not right. N tries left." / "… 1 try left." / (0) "That code is not right. Send a new one.",
  without it "That code is not right. Check the e-mail and try again." (boxes emptied), `expired` "That code has expired. Send a new one.", `not_guest` "This guest access
  has ended. Ask for a new invite.", no connection "No connection. Try again.", else "That did
  not work. Try again.". 409 `taken` (body `{"error":"taken","moved":bool,"nip05"?}`; `nip05` =
  that account's name@domain when the belfry can read it, d2b4c52): a step titled
  "You have an account here": "<address> already has an account on <domain>." + (moved) "Sign
  in with it: # <channel> is waiting there." / (not moved) "Sign in with it instead." and
  **Sign in instead** (+ "Use another address" when not moved). Sign in instead: the guest
  account is dropped from the device (its session revoked unless `moved`, where the belfry closed
  it already), the native sign-in (19.20) starts, and once signed in the channel opens. The
  native sign-in takes `name@domain`: its address field gets the answer's `nip05` when that is a
  `name@domain` of this belfry (lower-cased), else the typed e-mail when it is one; otherwise the
  field is empty with the fixed hint
  "Sign in with your address here (name@<domain>), or with the browser using the e-mail you
  typed." (The web's browser sign-in takes the e-mail itself.)
- **The save-your-account bar** of a guest who has a name but no e-mail (19.3: after their first
  message / reply / reaction, or a co-host link) opens the same sheet without the name field:
  title "Save your account", "Add your e-mail address to come back from any device. We’ll send a
  6-digit code to it.", body `{"email"}` / `{"email","code"}`. Done: "Saved. Sign in with
  <address> on any device." The bar is never shown in guest mode.
- **Other people's reading guests** (how everyone else's client reads the events). A key is
  **reading** in a channel when its latest kind 9000 there (in time order) carries
  `["reading","1"]`; a later 9000 without it, a kind 1985 `L belfry/guest` with `l saved` or
  `l member` for that `p`, or a 9001 ends it. For reading keys (except me): no join line ("…
  joined as a guest", 19.3), not in the channel's members (also when the relay's 39002 lists
  them), member counts, "active this month", the channel line's faces or mention / invite
  pickers. The Members tab adds one line "1 guest is reading" / "N guests are reading: they
  opened an invite link and have not joined yet." The join line comes from the later 9000
  without `reading` (which carries the name). A guest put in with a name and `unsaved` (a
  meeting's held guests, older links) never carries `reading` and is **not** hidden.
- Vectors: `vectors/guestmode.json` (events → reading keys, members, join lines per channel).
- (iOS) Differences from the text above, to carry back to Android's:
  - **`tries_left` and `nip05`** (collective-belfry d2b4c52): 422 `wrong_code` carries an int
    `tries_left` → "That code is not right. N tries left." ("1 try left."; 0 → "That code is not
    right. Ask for a new one."; absent → the text above). 409 `taken` carries `nip05` (that
    account's `name@domain`) when the belfry can read it: "Sign in instead" puts it in the native
    sign-in's address field; without it, the typed e-mail when it is `name@<domain>`; else the
    field is empty with the fixed hint above.
  - **No push registration while reading** (the web has no push; iOS registers once joined): the
    task asked for nothing to be sent before Join. `/whois` (a read sent as a POST) is allowed.
  - Automatic writes are skipped, not refused, while reading (seen marks, the first channel,
    push), so they never open the Join sheet by themselves.
  - Code: `Sources/BelfryCore/Model/GuestMode.swift` (`GuestModeGate`: `reading`, `refuse()`,
    `check(url:method:)`, `allowsWhileReading`; `GuestJoinError` / `GuestJoinFailure`;
    `GuestJoinForm`), `SyncEngine.guestMode` (enqueue / enqueueSigned return "" and ask to join;
    `signedRequest` and `upload` throw), `BelfryAPI(guestMode:)` (`signed` throws `guest_mode`),
    `DirectMessages` sends check it; `Derive`: `Group.reading`, `readingCount`, `onlyReading`,
    `amReading`; `BelfryAPI.joinAsNew(name: nil)` → `JoinedNew.reading`, `guestSave(email:name:)`,
    `guestVerify(email:code:name:) -> joined`. App: `AppModel+Guest.swift` (`openInvite`, the
    loading screen's wait, `sendJoinCode` / `verifyJoinCode`, `finishJoining`, `signInInstead`;
    `StoredSession.reading` / `guestChannel` in the Keychain), `GuestUI.swift` (`OpeningScreen`,
    `InviteProblemScreen`, `GuestBar`, `JoinSheet`). The Join sheet is presented from the root, so
    a write refused inside another sheet (channel details, an event page) opens it only once that
    sheet is closed. Tests `GuestModeTests`. Demo: `-guest opening|feed|join|code` (code 123456;
    `taken@example.org` answers `taken`, moved).

### 19.27 Read state across devices (kind 30078, `d` = `belfry:read`, 2026-11-15)

(web village-app branch `readstate`: `core/readcore.ts` = the pure rules below, `core/readstate.ts`
= the I/O.) What a person has read — per channel, per thread and per direct-message / e-mail
conversation, and how far the @Mentions list was seen — is the same on all their devices. There
is no NIP for read state (2026-11): like other clients (Jumble, Discordia…) Belfry uses NIP-78
app data, encrypted to oneself. Nobody else learns what you read. Not to be confused with the
public presence mark `seen:<channel>` (19.21 / 11, "N active members"), which is unchanged.

- **The event.** One replaceable event per person: kind **30078**, tags `[["d","belfry:read"]]`
  (+ the client tag), `created_at` = now (at least one more than the newest `belfry:read` event this
  device has seen), content = **NIP-44 v2** of the JSON below with the conversation key of the
  person's own secret and own pubkey (through the signer: `nip44_encrypt(own pubkey, json)`;
  Keycast allows it, the DM self-copies do the same). Published on the **community relay** (the
  members-only relay, NIP-42) by members and agents. Read with
  `{"kinds":[30078],"authors":[me],"#d":["belfry:read"]}` — always the exact `d` (other clients'
  bugs came from filtering by kind and author only). Ignore an event not by me, with another `d`,
  or that does not decrypt / parse to an object.
- **The JSON** (`v` 1): `{"v":1,"s":<unix s>,"m":<unix s>,"c":{"<group id>":<unix s>},
  "t":{"<thread root event id>":<unix s>},"d":{"<conversation key>":<unix s>}}`. Every number =
  read **up to and including** that second. `c` keys = the channel's group id (`h`), any kind of
  group (channel, pod, event chat, proposal); `t` keys = the id of the message a NIP-22 thread
  hangs off (`E`); `d` keys = the conversation key exactly as SPEC's direct messages and
  `vectors/mail-threads.json` name it (`n:<sorted pubkeys>`, `m:<address>|<subject key>`); `s` =
  the start (below); `m` = the @Mentions list seen up to. Keys over 200 characters are not stored.
  Unknown top-level fields are kept as they are (a newer client's), never dropped. Canonical text
  (so equal states give equal content): unknown fields first (keys sorted), then
  `v, s, m, c, t, d`, map keys sorted, no spaces (`serialize` in the vectors).
- **Reading it.** `floor(sec)` = now − 90 days, and for `c`, `t` and `m` also at least `s`
  (`s` does **not** apply to `d`: direct messages had per-conversation marks before this).
  `readUpTo(sec, key)` = max(the key's mark, floor). Garbage in a field (negative, not a number,
  a string, null, an array where a map belongs) is dropped; fractions are floored.
- **What is unread** (every client counts the same things):
  - channel `c[h]`: its top-level messages (kind 9 with that `h`, not deleted, the feed's own
    rules) by someone else with `created_at` > readUpTo. Thread replies do not count here.
  - thread `t[root]`: its replies (kind 1111, `E` = root, not deleted) by someone else after
    readUpTo, shown only when I am in it: I wrote the message or a reply, or `t[root]` holds a
    mark above its floor (I opened it before).
  - conversation `d[conv]`: its messages and e-mails (kind 14 / 15 / 4 / 1301 items) by someone
    else with their time (`at`) > readUpTo. **Reactions in direct messages (kind 7 / 5 rumors)
    never count and never move a mark.**
  - a mention is new when its `created_at` > max(readUpTo(`m`), readUpTo of its channel for a
    kind 9 / of its thread for a 1111).
- **Marking.** Only forward (`mark` never lowers a number). A channel on screen, app in the
  foreground, scrolled to the newest message: `c[h]` = the `created_at` of its newest kind 9 (mine
  included); again when a new one arrives while it stays so. A thread on screen: `t[root]` = its
  newest reply's `created_at` (the root's when there is none). A conversation on screen: `d[conv]`
  = its newest item's `at`. Opening the @Mentions list: `m` = the newest mention's `created_at`.
- **Merge.** Every number (`s`, `m`, each mark) is the highest of the two; unknown fields: the
  relay copy's, then the local one's. Commutative; an older event arriving late changes nothing.
  Every `belfry:read` event received (any order, any device) is merged into the local state, which
  the device keeps across restarts.
- **Publishing.** Never before this device has asked the relay this session (the request above
  answered with EOSE, whatever it held): a new device must not overwrite what others marked. After
  that, publish `prune(merge(local, newest remote))` when `covers(newest remote, local)` is false
  ("newest remote" = the received event with the highest `created_at`; nothing yet = the empty
  state). Debounced: 3 s after the last change, at most one every 10 s; flushed when the app goes
  to the background / the page is hidden. Through the outbox (it survives offline); a newer
  read-state item replaces one still waiting there.
- **Pruning** (before every publish): drop marks at or under their floor; then, while the
  entries weigh more than 40 000 (each = UTF-8 bytes of its key + 16), drop the oldest `c` / `t`
  marks first (ties: `c` before `t`, then key by code points), raising `s` to the newest one
  dropped (so nothing dropped turns unread), and only then the oldest `d` marks. `s` and `m` stay.
- **The start `s`, migrating.** First run with no stored state: `s` = now; this device's old
  marks are seeded in (the web's per-conversation DM marks → `d`, its "@Mentions seen at" → `m`;
  Android's DM marks → `d`), then merged with whatever the relay holds, then published if the relay
  lacked any of it. Channels had no marks before, so they start read (no flood of old unread).
- **Guests** (and guest mode) cannot use the community relay: their read state stays on the
  device (same rules, never published). The groups relay was not used: an event there needs an
  `h` (one channel's), is readable by that channel's members and would be lost with that channel.
- **Notifications.** When a mark arrives (from this or another device), badges and counts follow
  at once; the apps also remove their delivered notifications of that channel / conversation /
  thread whose event time is ≤ the new readUpTo. The belfry's push watcher does not read this
  event (it cannot decrypt it): a push for something already read elsewhere can still arrive.
- Vectors: `vectors/readstate.json` (merge of two devices both ways, out of order, unknown fields,
  parse, serialize, readUpTo, mark, prune by age and by weight, covers → publish or not).

### 19.28 The iPhone app's look and the web's latest (iOS, 2026-11-15)

Not protocol; how the iPhone app follows the web chat's phone layout, for anyone comparing.

- **Drawer.** ☰ (count: unread DMs + new @mentions + requests) or a swipe from the left edge
  (at the root of the screen's stack) slides the page right and shows the channel list under it:
  the belfry's name (its admins: opens Belfry settings), its logo and cover (`branding`), search
  over all channels, Requests (when something waits or I decide things), Upcoming events,
  @Mentions, Direct messages, Public channels and Members only in the admins' order
  (`belfry:channel-order`), groups nested under the channel they were made in, Your events, and
  me at the bottom (Me). The page dims; a tap on it or a drag to the left closes.
- **Pull-down.** The channel's one line pulls down from the top (short level, full level; the
  handle follows a finger and snaps; up past the short level or a tap outside closes). The
  description comes first, then the visibility line.
- **Composer.** iMessage's shape: a ＋ circle the height of the field on its centre line, the
  field a capsule growing to six lines with Send inside it. ＋ is the system menu with icons.
- **Message menu.** Holding a message opens the system's context menu: four quick reactions and
  More in a row, then the web's message menu; Delete opens the confirmation showing the message.
- **Look.** Neutral (ink on white, near-white on black) unless `branding.primary` is set: then
  that colour tints buttons and links, with white or near-black text on it (luminance > 0.4).
- **Group page, Requests, Roles, Membership, Branding** follow collective-belfry
  `docs/membership.md`, `docs/roles.md`; vouches in groups are kind 1985 `belfry/vouch`
  (core-tested).


### 19.29 The event screen, tickets, check-in and roles in a group (2026-11-15)

The belfry's contract of 2026-11-15 (collective-belfry `services/onboarding`, events.py; built
on the server in parallel), Xavier's request: one screen per event with its chat, photos and
people; tickets with a QR; checking people in at the door; roles per channel, group and event.

- **Roles in a group.** `admin` = NIP-29 admin (39001; in an event the creator is "Host", other
  admins "Co-host"). `steward` (events only: checks people in, nothing else) = kind 1985
  `["L","belfry/group-role"]`, `["l","steward"|"none","belfry/group-role"]`, `["p",<key>]`,
  `["h",<group>]`, `["by",<who asked>]` **signed by the groups key** (`_groups@domain`); the
  latest per `p` wins, labels by any other key are ignored, an admin is never a steward.
  `member` = everyone else ("Attendee" in an event). Changing one: `POST <api>/group-roles
  {"channel","pubkey","role":"admin"|"steward"|"member"}` by an admin of that group or a belfry
  admin → `{"role"}`; errors `not_allowed` (403), `not_in_group`, `last_admin`,
  `guest_not_saved`, `agent`, `events_only`, `always_admin` (409: the creator and the belfry's
  admins stay admins), `invalid` (422), `relay` (503). `"role":"removed"` takes them out of the
  group (an older belfry: 404 → the client's own 9001). Clients read roles from the relay.
- **A group's admins** (the server's change 3; web branch `checkin` model.ts): the relay's latest
  39001 (zooid lists only its own keys, the belfry's admins and the group's creator, never a
  co-host) ∪ the creator (first 9007) ∪ admins by role: per person the latest 9000 / 9001 for
  them in the group; a 9000 whose `p` tag has `admin` third → admin, a later 9000 tagged
  `["role","member"]` or a 9001 → not (a ticket's 9000, without `role`, changes nothing).
  "Co-host" / "Admin" in lists = such an admin who is not one of the keys that administer every
  group (the belfry's admins, the relay's key = the 39000's author, the groups key). May check
  people in: host, co-host, steward, any admin of the group, a belfry admin.
- **Free events**: on an event without ticket types a member's own going RSVP holds `<d>:free`
  (a code, in the check-in list).
- **Tickets.** Everyone holding a ticket (9000 with `ticket` in `ev-<d>`) has a code: 16
  lowercase base32 characters, the same every time. `GET /events/<link>` has in its viewer
  block (`viewer`, else `me` of events v1; both are read, `viewer` wins): `ticket_code`,
  `ticket_url` = `https://chat.<domain>/events/<link>/t/<code>` (what the QR holds; used only
  when it is https and ends with `/t/<code>`), `checked_in` (unix time or null), `roles`
  (subset of host, cohost, steward), `may_check_in`. Kept on the phone per event (offline:
  the QR shows without a connection). An older belfry sends none of these: no ticket button.
- **Check-in.** `POST /events/<d>/attendees {}` → `{"people":[{"pubkey","name","ticket",
  "ticket_title","rsvp","checked_in","role"}],"going","checked_in"}` (hosts, co-hosts,
  stewards); `POST /events/<d>/checkin {"code"}` or `{"pubkey"}`, optional `"undo":true` →
  `{"person":{…},"already"}`; `no_ticket` (404, also another event's code), `not_allowed`
  (403). The belfry records it as kind 1985 `["L","belfry/ticket"]`,
  `["l","checked-in"|"not-checked-in","belfry/ticket"]`, `p`, `h`, `by`, signed by the groups
  key; the latest per `p` wins. The list is drawn from the last answer with newer labels laid
  over it (every checker's phone updates live), else from the ticket holders on the relay.
  A 404 without one of these codes (or a 405) means the belfry is older: "This belfry needs an
  update."
- **A scanned text** counts only when it is an http(s) URL whose path (or fragment) ends
  `/t/<16 base32>`; only the code is sent, nothing of the text is shown. The same text is
  ignored for 3 s. Results: green "<Name> · <ticket> · checked in", amber "Already checked in at
  14:02", red "Not a ticket for this event" (2 s, with the success / warning / error haptic).
- **The link** `https://chat.<domain>/events/<link>/t/<code>` (also after `#`): the event
  screen; for those who may check in, a card on top: who it is, the ticket and whether they are
  in, asked with `"peek": true` on `/checkin` (nothing recorded by opening a link), then "Check
  in" → "Checked in at …" with Undo ("Already checked in at …" when they were). An older belfry
  without peek: the card shows "Check in" only. The scanner checks in at once.
- **"Check people in"** shows on the header from 00:00 of the event's first day to the end of its
  last day (the device's zone), for host, co-host and steward (the API's `may_check_in`, else
  the relay's roles); always in the screen's menu and the People tab for them.
- **The event screen** (iOS): pushed from Events, a card, a universal link and Your events. The
  header has three levels with the channel pull-down's handle: half (opens there: cover, title,
  when, where, my status as the main control, who is going), up (the bar names the event and
  its date, the content takes the screen; typing in the chat goes up), full (hosted by, asking,
  going, maybe, the description, the address with Share, the hosts' tools). Under it Chat ·
  Photos · People: the group's feed and composer; its photos newest first with "Add photos" (one
  message through the outbox); hosts / going / maybe with a message button. Someone not in the
  group (no ticket yet; a guest reading through the API) sees the header and the description only.
- **A group's metadata** (name, description, picture, access): a client publishes its own 9002
  only when the relay lets it (in the latest 39001, the creator, a belfry admin), and then carries
  every other tag of the current metadata (the relay replaces it all: a 9002 with only a name
  dropped closed / prompt / vouches / picture); otherwise `POST /group-meta {channel, name?,
  about?, picture?, closed?, prompt?, vouches?}`. Accept / Decline of a closed group's 9021 only
  for those the relay lets moderate (an admin by role vouches); an event's applications go
  through `POST /events/<d>/decide` for co-hosts by role.
- **People lists** (channel Members, a group's page, an event's People): face, name, the role
  there as secondary text when it isn't the default; no label editor. A tap pushes the profile,
  which shows "In <group>" with the role there: a picker (Member / Admin; Attendee / Co-host /
  Steward) for that group's admins and belfry admins, saved with `/group-roles`, and "Remove
  from <group>" (9001). The Host is never changed there.
- Core-tested in `GroupRolesTests` (stewards, the groups key only, latest wins, admins replace,
  check-ins, event days, scans, the viewer block, the three calls against a stub belfry).

### 19.30 Deleted and archived groups (the belfry's contract of 2026-11-16)

Xavier's request, after a card in #demo on belfry.sh ("⬡ New pod: Canal", group
`pod-canal-41ec`, about which the groups relay returns nothing at all) opened "This group isn't
here yet. It shows once the relay sends it.": a deleted group says so and can't be tapped; a
link to it says so; and a group can be **archived** as a softer way to delete. "Group" here is
anything with a NIP-29 group id that people open from the channel list or a card: channels and
groups (ids `pod-…`). Events and proposals keep their own cancel / status mechanisms.

- **Deleted.** A group is deleted when (a) a kind 9008 for it is known, or (b) the groups relay
  was asked for its metadata and answered that it has none. Until the relay answered, a group
  nothing is known about is **unknown**: its card shows as an open one's (the name from the
  card), never "deleted" on a guess, and the sentence "It shows once the relay sends it" is gone.
  - (iOS) How (b) is decided: after each EOSE of the groups relay's live subscription (at most
    once a minute), and when a card or a link names a group this device knows nothing about, the
    app asks `{"kinds":[39000],"#d":[general, <up to 100 ids>]}` for the channels and groups it
    knows (not events, not proposals, not one it is still creating) and the groups its cards
    name. An answer counts only when it names `general` (always asked along, always there: a
    timeout, a refused or an empty answer proves nothing). Each asked id the answer does not
    name is marked absent with the newest 9007 / 9002 / 39000 this device held for it (0: none);
    one it names loses the mark. A marked group is deleted until something newer about it
    arrives. The marks are stored (`groups-absent`), so the state holds offline. This also
    catches a group deleted while this device was away and whose 9008 the relay did not keep
    (the device still holds its old metadata). Never asked as a guest (the relay shows a guest
    only their own channels: absence proves nothing) and never in guest mode. `general` is never
    deleted by absence.
  - The card in the parent: the group's name if still known (from the card's text "⬡ New pod:
    <name> · …" / "⬡ New group: …", else "A group"), "This group has been deleted", greyed, not a
    button (no chevron). The card is never removed with the group.
  - A route to a deleted group (the channel, its page, a link, a notification, a search result,
    a `#` reference): a plain screen "This group has been deleted" with the way back. No
    composer, no pull-down, no settings.
  - A deleted group is in no list (channel list, pickers, `#` references, @Mentions, search).
- **Archived.** `["archived","1"]` on the group's kind 9002, read like `prompt` / `vouches`: the
  latest 9002 that says anything about it wins; `["archived","0"]` unarchives. Every 9002 keeps
  the group's other settings (name, about, picture, closed, prompt, vouches) and, while it is
  archived, `["archived","1"]`. `general` is never archived (a tag on its 9002 is ignored; the
  belfry answers `always_open`).
  - Who: whoever may edit the group (its admins, admins by role, the belfry's admins). Those the
    relay lets edit (its 39001, the creator, a belfry admin) publish the 9002 themselves; an
    admin by role sends `POST <api>/group-meta {"channel","archived":true|false}`. While
    archived the belfry refuses every other change with 409 `archived` (`/group-meta`,
    `/group-roles`, `/channel-invites`, `/channel-guests`). A belfry from before archiving
    answers ok and changes nothing: (iOS) the app looks for the change for 5 s (or trusts an
    `archived` in the answer), then says "This belfry can't archive yet: it needs an update."
  - An archived group is in no list (channel list, pickers, `#` references, groups of a
    channel, requests, the drawer's counts) but still opens from its card, a link and search:
    everything is readable. Under the header: "Archived · read only" with Unarchive for those
    who may. No composer, reactions, replies, edits, to-dos, pins, invite, follow, roles or
    settings. Its card in the parent: name, "Archived", greyed, still a button (it opens the
    group read only).
  - Archive sits in the group's settings with a confirmation: "Archive <name>? It leaves the
    channel list and nobody can post in it. You can unarchive it later."
  - A row "Archived" at the very bottom of the channel list, only while there is at least one I
    can open (one I am in or run; for a member every archived channel), opens a screen listing
    them; a tap opens the group read only.
  - The relay enforces none of this: an older client can still post in an archived group, and
    those messages show. (iOS) The app itself queues nothing for an archived or deleted group
    (`GroupLock`: the last check in the outbox; only the unarchiving 9002 passes), whatever a
    screen forgot to hide.
- (iOS) A group's page (its card, a request) is a screen pushed on the main stack, never a
  sheet; an archived group's card pushes the group itself, read only.
- Core-tested in `ArchiveTests` (deleted by 9008; unknown until the relay answered, then
  deleted; a stale copy; coming back; one being created; archived by the latest 9002, unarchive,
  `general`; the 9002 keeps every setting; the outbox lock; the card's name; the questions).

**Revised 2026-11-17 (the web's groupstate.ts; a just-made proposal showed "This group has been
deleted" on the iPhone):** a group this device holds its own metadata of (9007 / 9002 / 39000,
including my queued or just-sent creation events) is there, whatever an earlier answer said; it
is never asked about. Only channels and groups can be deleted by absence: #general, events
(`ev-`, `ws-`) and proposals (`prop-`) only by a 9008 not older than their latest 9007. The
question per group is `[{"kinds":[39000],"#d":[ids]}, {"kinds":[9007,9002,9008],"#h":[ids]}]`
and counts only when answered to EOSE: events found go into the log and clear the mark; nothing
= absent; no EOSE (timeout, CLOSED) = unknown, which shows the normal screen, never the deleted
one. Never asked while the outbox holds events of that group; an unknown one at most every 10 s,
one marked absent again after 5 min. (iOS) `Derive.deletableByAbsence / knowsMeta /
presenceCandidates / presenceAfter`, `GroupPresence.filters / due`, `Relay.queryComplete`; the
app's snapshot follows the outbox at once (`SyncEngine.outboxVersion`), so a screen opened right
after my own action sees it.

### 19.31 Five places, on-brand names, three roles (iOS, 2026-11-16; the owner's canvas "One belfry, five places")

Layout first (each client draws it its own way), then the parts other clients must agree on.

- **The places.** A bottom bar: Home · Calendar · Create (＋) · Groups · Town. Home = what needs
  me today on the open belfry (requests for stewards and vouching members, a new agreement of
  the charter, to-dos on me, new mentions, unread direct messages, events of the next 7 days I'm
  part of or invited to, unread channels and groups); Calendar = My calendar (hosting, going,
  maybe, applied) · Invited (a meeting's `invited` with no answer) · Discover (the rest); Groups =
  My groups (pods I'm a member or admin of) · Active (mine with a message in the last 30 days) ·
  All (every listed pod; not mine: Join when open, "by application" when closed); Town = the
  Townsquare and a drawer with only the town's places; Create = Message, Event, Meeting, To-do,
  Group, Proposal into a chosen channel (default: the one on screen, else the Townsquare). Rows never carry
  action buttons for events: the state in words ("you host · check-in today", "going",
  "invited · not answered yet"). Chats, events and profiles push over the places; the bar shows
  only at a place's root. Guests: Home · Calendar · Town.
- **The drawer's sections** (by group id): The town = `general`, Members (the members and their
  requests; called "the Gates" until 2026-11-17), the Charter (19.32: shown when the `charter`
  group exists, or to stewards); then the categories of 19.34 (without them: Building together =
  `proposals` and `website`; Community life = every other channel). The stewards' order
  (`belfry:channel-order`) holds inside each section. Pods are not in the drawer (their own
  place); the `charter` group is never listed as a channel. (iOS, 2026-11-17) Above The town a
  row **Today** opens Home; Home has the same ☰ and drawer. The drawer's header has a gear for
  Belfry settings (stewards); each category's header a ＋ for a new channel in it.
- **On-brand names** (display only; ids, mail addresses, links and wire values never change):
  `general` → "Town square" (two words since 2026-12-25; the older default "Townsquare" as the group's own name counts as the default too), only while the group's own name is still its default (empty, its
  id, or `#` + id, any case: a renamed channel keeps its name; `vectors/placenames.json`). Since
  2026-11-17 that is the only one: `events`, `proposals` and `website` show their own names (they
  read "Fairground", "Assembly", "Scriptorium", and `general` "Square", until then). Fixed rows of
  the drawer: Town square, Members, Charter.
- **A belfry may have only `general`** (collective-belfry 784d1a4, 2026-11-17): a new belfry no
  longer gets `events`, `proposals` or `website` (`website` is made by the belfry the first time it
  posts its changelog there). Nothing may assume they exist: Create posts into the channel on
  screen, else `general`; Calendar and Home read events from every group; a website proposal goes
  to `website` when it exists, else to the channel it was proposed from (web Chat.tsx
  `group('website') ? 'website' : id`). Community life (19.34) shows, empty with its ＋, to any
  member who is not a guest, so a member can start the first channel. The members' directory with its requests is
  called "Members" (it was "Gates" until 2026-11-17). (iOS) `WorldContext.placeNames` = true in the app, false in the shared vectors;
  `PlaceNames` in `Model/Charter.swift`.
- **Three roles** as people read them: Steward (the built-in `admin` role, the stewards group) ·
  Member · Guest. A belfry's `GET /roles` label "Admin" for the `admin` role is shown as
  "Steward"; a custom label stays. The per-event / per-group check-in role (wire value `steward`
  in the `belfry/group-role` label and `POST /group-roles`, 19.29) is shown as **Door**.
- **Add an agent** (19.16): on my own profile, members only (not guests, not agents): a short
  explanation and "Add an agent", which makes a one-agent link (`POST /api/v1/channel-invites`
  `{"channel": "general", "agent": true}`) and shows one line to paste to the agent:
  `Join <belfry name> as my agent: read <agent_url> and follow it.` (`agent_url` from the
  answer, https only, never built from typed text). With my agent there (one per member by
  default: `POST /agents {}` → `limit`), the section shows it with "Remove this agent…" instead;
  stewards (unlimited) see "Add another agent".

### 19.32 The charter (iOS, 2026-11-16; `vectors/charter.json`)

A short list of agreements that every person ticks for themselves. It reuses the to-do list
(19.8, 19.11) of one NIP-29 group so no new kind is needed.

- **Where.** The group `charter` on the groups relay (a fixed id), made by the steward who writes
  the first agreement: 9007 `["h","charter"]`, then 9002 `["h","charter"],["name","Charter"],
  ["about",…],["open"]`. Clients never list it as a channel or group.
- **An agreement** = kind 2100 in that group: content = its title (trimmed, ≤ 300 UTF-16
  units), tags = the to-do list's `["t", <list id of "charter">]` (sha256hex("osv-village:charter")
  [:16] = `d93ecde52eff27c7`), `["h","charter"]`, plus `["each","1"]` (a to-do each person does
  for themselves), `["order","<int>"]` and an optional `["about","<one line ≤ 200>"]`. Only a
  2100 by a **belfry admin** (belfry.json `admins`) with `each` = 1 counts.
- **A change** = kind 2101 `["e",<agreement>],["action","edit"]` + the same `t`, `h`, `each`,
  with content = the full title and the full `about` / `order` tags (latest wins; a missing
  `about` empties it; a missing `order` keeps the place). Only a belfry admin's edit counts. If
  the title or the explanation changed, that edit's `created_at` becomes the agreement's
  **text time**. A reorder alone changes nothing else. **Removal** = 2101 `action` `delete` by a
  belfry admin (not only the author, unlike ordinary to-dos).
- **A person's agreement** (since 2026-12-15, ONB-102, server docs/charter.md: "always reuse as
  much as possible existing kinds / nips") = their own NIP-25 reaction: kind 7, content `👍`,
  `["e",<agreement>]`, `["p",<agreement's author>]`, `["k","2100"]`, `["h","charter"]`. Taking it
  back = a NIP-09 kind 5 by the same person deleting it (`["e",<reaction>]` per reaction,
  `["k","7"]`, `["h","charter"]`). Readers count a `👍` or `+` (last `e`; `k` 2100 or none); a
  kind 5 counts only for its own author's reactions. **Before** that a tick was their own 2101
  `action` `done` (and `undone` to take it back), same tags as an agreement; readers still count
  those. Counted **per author** (an ordinary to-do's `done` is once for everyone; here it never
  is); for one person the **newest** of their 2101s, their reactions and their reactions'
  deletions (at the deletion's time) decides. A person **has agreed** when that newest tick is on
  and its `created_at` ≥ the text time; one older than the text time is **stale**: that person is
  asked again, for that rule only (the owner's decision). Writers send only the reaction; the
  iPhone takes back a tick that is only an old 2101 `done` (no reaction to delete) with a 2101
  `undone`. Cases: `vectors/charter.json` `reaction_cases`.
- **Order**: `order` ascending (none = last), then `created_at` of the 2100, then id.
- **What members see.** The charter page: "You agreed · <date>" (the newest of my current ticks,
  once all are ticked), else how many wait; each rule with my tick and "N of M members" (people
  in `general` who are not guests or agents). Stewards also: New agreement, edit (changing the
  words says it asks everyone again), reorder or remove, and a count opens Agreed / Not yet. A
  rule I haven't agreed to is highlighted ("NEW", or "CHANGED" when my tick went stale) and Home
  shows "1 new agreement to read" until I tick it. A new or changed rule never stops anyone from
  posting (the owner's decision): a reminder only. No agreement yet: stewards see "No agreements
  yet · Write the first agreement"; everyone else sees no Charter row, and joining skips the step.
- **Older clients** see the `charter` group as a channel named "Charter" with to-dos marked done
  by whoever ticked first. Clients that know this section hide it.
- **People who can't read the group** (guests, applicants): `GET https://belfry.<domain>/api/v1/charter`
  (no auth) → `{"agreements": [{"id", "title", "about", "order" (null = none), "added", "text_at"}]}`;
  belfry.json `charter: true|false`. A guest's request carries the ids ticked (`agreed`); once a
  member, the belfry signs those ticks for them (collective-belfry docs/charter.md), so a
  just-accepted member is not asked again.
- **A new member's first minutes** (web `welcomeDue`): shown once on a device that saw the
  account's guest become a member, when a charter exists and the person never ticked an agreement
  (any 2101 of theirs in the list), not to a member's agent or a steward: Welcome (mark, name,
  description, who let them in) → each agreement ticked ("4 of 6 agreed" until all) → name and
  photo, with Skip.
- Core-tested in `CharterTests` (the vector: admins only, `each` only, reorder without asking
  again, a text change making a tick stale, outsiders' edits and removals ignored, removal by
  another steward; the actions' tags; the names; the charter group out of the channel list).
- (2026-11-18, Xavier) **Every agreement ever added and not deleted is listed**, in its order: a
  client asks the charter's 2100 / 2101 (`#h` = `charter`) whole, without `since`, beside its other
  subscriptions (a first subscription limited to the newest events of every group missed old
  agreements on a busy belfry). **Each row shows the title and up to two lines of the
  explanation**; when it is cut, "more" opens the whole text (the charter, the first minutes, a
  guest's apply sheet, the Apply form, the Home reminder, which reads "<title>: <explanation>").

### 19.33 E-mail threads in a channel (iOS, 2026-11-16; web mailthreads.ts at mail-chat 338d296; collective-belfry docs/mail.md; `vectors/mailthreads.json`)

Nothing new on the wire; each client joins a shared inbox's e-mails into threads.

- **An e-mail from outside** = a kind 9 in the group **by the groups key** with `client belfry-mail`
  and `mail-from` (plus `mail-name`, `subject`, `message-id`, `in-reply-to`, `references` (at most
  10 ids), `belfry-auth` = `pass` when DKIM or SPF aligned, `mail-original` url / key / nonce).
  **What went out** = a kind 9 by the groups key with `client belfry-mail-out`, `mail-to`,
  `subject`, `message-id`, `sent-by` and `e` = the e-mail it answers. Anyone else's kind 9 with
  `client belfry-mail` is **a member's own mail**: an ordinary message with a small "via e-mail"
  beside its time and "Full e-mail" in its menu (the original on Blossom, AES-GCM).
- **Joining**, oldest first: an e-mail whose References + In-Reply-To (taken newest first) name the
  `message-id` of one already in a thread joins it; else the same sender (address, lower case) with
  the same base subject (Re:, Fwd:, AW:, SV:, TR:, WG:, Antw:, Rif:, R: and `[n]` aside; spaces
  folded; lower case) joins theirs; else it starts a thread and is its **root** (the thread's id:
  route, labels, replies). What went out joins the thread of its `e`. Subject of a thread = the
  root's base subject; its name = the first `mail-name` given; `lastIn` = the latest e-mail received;
  `refs` = every Message-ID in it, oldest first.
- **The team's talk** = NIP-22 replies (kind 1111) under any e-mail of the thread (older clients
  hung them under a later e-mail): counted, and shown in the thread with the e-mails.
- **State**: walk the thread's e-mails and its `belfry/inbox` labels (kind 1985, `e` = any of its
  e-mails) by time (then id): `l open` / `l closed` set it; `l assigned` + `p` sets who has it (no
  `p` = nobody); an outgoing e-mail counts an answer and turns Open into **Answered** (`waiting`);
  an incoming one other than the root turns it back to Open (they wrote back).
- **The feed** shows one row per thread at its latest activity (the latest e-mail either way or
  team reply): sender, subject, a line of the latest e-mail, state, who has it, counts. Its e-mails
  are not shown as messages, and its replies don't resurface as thread activity.
- **Round 6 (2026-11-18, the owner's mock-ups Mail-A / Mail-B; replaces the two bullets below
  for the look, the wire is unchanged)**: every entry of the thread is an ordinary message row
  (face, name, a small tag, time, text): an outsider's e-mail = their initials, name (or address)
  and the tag **"guest, by e-mail"** (no frame; "unverified sender" under it when `belfry-auth`
  isn't `pass`; "Full e-mail" and Copy in its menu); what went out = the member of `sent-by` with
  **"sent as <alias>@"** (alias = 19.33's `mailLocal`); a NIP-22 reply = the member's message with
  **"team only"**. The subject is the thread's title (not repeated per e-mail). The composer has two
  segments above the field, **"Reply to <first name>"** (the default when the thread opens; the
  first word of `lastIn`'s name, else its address) and **"Comment"**, and one line under them:
  reply = "An e-mail from **<alias>@<domain>** to <name>"; comment = "Only members of #<channel>
  see this. **<First name> does not.**" The modes look different: the chosen segment filled, the
  field's border and Send in blue for an e-mail, yellow for a comment. Someone who may not answer
  by e-mail (not an admin of the channel, the inbox off, nothing received) gets no segments, only
  Comment. 8 s Undo unchanged; after an e-mail the thread stays in reply mode. The feed's row is
  shaped like a message too: initials, name, "guest, by e-mail", time; the subject; a line of the
  latest e-mail; state, who has it, "N e-mails · N comments".
- **The thread** (before round 6): the e-mails in frames (received light, sent solid, "unverified sender" when
  `belfry-auth` isn't `pass`, "Full e-mail"), the team's replies, the state with Take / Close for
  the channel's admins, "Team only: <sender> sees only what is sent by e-mail." ONE composer with
  a line above it: "Message will be sent in this thread" (a NIP-22 reply under the root) and, for the
  channel's admins while the inbox is on, "Reply by e-mail instead"; then "This will be sent to
  <name> by e-mail", "From <address> · Re: <subject>", "Only send in this thread instead", the
  composer in the e-mail colour. Sending by e-mail waits 8 seconds for Undo (leaving the thread
  sends at once), then goes back to thread mode.
- **Answering by e-mail**: a kind 1301 (Nostr Mail) to the bridge: `mail-from` = the channel's
  address, `rcpt-to` = `lastIn`'s address, `subject` = "Re: " + `lastIn`'s base subject, `e` =
  `lastIn`'s event id; the MIME From = "<my name> for <channel name>" <address>, In-Reply-To =
  `lastIn`'s Message-ID, References = the thread's other Message-IDs (the last 10) then In-Reply-To.
- **The channel's address** (web model.ts `mailLocal`, server `mail.channel_by_slug`): its plain
  alias `slug(raw name)` (else the id without a `-xxxx` suffix of 3–8 [0-9a-z]) when a belfry admin
  (or the relay's own key) made it (its first 9007; none known: yes) and exactly one group answers
  to that alias (by its suffix-less id or its slugged raw name); else its id. slug = lower case,
  accents folded, runs of anything else → "-", trimmed, 40 at most. The raw name is the
  metadata's, before the on-brand names of 19.31.
- (iOS) `Model/MailInbox.swift` (`mailThreads`, `mailLocal`), `MailUI.swift`, core-tested in
  `MailInboxTests` (the vector: joining by references, by subject, the answer, the team reply,
  labels on a later e-mail, the feed; the address rules).

### 19.34 Channel categories (iOS, 2026-11-17; `vectors/categories.json`, reference `tools/vectors/categories.py`)

The stewards sort the town's channels into categories. Same event as the channel order: kind
30078, `d` = `belfry:channel-order`, on the community relay, by a belfry admin; the latest by a
belfry admin wins (anyone else's is ignored). Its content gains `categories`:

    {"order": ["general", "garden-3f2a", "kitchen-7d10", "repair-cafe-91bc", "proposals"],
     "categories": [{"id": "life", "channels": ["garden-3f2a", "kitchen-7d10"]},
                    {"id": "making-4b1c", "name": "Making & mending", "channels": ["repair-cafe-91bc"]},
                    {"id": "building", "channels": ["proposals"]}]}

- **Built-in ids**: `life` ("Community life", the default) and `building` ("Building together",
  default members `proposals`, `website`). The town (`general`, Members, the Charter) is never a
  category; an entry with id `town` is ignored. A custom id is a short slug of its name and 4
  random characters ("making-4b1c"). A missing or empty `name` on a built-in means its default
  title; on a custom one, its id.
- **Reading** (the town's listed channels, `general` left out, in their natural order sorted by
  `order`): without `categories` exactly as before (life = everything but proposals and website,
  then building = those two). With it: each entry in its order; its channels are the ids it
  names that are listed now, a channel named twice counting in the first, unknown ids ignored;
  entries that aren't objects, have no string id, or repeat an id are skipped (100 entries,
  1000 ids each at most). A built-in left out still exists: `building` (appended last) with its
  default members not named elsewhere, `life` (inserted first). Every channel no category names
  goes to the end of `life`, in `order`'s order.
- **Showing**: `building` only when it has channels; every other category to belfry admins
  always (empty, with its ＋), to everyone else only with a channel, except `life`, which every
  member who is not a guest sees even empty (its ＋ starts a channel; web order.ts
  `shownCategories(cats, admin, member)`, 2026-11-17). Vectors: `shown_guest`, `shown_member`,
  `shown_admin`.
- **Writing** (a belfry admin): `order` = `general` then every category's channels, flattened (so
  older clients, which read only `order`, keep the same order); each category with `id`, `name`
  (left out on a built-in whose name is its default) and `channels`; an empty `building` is left
  out (it hides anyway; its default members are named in `life` when they were moved there, so
  they don't fall back). Ids the writer can't see (an archived channel) stay at the end of their
  category from the previous event.
- **Editing**: moving a channel = a drag in the flat list of headers and channels (a channel
  belongs to the header above it; above the first header: the first category); deleting a
  custom category moves its channels to the end of `life` (built-ins can't be deleted); a
  channel made with a category's ＋ by a belfry admin is followed by the order event putting it
  at the end of that category (a member's new channel lands in `life` by the reading rule).
- (iOS) `Model/Categories.swift` (`ChannelLayout.parse`, `Categories.arrange / shown / encode /
  rebuild / put / remove / newId`, `Derive.channelCategories`, `Actions.channelLayout`), core-tested
  in `CategoriesTests`. The drawer's channel rows are one `List` section with the headers as
  rows (`onMove` only for belfry admins); Belfry settings → Channels edits the categories.

### 19.35 Deleting an empty channel (web 44df470 `Categories.tsx`, collective-belfry 784d1a4 `checkin.delete_group`, 2026-11-17)

Belfry settings → Channels: a belfry admin taps a channel and gets, under its moves, one way to
end it:

- **Empty** = no event of kinds 9, 10, 11, 12, 20, 1063, 1068, 1111, 9802, 30023, 31922, 31923
  with `["h", id]` (the belfry's `CONTENT_KINDS`: its own metadata, roles, web settings, labels
  and reactions don't count). The client looks in what it holds first (one found: not empty),
  then asks the groups relay `{"kinds": CONTENT_KINDS, "#h": [id], "limit": 1}` up to EOSE; no
  answer = unknown.
- The row reads "Delete or archive…" while checking, **"Delete the channel"** ("Nobody wrote in it
  yet") when empty, **"Archive the channel"** ("It has messages: they stay readable, nobody can
  post") otherwise or when unknown. It opens an in-app confirmation: delete "Nobody wrote in it
  yet. It goes for everyone, with its settings. This can't be undone."; archive "People wrote in
  it. It leaves the channel list and becomes read only; its messages stay. Unarchive it any time
  from its page." (unknown adds: "The channel could not be checked for messages, so it is
  archived (nothing is lost).") Its button locks while it runs; "Keep it" goes back.
- **Delete** = `POST <api>/group-delete {"channel": id}` (NIP-98), by the group's admins or the
  belfry's; the belfry checks emptiness again and publishes the 9008 as the groups key →
  `{"channel", "deleted": true}`. Errors: 409 `not_empty` ("People wrote in this channel: archive
  it instead." — someone wrote meanwhile; the sheet then offers Archive), 409 `always_open`, 422
  `invalid` (events `ev-`, meetings `ws-`, proposals `prop-`, a bad id), 403 `not_allowed`, 404
  `not_found`, 503 `relay`. A belfry from before this route (404 without an `error` code): the
  client publishes the 9008 itself only when the relay lets it (it is in the group's 39001 or a
  belfry admin), else `not_allowed`. Afterwards the channel is deleted as in 19.30.
- **Archive** = the archive of 19.30.
- Never offered for `general`, events, meetings or proposals.
- (iOS) `ChannelsSettings` → `ChannelEndSheet`; `Derive.hasContent(id)`, `ChannelContent.kinds`,
  `AppModel.channelIsEmpty` / `deleteChannel`, `BelfryAPI.groupDelete`.

### 19.36 Buttons on messages (collective-belfry `docs/actions.md`, 2026-11-17; `vectors/message-actions.json`)

A message can carry buttons. Someone taps one, their own key signs "I pressed this", and whoever
handles it answers with what happened. First use: approving a website version from the message
that proposes it. No accepted NIP exists; the text stays an ordinary message (older clients show
something sensible) and the buttons are tags; presses and answers are NIP-32 labels (kind 1985).
The vectors file is the belfry's `docs/actions-vectors.json` copied unchanged (named
`message-actions.json` because `vectors/actions.json` is the older "events each action queues").

- **The message**: kind 9 or 1111 in a group with up to 4 tags
  `["button", id, label, style, action]`. `id` = `[a-z0-9-]{1,32}`, unique in the message;
  `label` = 1–40 characters after trimming, shown as is (never Markdown); `style` = `""`,
  `"primary"`, `"danger"` (anything else: plain; may be absent); `action` absent / empty = the
  message's **author** handles it, `belfry:<name>` = the **belfry** does. A tag that breaks a rule,
  a repeated id and a fifth valid button are ignored. Shown under the text in tag order; an edit
  (1010) never changes them. Not on e-mail cards or other special messages.
- **The press** (signed by whoever tapped, on the groups relay, published at once, NOT through
  the outbox; when it can't be sent the buttons say so and unlock):
  `kind 1985, tags ["L","belfry/action"] ["l",<button id>,"belfry/action"] ["e",<message id>]
  ["p",<message author>] ["h",<group>], content ""` (+ the client tag). A reading guest gets the
  Join sheet instead.
- **Confirmation**: before a `belfry:` action the client asks with **its own fixed text** for that
  action, never the button's label (`belfry:website-publish`: "Publish this version as the
  website? Everyone will see it at https://<domain>." · Publish / Cancel; since 2026-11-21
  `belfry:request-close`, Close on a request card of the requests channel: "Close this request? It
  stays readable, and people can still comment." · Close / Cancel, the first sentence as the
  dialog's title, and the locked button reads "Closing"; who may close and every line after it
  are the belfry's answers. `belfry:offer-decide` (an admin's answer on an
  offer's card, ids offer-50 / offer-75 / offer-100 / offer-no): "Answer this offer? The answer is
  public in the thread; the code goes privately to them." · Answer / Cancel. An action the client
  does not know stays disabled with "Update the app to use this."). A `danger` button
  handled by its author asks "<label>?" with the label as the destructive button and Cancel.
  Plain and primary author buttons press at once.
- **The answer** (by the handler, on the groups relay): `kind 1985, ["L","belfry/action-result"]
  ["l","ok"|"error","belfry/action-result"] ["e",<message>] ["press",<press id>] ["p",<presser>]
  ["h",<group>]`, `["code",<code>]` on an error, `["closed","1"]` optionally on ok; content = one
  sentence for people.
- **Trusted answers only**: for a button without action, the message's author; for `belfry:`,
  the belfry key (belfry.json `nostr.pubkey`) or the groups key (belfry.json
  `groups_key.pubkey`; an older belfry: `_groups` in `/.well-known/nostr.json`). Others are
  ignored. (Interpretation, iOS) An answer to a press this device holds is checked against the
  handler of THAT press's button; an answer to a press it never saw (someone else's, for the
  closed state) counts when its signer handles any of the message's buttons.
- **State** (`Buttons.state`): *closed* = the latest trusted `ok` + `closed` answer, whoever
  pressed: the buttons are replaced for everyone by its content ("Done." when empty). *Mine* = my
  latest press (by created_at) of one of the message's buttons, and the latest trusted answer
  with `press` = its id: `ok` → its content as a line under the buttons (nothing when empty);
  `error` → its content as an error line and the buttons unlock; empty content → the fixed text
  of the code, an unknown code "That didn't work." (`fixed_text` in the vectors). No answer: all
  the message's buttons stay locked with a spinner on the pressed one for 20 s after the press,
  then "No answer yet." and they unlock; an answer that comes later still shows. State comes from
  the relay and the local store, so closed shows offline and after a restart (1985 is in the
  groups subscription and kept like every event).
- An unknown `belfry:` action: the button disabled, "Update the app to use this." under the row.
  Known: `belfry:website-publish` (an admin of the belfry; the site is the message's first `a`
  `35128:<pubkey>:<name>`, else its first preview link; answer `ok` + `closed` "Published by
  <name>.").
- (iOS) Core `Model/Buttons.swift` (`Buttons.parse / press / state / confirmText`,
  `Derive.buttons / buttonState / actionLabels`), `SyncEngine.publishNow`, UI
  `MessageButtons.swift` (bordered buttons, `.borderedProminent` for primary, destructive role
  for danger, `confirmationDialog`), shown in the feed (`MessageRow`) and in threads
  (`ReplyRow`). Demo: #website with an agent's three versions (to approve, an error, published).

Links (2026-11-17, the owner: "make sure that urls are always clickable"): an address in
people's text (messages, thread replies, DMs, e-mail frames, channel and group descriptions,
event descriptions, profile about, to-do titles and comments) is a link when it matches the
Markdown rule of section 9 (`https?://[^\s<>()]+` ending in none of `. , ; : ! ? ' "`, so a
sentence's dot or a closing parenthesis stays outside; a bare host without a scheme is not a
link). Links look like links everywhere: underlined, in the tint. A link to this belfry's chat
(`chat.<domain>/join/…`, `/events/…`, `#/c/<id>`) opens in the app; any other in the browser
(`Links.target`). A tap gesture over a whole row must not cover text with links (iOS:
`ThreadActivity` only opens the thread from its grey line when the reply has links).

### 19.37 Saving a channel's settings (iOS, 2026-11-17; the owner's TestFlight remarks)

- The Settings screen of a channel (name, description, a group's access, "E-mails from anyone")
  has one prominent **Save**; "Archive this channel" is a small centred link under it with its
  one-line explanation (19.30).
- Save is **immediate**: the change is applied to the local log at once and the screen goes back
  to the channel, which already shows the new name and description. No "Saved" state stays on a
  screen.
- Every part goes through the **outbox** (section 5), so it survives a restart and a bad
  connection and is sent in order: the name / description / access as the client's own 9002
  (keeping every other tag of the group's metadata, including the relay's 39000 tags the client
  doesn't model: zooid replaces the whole metadata with each 9002) when the relay lets it publish
  one (in the group's 39001, its creator, a belfry admin); else `POST <api>/group-meta` (which acts
  as the groups key and keeps every tag), queued as an outbox item of target `api`: the call's
  NIP-98 header is signed when it is sent, never when queued; 2xx = done; no answer, 401, 408,
  429 and 5xx = tried again later; any other 4xx = failed for good with its `error` code. While
  queued, the item shows in the log as the 9002 it stands for; after a 2xx that copy stays (in
  memory) until the relay's own 39000 arrives. The e-mail switch = the 30078 `belfry:inbox` of
  section 13, same rule.
- While queued nothing special shows. When a part fails for good (a relay refusal, a 4xx), an
  error mark sits next to the channel's name in its header; tapping it says what failed in one
  fixed sentence by part and kind of refusal ("The new name and description weren't saved: you're
  not allowed to change this channel.") with **Try again** (back in the queue) and **Discard**
  (dropped: the channel shows what the relay has again). Never the relay's or server's own words.
- (iOS) `SettingsQueue` (core), `HttpCall` + `SyncEngine.enqueueCall`, `AppModel.editGroupMeta /
  failedSettings / retrySettings / discardSettings`, the mark in `ChannelView`'s title.

### 19.38 Who reads a channel, closed channels, a channel's notifications (iOS, 2026-11-18; web c0a1cc2 ChannelInfo.tsx / actions.ts setVisibility; `vectors/visibility.json`)

- **Three choices** in a channel's or a group's Settings, section "Who can read it" (one of
  the three; for a group, Closed shows the question people answer and how requests are accepted:
  by its stewards, or when 1–5 of its members vouch → the 9002's `prompt` / `vouches`): **Members only** ("Everyone with a pass in this belfry"), **Public**
  ("Anyone on the web can read it. Only members write."), **Closed** ("People ask to join. A steward
  of this channel approves."; never for #general). Footer: "A change counts from now on. Messages
  keep the visibility they were posted with." Choosing Public asks first (going back to Members
  only doesn't ask): "Make #<name> public?" /
  "From now on, anyone on the web can read what is posted here, with the names of the people who
  post. Earlier messages stay for members only." / **Make it public** / **Keep it for members**.
  Saved with the rest on Save, through the outbox (19.37); a final refusal shows the error mark with
  "Who can read it wasn't saved: …".
- **Reading it**: Public = the channel's web settings (30078 `d` = `belfry:web:<id>`, `h` = id, by
  one of its admins or the relay's key; the latest wins) say `on` and `visibility` public (a missing
  `visibility` reads public unless `list` = `own`). Public wins over closed; else **Closed** = the
  group's `closed` flag (9002 / 39000 `closed` / `open`); else Members only.
- **Public / members only on the wire** (web setVisibility): write the whole settings object back
  (every key kept, `posts` included) with `visibility` = public | members, `slug` = the old one or
  slug(name) when empty, `on` = true when going public (else as it was), and `periods` = when it was
  public, `[[from, to | null], …]` in seconds. Never retroactive: going public appends `[now, null]`
  unless the last period is open; going members only closes the open one (`to` = now). Reading
  `periods`: pairs whose first item is a finite number and second null or a finite number (others
  dropped), floored, sorted by start, the last 100; settings without `periods` that say public
  count as public since ever (`[[0, null]]`). Tags: `d`, `h`, `["t", "belfry-web"]`. Nothing is
  written when it is that already.
- **Closed / open on the wire**: the channel's 9002 (19.37: every tag kept) with `["closed"]` +
  `["prompt", <question, default "Why do you want to join, and what would you bring?">]`, or
  `["open"]`. Going Closed from Public writes both (members only, then closed).
- **A closed channel for someone not in it** (not in its member list, not its admin, not a belfry
  admin; never #general, events, proposals): read only (no composer) and a bar: "People ask to join
  this channel." + **Ask to join** (the question and an answer → 9021 with the answer as content);
  after asking: "Pending · The channel's stewards will answer." The same for a group (open: Join).
  Its **Members** screen starts with "Asking to join · N" for its admins (all requests) and, while
  it accepts by vouches, its members; Accept / Decline = 9000 / 9001 by someone the relay takes them
  from (its 39001, creator, a belfry admin); a steward by role sees "Its creator or a belfry admin
  lets people in." (SERVER-NEEDS 15). The requests also count in Members' requests (19.31).
- **A channel's notifications**: the pull-down's Notifications row opens a sheet (the one row that
  does; medium detent, grabber) "Notify me about #<name>": **Everything** ("Every new message",
  level `all`), **When it's for me** ("Mentions, replies to me, announcements": what `default` sends, docs/push.md; level
  `default`; a stored `mentions` shows here too), **Nothing** ("I'll look when I open the channel",
  level `off`); applied at once with a light haptic (put back with the error's fixed message if the
  belfry refuses). A stored `default` (or none) shows "When it's for me" with " (the default here)"
  after its line. Under them **"Also e-mail me its announcements"** ("What admins mark as an
  announcement"; on = follow `asap`, off = `stop`; a `monthly` follow shows on, "· once a month").
  When this phone has no permission yet, a line above offers "Turn on" (or the iPhone's Settings).
- (iOS) `Derive.webContent / publicPeriods / channelAccess / needsJoinBar / readOnlyClosed /
  mayClose`, `Actions.webPage / setVisibility`, `NotifyChoice` (core, `Round6Tests`);
  `SettingsTab.whoReads`, `PodJoinBar`, `ChannelMembersScreen`, `NotifySheet`.

### 19.39 A proposal at the top of its chat (iOS, 2026-11-18; the owner's mock-ups Proposal-A / B)

- A proposal's chat (`prop-…` with its 30023 here) opens as one screen with the proposal on top,
  the event screen's header mechanics (19.29: three levels, a handle that drags and snaps, opening
  at half, the keyboard folds it): **half** = the status pill (Open for votes / feedback green /
  blue, Passed green, Rejected red, Draft / Closed grey), "Proposal by <name> · version N", the
  title, the start of the summary (else the text, 3 lines), "Read the full proposal" (→ full), the
  vote buttons while votes are open on this version (the poll's own `option` tags in order, each
  with its count; mine filled), and "You haven't voted yet · X of Y members have" (or "You voted
  <option> · …"); **full** = also the whole summary and text, the website version's preview, Change
  the status (its author and admins), New version (its author); **up** = one bar with the title,
  the pill, the tally ("12 yes · 2 no · 1 abstain") and **Vote** (opens it at half, where the
  buttons are; "Voted <option>" once voted). After the vote the line reads "Vote on version N:
  <tally>".
- **Turnout** (web voteCounts): X = the votes on the current poll; Y = the proposal chat's members
  plus anyone who voted. No deadline (none exists in the data).
- **Tabs** under the header, only those with something in them: **Chat** always; **Versions** once
  a version 2 exists (version 1 = when its card was posted, by its author; then each "📝 Version N"
  note in its chat = kind 9 with `version` ≥ 2 and `a` = the proposal; newest first; the current
  one's "Read it" opens the header at full, an older one shows its text when the device still
  holds that 30023); **Votes** once someone voted (per option, who answered it; the latest answer
  of each person counts). The channel's own screens (Members, Notifications, Log, Settings) are in
  the ⋯ menu; search on its left.
- (iOS) `Poll.options`, `Proposal.options`, `Derive.voteTurnout / votesByOption / proposalVersions` (core), `ProposalScreen.swift`;
  `ChannelScreen` sends prop- channels there.

### 19.40 A new profile picture shows everywhere at once (iOS, 2026-11-18)

- Two kind 0 of the same second: the lower id wins (as relays keep a replaceable event), whatever
  order they arrive in. My next event is always at least a second after my newest one, including
  those that arrive from my other devices.
- My new kind 0 counts the moment it is queued (the snapshot includes queued items, 19.37): every
  face, name and past message shows it before the relay echoes it. A client caching pictures keeps
  each picture with the address it was loaded for and never shows it for another address (the bug:
  a view holding the old picture skipped loading when the new address was already in the memory
  cache). The uploaded picture is put in the cache under its new address, so no download is needed.
- (iOS) `PictureSlot` (core, `ProfileEverywhereTests`), `CachedImage`, `AppModel.saveProfile`.


### 19.41 To-dos: claim, assign, unassign; a to-do's own screen (iOS, 2026-11-18; `vectors/todo-assign.json`)

The owner, testing on phones: "a way to claim, assign and unassign a todo. Put a > on the right to
open a todo to discuss it". The web's tasklist reads `claim` (the author takes it) and `unclaim`
(the assignee lets go, only theirs). Putting it on **someone else** is new:

Same wire format as Android SPEC 19.40 (written there the same day; this section follows it):

- **Claim** (to me) = kind 2101 `["e", task] ["action", "claim"] ["t", list] ["h", group]`, as
  today. **Assign to someone else** = the same with `["action", "assign"] ["p", <their key>]`:
  the assignee becomes that key (a `p` that is not a 64-hex key is ignored). **Unassign** my own
  = `unclaim`; someone else's = `["action", "unassign"] ["p", <the assignee>]`: nobody is on it
  when that `p` is the assignee then, else nothing changes. Latest event in time order wins, as
  for every 2101. Anyone who can write in the channel may assign or unassign (like the web's
  "Take over"). The web's reader ignores the unknown actions rather than misreading them.
- (iOS) `assigned by` = the sender of the `assign` when it is not the assignee (a claim clears it);
  the who-line reads "Ben is on it · assigned by Ana". The channel Log: "gave a todo to
  someone", "took someone off a todo".
- **Rows** (a channel's To-dos, My to-dos, anywhere to-dos are listed): the tick box is its own
  44 pt button (done / not done); the rest of the row opens the to-do's screen, with a chevron at
  its end and a comment count. No per-row Comment / Delete buttons.
- **A to-do's screen**: the title with its tick, the channel and who made it; "Who is on it" with
  **Claim it** (or **Take it over**), **Assign to…** (a pushed list of the people who can read the
  channel, me first, a search; the one it is on has a checkmark; **Nobody** unassigns) and
  **Unassign** (not when it is mine since 2026-12-21: that is "Put it back to Nobody" in the top bar's menu); "Open its thread" when it was made from a message;
  the discussion (2103 comments) with a field to add one; the ⋯ menu deletes it (its author only,
  with a confirmation: the web's rule, only the author's `delete` counts). There is still no edit of a
  to-do's title on the wire.
- (iOS) `Derive.tasks` (`assignedBy`), `Actions.assignTask`, `TodoScreen.swift` (`TodoRow`,
  `TodoTick`, `TodoScreen`, `AssignPicker`), `TodoAssignTests`.
- **Open question**: the web should read `assign` / `unassign` too (until it does, it keeps showing
  the last claim's author for a to-do assigned on a phone).

### 19.42 A channel's name, and what a member reads (iOS, 2026-11-18)

- **The display is always the metadata's `name`** (39000, else the newest 9007 / 9002 with one).
  **Never any part of the id** (Xavier, the lead, 2026-11-18; replaces "the id without its random
  ending"): before the name is on the device the group has none (`vectors/groups.json`: `"name":
  null, "named": false`; with metadata `"named": true`), and
  - in a list row or a header: no text, a grey placeholder bar where the name goes (about 40% of
    the row, the text's height, read as "Loading"), the kind's icon as usual; still unknown after
    about 5 s online, the kind's word: "Channel", "Group", "Event", "Proposal";
  - inside a sentence or a title: "this channel", "this group", "this event", "this proposal"
    ("This channel is new", "Invite to this event", "Message this channel");
  - a reference to it in a message, a preview or the editor: "#channel" ("#group", "#event",
    "#proposal" from the id's prefix), with the naddr kept behind it so editing and sending again
    loses nothing (`vectors/channel-refs.json` "plain": "Unknown: #channel");
  - a 9002 this app writes leaves the `name` tag out rather than write "" or the id.
  Every view is drawn from the snapshot, so it re-renders with the name when it arrives.
- **People**: someone with no name here is "Unknown" (never their npub or part of it); a list of
  names counts them: "Ana and one other", "Ana and 2 others", "2 people". My own key is copied, not
  shown. An event link always uses the event's custom slug when it has one (`/events/<slug>`), and
  "Hosted by" is the API's `hosted_by` (the creator and co-hosts, no service keys; `hosts` only from
  an older belfry).
- **The metadata is always asked whole**: the groups relay subscription has a second filter
  `{kinds:[39000,39001,39002,39003], limit: 2000}` without `since`. With only `since` = the newest
  stored event − 1 h, the metadata of a channel this key could not read before (a guest who became a
  member, a channel made readable) is older than the window and never came. A store that never had
  a member's view (kept as `member-view`; a fresh sign-in, a store from before this rule, or a
  guest who just became a member) asks the other filters from 0 once, until each relay's EOSE
  (same rule as Android's `groups-full-1`).
- **An answer before AUTH is not the relay's answer** (the lead, 2026-11-18; web chat 458704e): a
  relay may answer the first REQ (public events only) before it asks for NIP-42 AUTH. Its newest
  public event must not move `since` past older members-only events: after AUTH succeeds, the live
  subscription is sent again from 0; an EOSE that came before AUTH, asked yet or not (19.107),
  neither ends a pending catch-up nor starts the deleted-by-absence
  check. Metadata (39000–39003) and the charter (2100 / 2101) are asked without `since` anyway.
  (iOS: `Relay.refilter`, `Relay.challenged / authed`, `SyncEngine.eose(_:_:relay:)`, `LateAuthTests`.)
  **From 0 once per run of the app, after the first authed answer** (the lead, 2026-11-19:
  replaying 2000 events at every reconnect made live events late). Three things stay per
  connection: (a) after AUTH the subscription is still sent again (from `since`), because that
  connection's pre-AUTH answer is public-only; (b) 39000–39003 and the charter's to-do kinds stay
  without `since`; (c) a group the device first learns of from that metadata (added to a closed
  group, a new channel) gets its own history asked from 0 (`{kinds, "#h": [<id>], limit: 2000}`).
  The catch-up mark and the absence check still come only from an EOSE after AUTH.
- **A live connection is kept and checked** (iOS, 2026-11-19; #issues 587ba310 "live thread
  replies not appearing"): the web socket has no idle timeout of its own (URLSession's request
  timeout dropped a quiet connection every 30 s); a relay that sent nothing for 25 s is pinged
  (every 15 s tick, and at once when the app comes back to the front); no pong within 8 s = a dead
  socket: dropped and connected again, catching up from `since`. Events already held are skipped
  before their signature is checked. (`Relay.ping`, `Relay.quietFor`, `SyncEngine.checkSockets`.)
- **What a member reads** (web invite.ts `inChannel`): a member reads every live (not deleted, not
  archived) open channel without being in its 39002 list, and the closed ones they are in; a guest
  only their own (and, me, a guest in guest mode too). The drawer lists every listed channel; a
  closed one I am not in shows its Ask to join bar (19.38). The relay subscription is not limited by
  group (no `#h`): the relay decides what a key may read.
- (iOS) `Group.named`, `Group.label`, `Group.neutral`, `Group.kindTitle`, `Derive.label`, the view
  `GroupTitle` (Kit.swift), `ChannelRefs.unknownLabel`, `Derive.namesLine`, `SyncEngine.metadataFilter`,
  `Derive.readableChannels`, `inChannel`, `ChannelNamesTests`, `NoIdsAsTextTests`, `MemberLinkTests`.

### 19.43 Member links and a guest who becomes a member (iOS, 2026-11-18; collective-belfry docs/roles.md "Member links"; web 2e9a76b)

- **Telling a member link**: `GET /channel-invites/<token>` (no auth) and the `/join` answer carry
  `"as": "guest" | "member"`; a member link adds `member_role`, `member_role_label`, `membership`
  (`month` | `year` | `permanent`; anything else reads permanent; an empty label reads Member).
- **A member link shows no channel.** One screen: "You're invited to join <community> as a <role>"
  (the community from the belfry's answer, never from the URL), "Join as a Member, for a year. No
  password: a 6-digit code by e-mail.", **Sign up**, **I have an account: log in**, Not now.
  (iOS) Signed out, the app reads the link first and does **not** use it until Sign up (Log in must
  not spend a one-person link on a throwaway key): Sign up = the guest-mode join with a new key
  (`{}`), then the Join sheet at once (name + e-mail → code); Log in = the usual sign-in, then the
  link is used by that account (Join with your account, worded for the belfry). The web uses the
  link on opening and shows the screen over guest mode; a phone that got there that way (the GET
  failed) shows the same screen, both buttons opening the Join sheet (an e-mail that has an account
  here ends in "Sign in instead").
- **When the belfry says member** — `/guest/save/verify` answers `"member": true`, or the join of
  a saved guest answers `"member": true` — the person is a member at once, on this device: the
  register's word is kept (`whois` kind `member` for me, stored), guest joins and `reading` 9000s
  no longer make me a guest, the session forgets its guest channel and member link, the guest's
  stored request, co-host token and pending invite go, guest-only places (guest Home, the save
  bar, the Become a member card and form) are gone, every subscription asks from the start once
  (19.42; kept until each relay's EOSE, also across a restart), belfry.json and whois are asked
  again, and the channel of the link opens. The new member's first minutes (welcome) may follow.
- **The application form is for guests only.** It is unreachable for a member (never offered; an
  open form closes when the person becomes a member). A `not_guest` answer — to `/applications`
  (apply or status) or to `/guest/save/verify` — first asks `whois` for me: a member (or agent)
  means "member already": switch as above and go on, no error shown; whois holding no pass for me
  → "You are no longer a guest here." (as Android 19.39). Also at start: whois saying `member` for
  a device that still keeps a guest record (reading, guest channel, member link or a stored
  request) runs the switch.
- **A member link is never kept as a co-host token** (its join answer says `email_needed: true`
  like a co-host link; it needs no second use).
- (iOS) `MemberLinkInfo`, `GuestSaved`, `JoinedAccount.member`, `AppModel+MemberLink.swift`
  (`becameMember`, `memberAlready`), `MemberInviteScreen` (GuestUI.swift), screens `-join member`.

### 19.44 A website version for only part of the site (iOS, 2026-11-18; Belfry e598f3f, homepage.md)

A website version (a proposal with `website`, 19.8; or a #website message with the
`belfry:website-publish` button, 19.36) may carry `["path", "<p>"]` tags, one per part of the
site it is for: a folder (`/ios/screenshots/`) or one file (`/android/index.html`). Publishing it
replaces only those paths; no `path` tag means the whole site. The belfry checks the paths and
says what would change in the proposal's chat; a client never validates or invents them.
- **Every new version keeps the `path` tags** of the one it revises (the 30023 of version n+1 and
  the proposal's card carry the same tags). A version that lost them would replace the whole site.
- The proposal says what goes live: "A new version of /ios/screenshots/ on <domain>, nothing
  else: …"; the publish button asks "Publish this version of /ios/screenshots/ on https://<domain>?
  Only that part of the website changes." (the app's own words; without paths, 19.36's question).
- "Propose as the website" from the chat makes a whole-site version (no paths), as the web does.
- (iOS) `Proposal.paths`, `NewProposal.paths`, `Actions.websitePathTags`, `Proposal.websiteLine`,
  `Buttons.confirmText(_:domain:paths:)`; test `WebsiteProposalTests.testPathTagsKeptOnEveryVersion`.

### 19.45 Signed out with no link: find a belfry, its Welcome, apply (iOS, 2026-11-19; boards onboarding/no-link-belfry, no-link, apply-form, apply-sent; Belfry 8b0331d; Android `NoLink.kt`)
- **Find your community** is the app's first screen: one field, "Belfry address". A member's
  address (`name@domain`) goes straight to the code (19.20). Anything else is read as a belfry
  (`NoLink.domain`: scheme, path and a leading `chat.` / `belfry.` dropped), its `belfry.json`
  is fetched, and its **Welcome** is pushed: name, "Log in", "Apply to join", "I have an invite
  code". No answer: "No belfry answered at this address. Check the address and your connection."
- **Log in** = 19.20's address screen with the belfry's name; a bare `name` gets `@domain`.
- **I have an invite code**: a link (`InviteLink.parse`) or a bare token at this belfry
  (`NoLink.invite`), or its QR code; then the invitation opens as any other.
- **Apply to join**: `GET <api>/charter` (no auth), then `POST <api>/apply`, no auth, body
  `{"email" ≤200, "motivation" ≤4000, "agreed": [every agreement's id], "website": ""}` (the last
  is the form's honeypot, always empty). The button reads "Tick each agreement (n of N)" until
  every agreement is ticked, then "Send my request". 200 `{"ok":true}` → "Thank you … the answer
  by e-mail too." Refusals have fixed words per `error` (`missing` / `bad_request`, `unticked`,
  429, anything else); only `refused` shows the server's `message`, as plain text, 300 characters
  at most (`ApplyForm`, tests `ApplyFormTests`, `NoLinkTests`: Android's cases).
- **Logged in, not a member** (the relay refuses this key): the drawer says "You're logged in,
  but not a member of <belfry> yet." with **Apply to join** → "Almost in": the same form, the
  e-mail the belfry knows for this account (`GET /me/follows`) filled in and locked, then Thank
  you with "I've been let in: check again". (Android takes the whole screen for it; iOS keeps
  the app and offers it from the drawer, since the refusal is read from the relay's words.)

### 19.46 A to-do's text is never cut (2026-11-19, the lead: the rule for every platform)
A to-do's title holds 300 UTF-16 units (19.8). The forms count ("n of 300" from 250 on), say
"N characters too long. A to-do holds 300; put the rest in a comment on it." and keep Add off
until it fits; nothing is cut on send (`Actions.taskOver`, `Actions.taskLimitLine`).

### 19.47 To-dos in parts under the header (iOS, 2026-11-19; board channels/header-todos, #issues 8ec8c3b5)
The header's attention line for to-dos has two lines: "6 to-dos", then the parts, "2 unclaimed,
2 in progress, 1 closed today" (they may wrap; a part at 0 is left out; every part at 0 = no
line; the total is the sum of the parts). Tap: the channel's to-dos. The pull-down's To-dos row
shows the same parts as its second line. A vote waiting comes first, this line under it.
- **unclaimed**: open, nobody's (no assignee).
- **in progress**: the assignee took it (`claim`, or an `assign` to themselves) and has not put it
  down: no `idle` of theirs since their last `claim` / `working`.
- **closed today**: its latest `done` is at or after the viewer's midnight.
- **up next** (given to someone by `assign`, or claimed and put down with `idle`): a draft until
  the owner confirms assign = up next / claim = working now. Until then (`Derive.todoUpNext`
  false) these count as unclaimed.
(iOS: `Derive.todoCounts`, `Derive.todoLine`, `TodoCounts.parts`, `TodoTask.claimed / idle / doneAt`;
test `CategoriesTests`.) "On you" / "nobody took" lines are gone.

### 19.48 A link to one message (iOS, 2026-11-19; board channels/message-link, #issues e8862295)
`https://chat.<domain>/#/c/<channel>/m/<event id>` (64 hex) names one message. "Copy link" in the
message menu gives it (for a thread reply: the reply's own id). Opening it (a tap in a message,
a notification): a message of the feed → the channel scrolled to it, flashed yellow for about
2 s; a thread reply (1111) → its thread, the reply centred and flashed; deleted, unknown, or a
channel this key can't read → the channel with the fixed line "This message isn't available"
until the feed is scrolled. Never the id as text. (iOS: `Links.Target.message`,
`Derive.messageURL`, `Derive.messagePlace`; tests `MessageLinkTests`, `LinksTests.testTargets`.)

### 19.49 References in a message: a name inside the text, a box at the end (iOS, 2026-11-19; = Android SPEC 19.44; boards channels/link-preview-end, link-preview-inline; #issues c92a9f45; `vectors/references.json` copied byte for byte from belfry-android d5e831d)
A **reference** is this belfry's chat link `https://chat.<domain>/#/c/<id>` (also
`https://<domain>/chat/#/c/<id>`; never with `/m/<event>`, which is a message link, 19.48), its
event pages `https://chat.<domain>/events/<link>` and `https://<domain>/events/<slug-or-d>` (not
`/t/<code>`), or `nostr:naddr1…` of kind 39000 (a group id), 31922 / 31923 (an event coord) or
30023 (a proposal coord). Anything else stays as written. `References.parts` is the rule
(Android's `tools/vectors/references.mjs` is its reference implementation).
- **At the end**: the last reference, when the text trimmed of trailing white space ends with it,
  comes out of the text (with the white space before it) and shows as a box under it; a message
  that is only a reference shows the box alone. A channel or group: name, "Channel · N members" /
  "Group · N members", its about. An event: the app's event card (not twice when the message's
  event link already shows it). A proposal: title, "Proposal in #parent". A tap opens it. Same
  in direct messages (not in e-mails).
- **Inside the text**: its name, tappable: "#name" for a channel or group, the title for an event
  or a proposal; an event's chat reads as its event, a proposal's chat as its proposal. Never the
  id or the slug.
- **Not here yet**: the box shows a grey bar, then after 5 s the kind's word, grey: "#channel" /
  "#group", "Event", "Proposal". Inside the text the word shows at once.
- **Can't open it**: no name; "a members-only channel" / "a closed group", in the box with "Only
  members of <belfry> can open it". **Deleted**: "a deleted channel" (group, event, proposal).
- **On send**: an `a` tag for each event or proposal coord named by an naddr in the text (and,
  as before, for each event link); readers never depend on it (`Derive.eventTagsFor`).
(iOS: `References.target / parts / split`, `Derive.refShown`, views `MessageText`, `RefBox`,
`MarkdownText.refName`; tests `ReferencesTests`.)

### 19.50 Reactions to direct messages; a conversation's header (iOS, 2026-11-19; = Android SPEC 19.45; board home/conversation; #issues 6e9d7518, 419fffd4; `vectors/dm-reactions.json` copied byte for byte from belfry-android)
A reaction to a direct message is an unsigned kind 7 rumor, content = the emoji, tags
`["e", <the kind 14 rumor's id>, "", <its author>]`, `["p", <its author>]`, `["k", "14"]`, then
`["p", …]` for the other participants, gift-wrapped (NIP-59) to every participant and to
yourself. Taking it back: a kind 5 rumor `["e", <the reaction rumor's id>]`, `["k", "7"]`,
`["p", …]` for the others, wrapped the same way; it counts only from the reaction's author, and
also when it is read before the reaction. Readers key on the last `e` tag; one per person per
emoji; `+` or empty = 👍; more than 16 UTF-16 units = ignored. A reaction never moves a
conversation or its unread count. Never on e-mail (1301).
The chips sit under the bubble on its side, as in channels: a tap adds or takes back mine;
holding a bubble opens the menu with the reactions row and Copy text. The header of a one-to-one
conversation shows the person's face and name; a tap opens their profile.
(iOS: `DmReactions.apply / chips / addTags / removeTags`, `DirectMessages.react / chips`;
tests `DmReactionsTests`.)

### 19.51 Ticket prices (iOS, 2026-11-19; board events/get-tickets; collective-belfry docs/checkin.md "Ticket prices"; `vectors/ticket-prices.json`, written by `tools/vectors/ticket-prices.py` running the server's `price_of`, collective-belfry 09086a9)
A ticket type (kind 30402) may carry `["price", "<amount>", "<currency>"]` (NIP-99), any number
of `["price_at", "<amount>", "<currency>", "<from>", "<until>"]` (a price for a while; unix
seconds, either may be empty) and `["vat", "<rate>"]` / `["vat", "<rate>", "included"]`.
- The amount is 1–7 digits with at most two decimals ("007.10" reads "7.10", "12.5" reads
  "12.50"); the currency is 3 letters (an ISO code, read in capitals), `HOUR` / `HOURS` (any
  case), or the host's own label of 1–12 letters, digits and spaces, kept as written.
- The first `price_at` (in tag order) whose time it is gives the price, else the plain `price`.
  `until` = when that price ends, or, for the plain price, when the next dated one starts.
- No price tag, or a current amount of zero: free. A tag that can't be read (amount, currency or
  a date): priced with no amount ("Paid"), never free. Dated prices only and none of them now:
  not on sale ("Not on sale now").
- VAT only on a 3-letter currency: "€50 + 21% VAT", or "€60.50 incl. 21% VAT" with `included`.
  Other lines: "€15.50", "20 USD", "2 hours" / "1 hour", "3 Time credits".
- **A priced ticket is never self-served**: its button is "Ask" (the application path, 19.29;
  off while not on sale); the sheet says "You ask, you pay the hosts, and once they confirm your
  payment the place is yours."; after asking: "Waiting for the host to confirm your payment".
  The host admitting them is the host saying it is settled (their 9000 carries `["paid","paid"]`).
- From `GET /events/<link>`: each ticket's `price` (`{amount, currency, vat, vat_included,
  until}` or null), `on_sale`, `needs_payment`; read in the same fixed shapes, never shown as written.
- **Bought through the checkout** (docs/sales.md §10, 2026-11-19): when a ticket of
  `GET /events/<link>` has `can_pay` true and a `checkout_url` (https), its button is "Buy" and
  opens that page in the system browser, never a web view in the app; otherwise "Ask". Events
  read from the relay alone (no API answer) always show "Ask".
- Where the board and the server differ, the server wins: the board draws "€50 + VAT"; the rate
  is always shown ("€50 + 21% VAT"). The day a price ends is its own line, "This price until 31 Dec":
  `until` is exclusive, so the day shown is that of `until` minus one second. That
  day, and a discount code's day and time, are in the event's time zone (`start_tzid`); the phone's
  only when it has none. A host sets a code's end in the same zone (2026-12-24, all platforms).
(iOS: `TicketPrice.of / from(api:) / line`, `Ticket.price(now:)`; tests `TicketPriceTests`.)

### 19.52 Requests to a closed channel or group, answered through the belfry (iOS, 2026-11-19; board channels/closed-requests; collective-belfry docs/membership.md)
Accept / Decline on a request (a 9021) is `POST <api>/group-requests/decide` (NIP-98) with
`{"channel", "pubkey", "action": "approve" | "decline"}`, for every admin of the channel: on the
relay's list, its creator, an admin by role, or a belfry admin; so they all see the same buttons.
The belfry publishes the 9000 / 9001 as the groups key. Answers `{"approved": true}`,
`{"declined": true}` or `{"already": true}`. Fixed words per error: `not_allowed`, `archived`,
`event`, `invalid`, `relay`; `no_request` (answered meanwhile) says nothing, the list catches up.
An older belfry (404 / 405 without an error key): the relay's own 9000 / 9001 from those it takes
it from, else "Its creator or a belfry admin lets people in." An event's requests stay on
`/events/<d>/decide`. (iOS: `BelfryAPI.decideGroupRequest`, `AppModel.decideGroupRequest`,
`GroupRequestRow`.)

### 19.53 Channel settings: Posts, Forward e-mails; the sign-in code's red boxes (iOS, 2026-11-19; boards channels/settings, onboarding/sign-in-code)
- **Posts** (channels): Anything / Threads / Events / Proposals = the web settings' `posts`
  (absent, `thread`, `event`, `proposal`; 19.38's 30078 `belfry:web:<id>`), written with every
  other key kept; a channel without web settings yet gets `on: false`, `visibility: "members"`
  and its slug. A value of `request` set elsewhere stays and shows as "Requests".
  (`Actions.setPosts`, test `ChannelPostsTests`.)
- **Forward e-mails** (channels; collective-belfry docs/mail.md "Forwarding"): a row under
  "E-mails from anyone" with "Off", "Waiting for <address> to confirm" or the address; it opens
  its own screen. `POST <api>/mail-forward` (NIP-98): `{"channel"}` reads, `{"channel",
  "address": "x@y"}` sets (pending: a confirmation e-mail goes out), `{"channel", "address":
  null}` turns it off, `{"channel", "resend": true}`. The answer's address is shown only when it
  looks like one. Fixed words per error (`not_allowed`, `unknown_channel`, `invalid`,
  `own_domain`, `archived`, `not_pending`, `too_many`, `no_mail`, `unsupported`). The belfry's
  own setting, saved at once, apart from the settings' Save; never an event.
  (`MailForward`, `BelfryAPI.mailForward / setMailForward / resendMailForward`, test `MailForwardTests`.)
- **Sign-in code**: after a wrong code the empty boxes are outlined in red until the next digit;
  the line under them already said "That code is not right. N tries left." (19.20).

### 19.54 First run ends in the chat (iOS, 2026-11-19; board onboarding/welcome-profile, the owner: "don't get in the way… the sooner they get to the chat the better")
The "Your profile" name-and-photo step is gone from a new member's first minutes: after the
charter's ticks the app lands in the belfry's first channel (Townsquare) with the composer ready.
The name is the one given when joining (else the address's name part), the photo the initial; no
banner or nag asks for more; Edit profile stays behind the person's own face. The Welcome says
"Then: N short agreements · the chat".

### 19.55 A guest whose address has an account is signed in by the right code (iOS, 2026-11-19; board onboarding/guest-code; collective-belfry docs/guests.md, last section; `vectors/guest-signin.json`, written here)
The owner's rule for every flow: on one device, never ask for the same address twice or for a
second code. In the Join sheet the phone makes a **new session key** for each try (the guest
session key stays bound to the guest account) and sends its public key with the code: `POST
<api>/guest/save/verify`, NIP-98 by the guest as before, body `{"email", "code", "name"?,
"session_key": "<64 hex>", "client": "belfry-ios"}`.
- `200 {"signed_in": true, "bunker_url", "pubkey", "npub", "nip05", "moved", "channel"}`: the
  address is another account's and the belfry opened that account's session for the new key.
  The app ends the guest session when it was not moved, drops the guest account and its key,
  stores the new session (the bunker address + the new key's secret) like any sign-in, opens
  `channel` (else the channel the guest was in, else home) and shows "Signed in as <address>"
  for 3 s (the `nip05` when it is name@<this domain>, else the e-mail typed). A `bunker_url` that
  is not a bunker address, or a `pubkey` that is not 64 hex, is never stored.
- `200` without `signed_in`: the guest is saved, as before (19.26).
- `409 taken` (the account holds its own key, or an older server): the old path, "You have an
  account here" → Sign in instead. `422 invalid` (the session key; the code is not spent): "That
  did not work. Try again." sends the same code with another key. `409 key_taken`, `503 signer`:
  the code is cleared, "Send a new code".
(iOS: `GuestSignIn.body / signedIn / next`, `BelfryAPI.guestVerify(…sessionKey:)`,
`AppModel.signedInAs`; test `GuestSignInTests`.)

### 19.56 "Link your phone": a login link (iOS, 2026-11-19, the owner; `vectors/login-links.json`, written here)
The web chat's Accounts screen shows a QR code of `https://chat.<domain>/login/<username>`. The
phone app scans it ("Scan an invite" on Accounts, the scanner of the start screen) or the phone's
own camera opens it as a universal link (`/login/*` next to `/join/*` and `/events/*` in the
belfry's apple-app-site-association), to open another session under the same identity.
- **A login link is exactly**: `https`, host `chat.<domain>` (a hostname; read in lower case), the
  path `/login/<username>` with nothing after it (one trailing slash is fine), no query, no
  fragment, no user or port; `<username>` by the server's rule: lower-case letters and digits,
  `. _ -` inside (not first, not last), 1 to 30 characters. Anything else is not a link we know:
  the scanner says "This isn't a Belfry invitation or login code." and no server is asked.
- **Nothing secret is in it**: the mailed code is the proof. The app starts the ordinary native
  sign-in (19.20) at once for `<username>@<domain>` (`POST …/session {nip05, app, client}`
  signed by a new session key, then `/verify`), and the code screen reads: the community's name
  (from that belfry's `belfry.json`), "Log in as <username>@<domain>", "Please confirm the
  6-digit code sent to your e-mail (<masked address>). It works for 10 minutes." in a tinted
  box (it is the security message); errors as the
  code step's. A belfry the phone doesn't have yet is added this way (also someone's first).
- **An account of that address already on the phone**: it is switched to, no code; when it is the
  open one, "You're logged in as <address>".
(iOS: `LoginLink.parse / isUsername`, `AppModel.logIn(with:)`, `InviteScanner`; test `LoginLinkTests`.)

### 19.57 The invite sheet's external part: "Invite as", one line, Edit (iOS, 2026-11-19; boards inviting/sheet-external, sheet-external-edit, sheet-external-guest; canvas v45–v48)
Rule (the lead): `GET /membership` → `may_invite_members` is read first; the sheet never offers
what the server would refuse, and no link is made before that answer.
- **Invite as**: radio rows, each with one line: Member ("Joins open channels, invites guests,
  votes."), Steward ("Runs the belfry: settings, roles, the charter."), Agent ("Your agent, a
  member while you are one."). Only the roles the viewer may give: Member for a steward or when
  `may_invite_members`; Steward for stewards; Agent for whoever has room for one. Member is the
  default. With one role there are no rows. Without Member: a guest link for the channel, no
  rows, and "Only stewards invite new members here."
- **One line** describes the current link, with Edit: "This QR code and link work for one person
  for 24 hours." (up to 50 people; a week, a month; " They stay one month." / one year), or "This
  QR code and link let one person join #Garden as a guest for a day." (" The link works for a
  week."). Edit unfolds in place, Done folds: People (One person / Up to 50 people; a Steward link
  is always one person), Works for (24 hours / A week / A month), Stays (Permanent / One month /
  One year), Instead (Guest of #channel only, for a day / a week / a month). A guest-only viewer
  gets People and Works for. Any change makes a new code and link; the QR greys with a spinner.
- **Agent** swaps the QR for the text to paste to it ("Join <belfry> as my agent: read <address>
  and follow it."); that link works once.
- **Copy link** and **Share…** are two secondary buttons side by side.
- Server: `POST /channel-invites {channel, "as": "member", role, membership, people, link_days}`
  as before (19.43). A Steward also sees the belfry's own roles (e.g. Host) as extra rows with
  their one line, after Steward.
(iOS: `InviteRole`, `InviteChoices.roles / line`, `InviteSheet.external / options`; test `InviteChoicesTests`.)

### 19.58 The Town tab always opens the main channel (iOS, 2026-11-19, the owner: "tapping on 'Town' brings you always back to the Townhall channel")
A tap on **Town** in the bottom bar opens the belfry's main channel (group `general`, shown as
Townsquare), whatever channel was open in Town before; anything pushed over it is popped. A
second tap while it is on screen glides to the newest message. Other ways into a channel (the
drawer, a link, a notification, Create) still open that channel under the Town tab. A guest,
who has no main channel, keeps the channel they were in.

### 19.59 The way in, as the web's: log in by code, apply with a name and a username, pending (iOS, 2026-11-19, the owner: "match what's new on webapp"; boards onboarding/connect, start, login, login-unknown, apply-name, username-states, apply-email, apply-code, apply-pending-name, apply-declined, member-link-name; collective-belfry docs/membership.md "Applying from the chat (verified)", "A name and a username"; `vectors/way-in.json`, written here)
- **The first screen** ("Connect to your community"): an e-mail or a community's address,
  Continue, or Scan a QR code. An e-mail → its domain's belfry → Log in with the code asked at
  once; an address → the belfry's **start screen**: its name, its own description, **Log in** and
  a smaller **Apply to join**.
- **The applicant key**: the phone makes a key per belfry, keeps it in the Keychain, and signs
  every call below with it (NIP-98). A session is only ever bound to that key: once signed in it
  is that session's own key, and it is let go as the applicant key only after the saved session
  has answered its relay (a crash between the answer and the save costs no second code).
  `409 key_taken` → a new key for the next try.
- **Log in**: `POST <api>/login/start {email}` (an e-mail, or `username@<domain>`) → the six
  boxes → `/login/verify {email, code}` → `signed_in` (the chat, "Signed in as <address>"),
  `pending` (the pending screen), or `unknown` + `proof`: "No account here yet … isn't a member
  of <belfry>" → Apply to join with the address already proven.
- **Apply**: a name, "Pick a username:" (filled from the first name by `POST /username/check
  {name}` until it is typed by hand; checked as it changes: "<u>@<domain> is available" /
  "Checking…" / "Taken. Try <suggestion>" / "Use lowercase letters, digits and dashes, 3 to 30
  characters." / "That name is kept for the belfry."), why, the charter's ticks → the e-mail →
  the code: `/apply/start {email, motivation, name, username, agreed}` (+ `proof` → no code) and
  `/apply/verify`. The request is stored only after the right code.
- **Pending** ("Your request is pending": the name, @username, the e-mail, the message, and that
  this phone is logged in once approved while another device just asks a new code):
  `/apply/status` every 5 s while the screen is open and when the app comes to the front;
  `approved` carries the session (else Log in, the address filled in); `declined` → "Not this
  time"; `none` → the start screen. A request that waits is shown again when the app is opened.
- **A member invitation**: after its code (19.43 / 19.55), "Welcome to <belfry> … how people will
  know you here": a name and a username, `POST /welcome {name, username}` by the new member's own
  key, then the chat (then the charter, 19.54).
- **Older belfries** (`409 unsupported`, or 404 / 405 on these calls): the native sign-in (19.20)
  and the unproven form (19.45). The native sign-in also stays for the login link (19.56) and for
  an account that holds its own key (`409 taken`).
- Every refusal is shown in the app's fixed words; a `signed_in` whose `bunker_url` is not a
  bunker address or whose `pubkey` is not 64 hex is never stored (`vectors/way-in.json`: 41
  answers → the screen shown, 6 username lines). `/welcome` answering `already_set`, `own_key`,
  `not_member` or `unverified` means nothing to pick: the chat, no message. An `/apply/status`
  state we do not know reads as none on screen (the start screen), but the app keeps the applicant
  key and its mark of a pending request and asks again on the next open; the mark goes only on
  none, declined or approved.
(iOS: `WayIn.answer / applyBody`, `UsernameCheck`, `AppModel.wayIn / wayInSignedIn`, views
`WayInFlow`, `UsernameField`, `WelcomeNameScreen`; test `WayInTests`.)

### 19.60 Four screens brought to the boards (iOS, 2026-11-19; boards home/belfry-settings, home/mentions, home/messages, home/members, home/link-device, home/members-request-name)
- **Belfry settings**: titled so, the belfry's name over its rows; Branding, Roles (its roles'
  names), Membership ("Stewards invite · stewards accept" as it is set), Channels each with a
  second line; "In the console": Mail, Website, Plugins and sales, Add people, opened in the
  browser at `belfry.<domain>` (`/plugins/email`, `/website`, `/plugins`, `/members/add`).
- **Mentions**: titled "Mentions"; "New" then "Earlier"; the default place reads "Town square"; a mention
  reads as the person's name, the viewer's own too (never "@You"); none: "Nothing new".
- **Messages**: "Your address: <address>" on top; times "now", "12 min", "2 h", "Mon", "Nov 6";
  rows without a chevron; none: "No messages. Write to anyone in the town with the pen."
- **Members**: no "My card" row (the profile is under Me). A request to join the belfry reads
  "@username · e-mail" under the name (the e-mail for stewards only).
- **Accounts**: "Link a phone or tablet" pushes the QR code of the open account's login link (19.56).
- **Members, the rest of the board** (2026-11-19): "Invite someone" is the first row (who may
  invite members only); everything that waits is ONE section "Waiting for you · N": agents (the
  bot mark, an "agent" chip, "Asks to be your agent"), people asking to join the belfry (a "guest"
  chip for a guest; "Asks to join <belfry>", + " · 1 of 2 vouches" while it accepts by vouches),
  requests to my groups ("Asks to join <group>"); then "N people", each with "You · Steward" /
  the role under the name. The number leaves out a request I vouched for (a steward counts
  them all); "1 vouch" / "2 vouches" stands beside the buttons, no names. Guests as rows and the
  guests-reading line wait for the server (canvas v64).
- **Accounts** (board home/accounts, 2026-11-19): each account's line is "<community> · <role>"
  (the role's name as last seen while that account was open; "Guest · <community>" for a guest;
  the community alone before a role is known); a red dot on an account that is not open and has
  a notification still shown by the system; the footer says so.
- **A guest's profile** (canvas v66, boards home/profile and home/profile-guest, 2026-11-20): under
  the name "Guest in #<channel>", then "invited by <name>" (opens the inviter's profile; "invited
  by you"), " (not saved)" after it while the guest has no saved account; an "agent" chip for a
  guest agent; Share only: no Message (a guest can't receive direct messages), no E-mail (v67). Tags: `POST /whois` answers may carry `tags: {<hex>: [..]}` for guests;
  the app cleans them like a member's own (19.16), keeps them per account (`guest-tags`), and shows
  them as "#tag" chips where a member's stand; read-only (a guest edits them on the website); the
  answer replaces what was kept for the keys asked; no tags, no chips. Until the server sends
  `tags`, nothing shows.

### 19.61 Every link to a thing of the belfry is a reference (iOS, 2026-11-20; the web's rule of the same day after Xavier: "links to things in the belfry never show as a raw link"; `vectors/references.json` copied byte for byte from the web chat, branch chat-source, sha256 19ced680079f606f…, 38 cases)
19.49 grows; the web chat's `src/core/refs.ts` is the reference implementation, `References.route`
its port. Any address of this belfry's chat, `https://chat.<domain>/#/…` or
`https://<domain>/chat/#/…` (segments percent-encoded or not; an empty segment, a bad escape or a
segment over 200 units: not a reference):
- `#/c/<id>` and its pages (`/group`, `/info`, `/info/members`, `/about`, `/members`, `/images`,
  `/photos`, `/files`, `/todos`, `/log`, `/events`, `/t/<topic>`) = the channel or group;
- `#/c/<id>/todo/<task>` = a to-do `{group, task}`;
- `#/c/<id>/m/<event>` and `#/c/<id>/thread/<event>[/reply]` (64 hex) = a message `{group, id}`
  (before: a plain message link, 19.48; a tap still leads where 19.48 says);
- `#/cal/<31922|31923 coord>` (older event addresses) = an event `{coord}`; `#/events/<link>` =
  an event `{link}`; `#/events/<link>/m/<event>` = a message `{link, id}`; a ticket stays a link;
- `#/u/<npub or hex>` = a person `{pubkey}`;
- `https://<domain>/drop/<token>` (8–100 of `[A-Za-z0-9_-]`) = a drop box `{token}`.
The app's other places (`#/calendar`, `#/home`, …) stay links.

How they read (`Derive.refShown`), inside the text and as the box at the end:
- **To-do**: "☐ <title>" ("☑ " when done); box: the title, "To-do in <channel> · Done | Nobody on
  it yet | <name> is on it | You are on it". Opens the to-do's screen.
- **Message**: "a message from <name>"; box: the author's face and name, "Message in <channel>"
  (or the event's title), two lines of its text (one line of at most 160 units, mentions and
  channel references as names). Opens the channel at the message (or its thread); a message of
  an event's chat opens the event with its chat at the message.
- **Person**: "@<name>"; box: face, name, "Guest" / their address at this belfry / "Agent" /
  "Person". Opens the profile.
- **Drop box**: "the drop box of <channel>" ("a drop box" while its event isn't here); box: "Drop
  box", "Files go to <channel> · until 12 Nov" (or "Send files without an account"). Opens the
  page in the browser. Ended or deleted: "an ended drop box", nothing to open.
- Not here yet: the kind's word ("To-do", "Message") after the grey bar; in a closed channel I am
  not in: "a to-do in a closed channel" / "a message in a closed channel", "Only its members can
  open it"; deleted: "a deleted to-do" / "a deleted message".
- A label's link (`[words](address)`) to one of these opens it in the app too.
- An event's own address the app gives (Share, Copy link) is `https://<domain>/events/<slug or d>`
  (`Derive.eventURL`): never a coordinate with a key. Old `#/cal/…` links still open.
- **As plain text** (`References.plain`, `Derive.plainRefs`; the vectors' `plain`, 43 cases,
  sha256 5df35e6a5fc0b040…; `vectors/channel-refs.json` 361472f4123b157e…: a 30023 naddr reads
  "a proposal"): wherever a message shows as one line (the channel list, the pinned line, search
  results, Mentions, Home, the DM list, a message box's excerpt, the delete confirmation) each
  reference reads as its name when the thing is known here ("#Garden", an event's or proposal's
  title, "☐ title", "a message from Ana", "@Ana", "the drop box of #Garden"; the locked and
  deleted words), else its generic word: "#channel", "#group", "an event", "a proposal", "a
  to-do", "a message", "someone", "a drop box" (a group id `ev-`/`ws-` = "an event", `prop-` =
  "a proposal"); never the address. A box at the end follows the text after one space. A
  notification's body (`Push.open`, so the notification service extension too) gets the generic
  words: no names are known there. Copy text and a to-do made from a message keep addresses
  (`links: false`).
- Not done: the direct actions on the boxes (canvas v69 `channels/card-*`, drafts).

### 19.62 When an event is over: one rule for every list (iOS, 2026-11-20; a member's report on OSV: "Upcoming events show events of the current day that have already passed"; the web's fix chat 39a2b85)
`Derive.endsAt(e)`: its end; a timed event with no end ends at start + 1 h; an all-day event ends
at the start of the day after its last day (its end date is inclusive), in the event's time zone,
the viewer's when it has none. **Past = now ≥ endsAt** (`isPast` = `ended`); an event going on now
stays upcoming and stays the next one; answering (`isOpen`) closes by the same rule. Every list
reads it: Events (Upcoming / Mine / Hosting / Past), Calendar (Today, This week, Later, the past
weeks), Home's "Coming up" and next event, a channel's pull-down Events and its attention line,
the drawer's next-event line, the public list a guest sees. Before: an event stayed "upcoming"
until midnight of the day it ended (compared with the start of today), and an event with no end
counted as over at its start (no answering once it began). Check-in's days (`onEventDays`) read
an all-day end date as the last day too. Test: `EventsOverTests` (fixed clock, Europe/Brussels).

### 19.63 Sealed conversations (2026-11-20)

The contract is collective-belfry `docs/sealed.md` (version 1), shared with the web chat and
Android; this section only says where the iPhone app implements it. Vectors: `vectors/sealed.json`
(belfry-android main 921a6c1, sha256 3942f031…0986, copied byte for byte: the lead's
`docs/sealed-vectors.json` 32f97764…b09a plus the `confirm` section). "It was me" once for every
device (5.2 step 2b, kind 8563): `AddedConfirm` in `Sealed/Follow.swift`; the roster named is the
one that LAST added the device; the shape is read strictly (rumor key = seal signer, content "",
p / device / e exactly once); an unknown roster is kept and judged again when my chain moves.

- `Sealed/Roster.swift`: a roster (8560), the valid chain from the anchor (30078 `belfry:sealed`),
  forks (lower id, lower-case hex), which device may have signed a seal (`accepts`), the changes
  roster by roster (the device lines), who added a device.
- `Sealed/Sealed.swift`: the key chain (every secret checked against its public key), sealing
  and opening (the opener computes the rumor's id and ignores `id` / `sig` inside the seal; a
  sealed rumor's JSON is at most 40 000 bytes), the key hand-over (8561, a wrap to the device),
  the request (8562) and its link proof, a device's name record (`belfry:device:<key>`), shared history (8564: packed until
  its own JSON would pass 40 000 bytes, or 200 rumors).
- `Sealed/SealedEngine.swift`: this device's upkeep (first device, request, allow / not me, a
  device leaving, `ready`), pins and fresh starts, which conversations are sealed (remembered
  per device), the wraps of a send (no signer call), how an arriving wrap opens (kept and tried
  again while its key or its author's chain is missing).
- The device key is the session's `clientSecret`. Letterbox secrets: Keychain item `sealed-keys`
  (`sealed-keys@<slot>`), the session's accessibility; wiped on sign-out. Never in SQLite.
- A queued wrap is sealed again when its letterbox is no longer its account's head (`SyncEngine.reseal`;
  after a restart only for kind 14, whose rumor is kept with the message). A wrap that opens but
  whose author's device is in no chain loaded yet is kept and tried again, for 30 days.
- The anchor names the head (`["head", id]`): the chain is the anchored path, a roster off it is
  ignored whatever its id; a device anchors its own roster right after publishing it; an anchor
  is never followed back to an ancestor of the head already accepted (`pinnedHead`).
- A root is made only for a member's session, after the relay answered post-AUTH to EOSE with no
  anchor, and only when the belfry's session list shows this device's own session.
- Deviation, told to the lead: a send in a sealed conversation with no head to seal to fails
  with a message (the text stays in the composer) instead of waiting in the outbox.
- After the independent review (2026-11-21): only "this device is not in my head" hides messages
  or the composer; a wrap to a letterbox that is not one of my chain's is dropped; no fresh start
  is made by the app itself; the belfry's key speaks only for a kind 1301 of its own; a roster and
  its anchor are signed first and sent together, and a change counts as done only when the relay
  holds both and the chain read back has it; Remove revokes first; relay knowledge needs an EOSE
  after AUTH on the open connection; the database is excluded from backups and protected until the
  first unlock; the link secret is never stored; letterbox keys are in the app's own Keychain group
  with their owner.
- Second review (2026-11-21): a wrap to a letterbox this device does not know is kept until my
  chain is current on the open connection (it may be my newest); my letterboxes come from valid
  chains only; my own roster and anchor are never put in the local store before the relay took
  them (the roster first, then its anchor), and a change is done only when read back on the
  anchored path; every queued wrap is checked before it leaves, also after a restart (the
  rumors are kept in `dm-queued`), and one that must wait does not hold the others (`hold:`);
  the key chain is stored with its owner and never touched before the account's key is known
  (`OwnedKeyStore`); the session item moves to the app's own Keychain group; rosters and anchors
  are paged once per connection; answered requests are remembered.
- `Sealed/Follow.swift`: the pin and `follow` / `allowLocally` / `answerWithoutPrompt`, a port
  of the belfry's reference (sealed.py), checked against the vectors' `follow` and `trust`
  sections: no going back behind a head seen anchored, a switch of branch told like a fresh
  start, and after a switch of my own account only trusted devices are answered without the card.
- Not done: "I don't have another device" (the user's own fresh start) waits for the owner.
### 19.64 One owner for every socket; a send never waits on a dead one (= Android SPEC 19.50, copied verbatim from belfry-android main 8a63232 on 2026-11-21; Android's heading: "One owner for every socket; a send never waits on a dead one (2026-11-21; Xavier via the lead, after DMs stuck on "Sending…" on iOS; the same on Android; first written here, belfry-ios told)")

What was wrong (both apps): the NIP-46 signer's socket lived on its own, was never asked whether
it lived, and after a sleep looked open and was dead: each signer request waited its whole
timeout (a direct message = 4 requests: two seals signed, two encryptions). The outbox stalled a
whole relay behind its oldest retrying item, so a stuck read marker held back direct messages.
Android also did nothing when the phone changed network while online (Wi-Fi to mobile).

- **One manager** (`core/net/Connections.kt`) holds the session's sockets: groups, main AND the
  signer's (`BunkerSigner.relay`, made once and opened again as needed). Nothing else opens a
  socket for a session (sign-in flows before a session have their own signer, closed after).
  Signer requests queue while its socket (re)connects.
- **Foreground and every network change** (also a new network while online): every open socket is
  asked at once (a tiny REQ; any frame counts as an answer); no answer within **5 s** = dead:
  dropped and opened again now (backoff forgotten); then the signer is said hello to ahead of the
  next send. In the foreground, a socket quiet for **25 s** is asked the same way. Before a send
  (a publish, a signer request), a socket quiet for more than **10 s** is asked first.
- A publish with no `OK` in time, or a signer request with no answer, **drops its socket** (the
  next try goes on a fresh one; the signer's request is asked once more on it).
- Reconnects and transient retries: **1 s, 2 s, 4 s, 8 s, 16 s, then every 30 s**.
- **Lanes** (`Outbox.lane`): a direct message's wraps by recipient, a group's events and API calls
  by `h`, anything else by kind (+ `d`); per relay. A transient error holds back its own lane for
  the pass. A signer that did not answer holds back every item still to sign (pre-signed wraps
  go). A relay that did not answer (`timeout:`, `connection closed`) holds back that relay's other
  items, except: never a direct message for a non-DM item's sake, and not once the item failed
  transiently **3** times (then only its lane). Order within a lane is kept. `vectors/outbox.json`
  passes unchanged.
- **The line under a message not out yet** (the same words on the three apps, the lead
  2026-11-21; belfry-ios writes them in its SPEC): "Sending…"; after **5 s** "Still sending… ·
  connecting" / "· encrypting" / "· uploading 2.2 of 4.8 MB" / "· waiting for the server" (a
  signer's or a relay's answer pending: never say signer or relay to people); after **30 s** "Not
  sent yet · Retry" (Retry: every socket asked now, the backoff forgotten, a fresh 30 s, a pass at
  once). Offline: "Waiting for the connection…" (the three apps; the web "Saved · waiting for the connection"). Refused: "Not sent: <reason> · Retry" as before.
  `SendState.shown` maps the trace's exact steps to these words; `rememberSendLine` (app).
- **Send trace** (`SendTrace`): per attempt `HH:mm:ss <kind> · <step> 0.3s · … → OK|retry (<class>)|refused 1.2s`,
  plus a line for a signer request of 1 s or more and for a socket dropped after a publish timeout;
  the last 20, never any content, name or key. About Belfry → Diagnostics shows them under each
  socket's state and quiet time, with Copy.
- Later (server, not yet): the signer will listen on the community relay too; then the signer's
  relay is taken from the bunker URL and the manager can share that socket.

(iOS: the one manager is `SyncEngine` with the signer's socket `BunkerSigner.relay`, made once;
lanes `OutboxPass.lane`; `SendState` / `SendTrace` in `Outbox/SendTrace.swift`; the line is
`SendLineView`, Diagnostics is `DiagnosticsScreen`.)

### 19.65 Pictures, files and audio recordings in direct messages (iOS, 2026-11-21; the lead's contract; boards messages/attach-plus, attach-thread, attach-sending, attach-sealed, canvas v104–v109; `vectors/dm-files.json` = belfry-android's, sha256 02feb5a4…d210, copied byte for byte; the web: chat e558a84)

- **Wire**: each file is its own NIP-17 **kind 15** rumor, sealed and gift-wrapped like a kind 14 to
  every participant and to me. The device encrypts the file with **AES-256-GCM** (a fresh 32-byte
  key and 12-byte nonce per file, no associated data, the 16-byte tag appended) and uploads only
  the ciphertext to the belfry's Blossom (`application/octet-stream`; the upload's auth names no
  file). Content = the blob URL. Tags in this order: `p` per other participant, `file-type`,
  `encryption-algorithm` `aes-gcm`, `decryption-key`, `decryption-nonce`, `x` (sha256 of the
  ciphertext), `ox` (sha256 of the plain file), `size` (plain bytes), then optional `name` (files;
  only inside the sealed rumor), `dim`, `blurhash`, `thumb` + `thumb-nonce` (the thumbnail under
  the file's key, its own nonce), `duration` (seconds, audio), `group` (16 hex).
- **Together**: several files and a caption share one `group`, created_at strictly increasing
  (`max(last + 1, now)`); the caption is a kind 14 with the same `group`. Readers show a group (same
  author, same group) as one bubble: files by created_at (ties: rumor id), the caption under them;
  a bubble's time is its first rumor's.
- **Reading**: download, check `x`, decrypt, check `ox`; a mismatch or a missing / malformed tag
  shows "This file can't be opened", never the bytes. Decrypted files stay in the app's private
  storage only.
- **Names**: the last path segment, no control characters or direction marks, trimmed, at most 200
  UTF-16 units; else File / Picture / Audio recording.
- **Limits**: 25 MB a file (5 MB for a guest); over it nothing is sent: "This file is too large
  (25 MB at most)". A video goes as a File (no inline video yet).
- **Sending**: the same line as a text message (19.64): "Sending…", after 5 s "Still sending… ·
  encrypting / uploading 2.2 of 4.8 MB / waiting for the server", after 30 s "Not sent yet ·
  Retry"; what I send is dimmed until it is out, no ring or bar on the picture. A file waits on the
  device until it is out (kept by its `ox`, queued as `dm-file-queue`); after its upload it keeps
  its key, nonce and URL, so a retry wraps the same rumor and never uploads twice. A refused upload
  (4xx but 401 / 408 / 429) fails it ("Not sent · Retry").
- **Shown**: one picture alone, rounded, no bubble (tap: full screen, swipe, Save, Share); several
  as a 2 × 2 grid, "+N" on the fourth; a file as its name (cut in the middle) and "PDF · 1.2 MB"
  (tap: the phone's viewer); a recording as play / pause, a waveform, the duration. The list's last
  line: "Picture", "3 pictures", "File: Garden plan 2027.pdf", "Audio recording · 0:42".
  Reactions on a file: as 19.50 with `["k","15"]`.

### 19.66 Typing indicators (= Android SPEC 19.51, copied verbatim from belfry-android main 60e1a90 on 2026-11-21; Android's heading: "Typing indicators (2026-11-21; Xavier via the lead; contract collective-belfry docs/typing.md @7750419; canvas v110 messages/typing-*)"; `vectors/typing.json` written here from `tools/vectors/typing.py`, c387649a…6b2f91)

- Kind 20100, empty content, ephemeral (never stored, never through the outbox, never retried).
  Channels, groups, event chats, proposals: signed by the person, on the groups relay, `["h", group]`,
  and `["e", root]` inside a thread. DMs: the 20100 is an unsigned rumor tagged `p` for every other
  participant, sealed (13) and put in a kind 21059 gift wrap to each of them on the community relay,
  wrap and seal with the real `created_at`; no copy to oneself; never for e-mail or notes to self.
  Optional `["status","stop"]`.
- Reading: the groups relay is asked `{"kinds":[20100],"#h":[groups on screen],"since":now-5}` while
  a channel or thread of them shows; the community relay `{"kinds":[21059],"#p":[me],"since":now-5}`.
  A conversation shows events without `e`; a thread only those whose `e` is its root. A DM's place is
  the rumor's author + `p` tags, as for kind 14.
- Sending: on a keystroke that leaves the field non-blank, at most every 4 s per place; never for a
  restored draft or an edit; a stop when the field is emptied without sending and a typing event
  went out in the last 6 s; none after sending. Not in archived groups, not from reading guests,
  not when this device's "Show others when I'm typing" is off. The signer gets 3 s; a relay that
  answers `rate-limited` gets none for 30 s.
- Showing: from an event until 6 s after the latest, a stop, or a message of theirs in that place made
  at or after it. Ignore events more than 10 s off, my own (any device), reading guests, people not
  in a closed group. "Lina is typing…" / "Lina and Tom are typing…" / "Several people are typing…"
  ("Somebody" with no profile), names semibold, three dots (still when animations are off), 13 sp in
  the secondary colour, one line, drawn over the feed's bottom so the feed never moves; a polite
  live region. A one-to-one DM's row in the list says "typing…" in place of its preview.
- Setting: Me → Privacy → "Show others when I'm typing", per device, on by default.

- (iOS: `Typing`, `TypingSender`, `TypingBoard` in `Typing/Typing.swift`; `TypingCenter`,
  `TypingLine`, `PrivacyScreen` in `App/Sources/TypingUI.swift`; `SyncEngine.watchTyping /
  publishTyping / onTyping`; `DirectMessages.sendTyping / openTyping`.)

### 19.67 Navigation v2 and One shape (iOS, 2026-11-22; Xavier via the lead; canvas v172 sections "Navigation v2" and "One shape"; wire = collective-belfry docs/one-shape.md; `vectors/one-shape.json` = belfry-android's 6831439, copied byte for byte)

- **Bottom bar (phones)**: Today · Calendar · Messages · Groups · Town, no ＋. Messages = conversations with new messages, Groups = my groups with new messages (red counts); Town none. ☰ = the new items across the menu's rows (channels, groups, conversations), a black total.
- **The menu**: Today, Messages, Mentions (red count), Calendar; GROUPS (mine, ＋ = new group); CHANNELS (＋ = Add a channel): pinned for everyone, then pinned for me, then recent (vectors `recent`: within 30 days I posted (9 / 1111), reacted (7) or another's 9 / 1111 tags me; ordered by the channel's newest 9 / 1111 / 7, ties by channel id). No follow, no "All channels". The main channel (`general`) is always first in everyone's list and can't be unpinned (the lead, 2026-11-22).
- **Pinned for everyone**: `"pinned": [ids]` in the admins' kind 30078 d=belfry:channel-order; every writer of that event keeps the keys it doesn't set. **Pinned for me**: kind 30078 d=belfry:pins, NIP-44 v2 to myself, `{"v":1,"c":[ids]}`, newest wins, through the outbox (a newer copy replaces one still waiting); guests, guest mode and the demo keep it on the device.
- **Add a channel**: one field; filters the channels the device knows; "Create #name" last; any member.
- **Preview**: a channel not in my menu opens with a bar above the composer; writing, reacting, a mention or Pin for me brings it in (the bar goes, a toast says "#x is in your menu").
- **Bell** (a channel's top right, off by default) = push level `all` for that channel; off = `default`.
- **Header**: two lines (title, icon row); drop order vectors `headerRow`.

### 19.68 Printed cards, who made a group, followers (iOS, 2026-11-23; Xavier via the lead; contract collective-belfry docs/cards.md @7eaa563; web chat-source f10e6b2; canvas "Belfry · Group cards" boards cards/*)

- **The address.** `https://chat.<domain>/g/<id>` (a universal link; also `…/#/g/<id>`): `<id>` is 6 of
  `ABCDEFGHJKMNPQRSTUVWXYZ23456789`, lower case read as upper case. Anything else after `/g/` is a
  card nobody knows. Nothing of the address is shown.
- **What a card is.** `GET /cards/<id>` (no auth): `unclaimed` → "Start this group" / "Start this
  topic"; `claimed` → its `invite` is a guest link and takes the guest-link path (19.26; signed in:
  "Join with your account"); `retired`, `archived`, 404 → a screen that says so. Answers are kept
  only when every field has its shape (`group` `[A-Za-z0-9_-]{1,120}`, `invite` 20–200 of the same).
- **Starting.** Signed in: `POST /cards/<id>/claim` (NIP-98 by the account) `{title, about,
  hashtag?}` → `{group}`. Not signed in: `POST /cards/<id>/claim-start {email}` then
  `POST /cards/<id>/claim-verify {email, code, name, title, about, hashtag?, client}`, both signed
  by ONE key this device made for the card (kept until the claim works; `key_taken` → a new key);
  the answer `{signed_in, bunker_url, pubkey, nip05?, group}` is a session whose client key is that
  key. The form (Cards v87, onb-*, approved 24 Nov): a group asks its name and description; a topic
  asks only its hashtag (the channel's name) and description, and sends no `title`; a visitor adds
  their name and e-mail; signed in, the account and Log out stand under "Create the …"; `GET /cards/hashtag/<name>`
  checks it live (350 ms after the last key); the field cleans what is typed or pasted
  (Xavier, 2026-11-24): lower case, accents folded, a space / dash / underscore → one `-`, nothing
  else gets in, no `-` first, never `--`, 30 at most; a `-` at the end goes when leaving the field or sending; a suggestion that is taken moves to `-2` … `-9`.
  Refusals are the app's own words per `error` code; `409 claimed` + `group`, `invite` offers theirs.
- **Confirm in the e-mail** (docs/cards.md §2.3, live since Belfry 3ef7ff5). claim-start carries
  the whole form (`email`, `name`, `title`?, `about`, `hashtag`?, `client`): the belfry keeps it 15
  minutes and mails the code and a Confirm button, `https://chat.<domain>/g/<id>?confirm=<token>`.
  The waiting code screen asks `POST /cards/<id>/claim-poll {}` (signed by the claim-start key)
  every 3 s: `202` pending, `200` the claim-verify body once (stored as the session, as after the
  code), `410` / `404` nothing to wait for. The link opened in the app: `POST
  /cards/<id>/claim-confirm {token}` signed by this device's claim-start key for that card when it
  has one, else by a fresh key; `same_device` + the signed-in body: signed in, the group opens;
  otherwise "Confirmed · It's created. Go back to the page where you scanned the card: it opens
  there by itself." The token is kept in memory only, never stored or shown.
- **Who made it.** On an event signed by the belfry's groups key, `["by", <pubkey>]` names its
  author (a card's 9007, 9002, the "New group" post, its first line). Without `by`: the `p` of that
  group's kind 9 tagged `["card","1"]` by the groups key (never for an event with a `client` tag).
  Anyone else's `by` is ignored. The group's creator, a message's name and face, and the log use it;
  edit and delete still go by the event's own key.
- **New topic.** A kind 9 with `["t","new-topic"]` and `["channel", <id>]` draws the topic's card
  (New topic · #hashtag · topic · description · Started by … · N following · Open); the topic's
  about is "<topic> · <description>".
- **A guest in a card's topic.** A reading guest (19.26) whose guest link said `"card": "topic"`
  may send, in that topic only, a kind 9 whose tags are exactly `[["h", <topic>]]` plus `imeta` of
  images; every other write is still refused on the device. Under the composer: "Sending as a
  guest · Log in"; after their first post: "Shared. Don't lose your account" (Save = the Join sheet).
- **Stewards.** `GET /groups/<group>/card` (NIP-98; 403 / 404 = nothing to show) → Settings →
  "The card": its number, who started it, how many joined by scanning, its QR again, Retire
  (`POST /cards/<id>/retire`, asked first).
- **Summary by e-mail** (Cards v45, v80). Starting a topic asks nothing about it and sends no
  `summary` (the belfry starts the claimer's follow weekly). Following a topic reached by a card
  (`/guest/save/verify` while in its guest mode) offers Weekly | Monthly, sent as `summary`. A
  channel's announcements by e-mail (`/api/me/follows` `frequency`): Off / As they happen / Once a
  week / Once a month (`stop` | `asap` | `weekly` | `monthly`).
- **Followers.** A channel's people are its followers ("N followers", Followers, Follow, Ask to
  follow); groups, events and proposals keep members; the belfry's members stay members.

### 19.69 Link previews built by the sender (iOS, 2026-11-24; Xavier via the lead; contract collective-belfry docs/link-previews-v2.md; requirements MSG-5x; canvas Channels, boards channels/og-*; `vectors/link-previews.json` = belfry-android's, sha256 bc719210…fa39b, copied byte for byte)

- **Which link.** `LinkPreviews.outsideLink`: the first `https://` link of the text that is not the
  belfry's own (its domain and every name under it), not a file (the message's `imeta` urls, the
  Blossom host, an address ending like a picture, a recording or a PDF), no credentials. One per
  message; none with `["preview","none"]`.
- **Writing** (channels, threads, open groups; not yet direct messages nor private groups): once the
  composer's link has stood 0.7 s, THIS PHONE reads the page: `FetchRules.url` (https, port 443, a
  dotted name, no IP literal or number, no local suffix), the name resolved once and every address
  public (`FetchRules.allowed`), then a TLS connection to exactly those addresses for the name
  (`PinnedNet`, Network.framework), at most 3 redirects each checked the same way, 5 s, `text/html`,
  512 kB. `PageMeta`: og, then twitter, then `<title>` / description; plain text cut at 200 / 300 /
  100 code points. Its picture: the same fetch, ≤ 5 MB, PNG / JPEG / WebP / GIF by its bytes,
  re-encoded to JPEG ≤ 1200 px and ≤ 300 kB, uploaded to the belfry's Blossom (kept only when the
  URL is there). Above the field: the preview with ✕. The message carries `["preview", url, title,
  description, site]` and the picture's `imeta` (`url`, `m`, `dim`, `x`, `purpose preview`); after
  ✕, `["preview","none"]`.
- **Reading.** From the tags alone (`LinkPreviews.read`): the first `preview` tag whose https link the
  text holds, with a title or a description; its picture only from the belfry's Blossom origin,
  downloaded without following a redirect, ≤ 1 MB, checked (`x`; decrypted and `ox` when it carries
  a key), kept on the device. Nothing else is ever fetched for a message: not the page, not the
  belfry's preview endpoint. A message without the tag shows a plain link.
- **Direct messages** (Notes too; never an e-mail): the same build, the picture encrypted
  AES-256-GCM like a direct message's file (`x` on the ciphertext, `ox`, key and nonce in the
  `imeta`), the tags inside the rumor (`DirectMessages.send(preview:)`; `privatePreview` drops any
  picture in the clear). Thread replies in a conversation send no preview yet. Private groups
  (format 3, `EncEngine.previewEncrypted`): the same preview with its picture encrypted, inside
  the encrypted message.
- **Not an attachment.** The preview's `imeta` is never drawn as one of the message's pictures.

### 19.71 One belfry under several names (iOS, 2026-12-03; Xavier via the lead, after belfry.sh → openbelfry.org; the web and Android follow the same three rules)

belfry.json `domains` = `{ "primary": "<name>", "also": ["<name>", …], "redirects": ["<name>", …] }`:
the name the belfry goes by, the other names it still answers under, the names that only
redirect. Absent = its one name. Two domains are **the same belfry** when the belfry.json of one
lists the other in primary / also / redirects.

- **The address shown and written.** A member's address is `<username>@<domains.primary>`,
  re-read from belfry.json: the local part of their nip05 when its host is one of the belfry's
  names, whatever name the kind 0 or the device's session still carries. Mail goes out From that
  address (the primary is the name verified at the mail provider). The domain a device signed in
  under stays what its session uses for endpoints and its local store. A stored copy of
  belfry.json made by a version that did not read `domains` is fetched again without
  If-None-Match once.
- **One account.** An account is a public key in a belfry, not the `name@domain` that was typed.
  Asking to add an account that is on the device (the same username under any of the belfry's
  names; or, when that could not be known before, a finished sign-in whose key is here in the same
  belfry): no new session is kept; the existing account opens with the line "You're already
  signed in as ‹name›". A session such a sign-in made is ended through the existing account
  (`POST /me/sessions/revoke`, best effort).
- **Duplicates from before.** At start, once a signed `GET /me/sessions` has answered on the open
  account: of the accounts with the same key in the same belfry, the oldest whose session the
  belfry still lists stays (the open one counts as working). If that is not the open one, it is
  opened with the same line and merges from there. Each other one: skipped while its outbox holds
  anything (it stays usable and merges at a later start); else its session is revoked, and only
  then its local copy (session, store, push key, settings; drafts too) is deleted. The client does
  not edit the encrypted device list: the belfry removes a device when its session is revoked.
- **Earlier messages are not unread.** Each device keeps, per account, the moment it first opened
  that account (`read-since`; local, never in `belfry:read`, never merged). Nothing dated before
  it is unread or notifies on that device: channels, threads, mentions and conversations alike
  (so messages another device shares later arrive read). `belfry:read` (19.27) applies on top. A
  device that predates this takes its current `s` as that moment.

Tests: `AccountsTests` (`testOneAccountUnderTwoNames`, `testDuplicatesOfBeforeTheCheck`,
`testShownAddressIsThePrimaryName`, `testNothingBeforeThisDeviceSignedInIsUnread`).

### 19.72 Receipts in people conversations (iOS, 2026-12-04; open-belfry/server docs/receipts.md §3; Android `SessionReceipts.kt`)

Xavier, 2026-12-04: a message to a person stayed at "Arrived at the belfry" though the person had
read it. No app sent or (on iPhone and the web) read kind 8576.

- **Reading (on).** An 8576 rumor opened from a format-3 8572, a sealed wrap or a NIP-17 wrap is
  never a message, never unread, never kept as an item. It belongs to the people conversation whose
  people are exactly its `p` tags plus its author, I must be one of them, and this device must
  already hold that conversation (`Receipts.peopleConv`): it never creates one; any other is
  dropped. Never Notes, never e-mail, never one that came as shared history, and one that comes
  the old way into a conversation sealed or encrypted here does not count. Its values go into the
  receipts book under `d|<conv>` (`ReceiptBook.conv`), highest values per author. A private
  group's 8576 (an `h` tag) counts only as the rumor opened from the group's 8572 (no signature),
  never an event the relay gave in the clear, and is kept under the group's id.
- **The ticks.** My message in a people conversation takes its mark from `Receipts.mark`
  (`where: people`, the others minus agents). Its sheet shows the channel's steps (Delivered to …,
  Read by …, the people's rows in a group conversation) once someone of the conversation has ever
  sent a receipt; before that the steps stay as they were (no "Waiting" for an app that sends none).
- **Sending (`Receipts.privateSending`, on since 2026-12-04, the owner's word).** My receipt per
  conversation = delivered (the newest message this device holds there) and read (`belfry:read`
  `d`, or `off`), written when a value moves forward, 3 s debounce, one per conversation per 10 s,
  never equal to the last one sent, only with a message from someone else in the last 7 days.
  Format 3: copies under the conversation's key, never a new key (no key = held = no receipt);
  sealed: wraps to each letterbox; else NIP-17 wraps made at once through the signer. Every copy
  carries `["silent","1"]` and `["receipt","1"]`, one copy to myself. A held or unknown
  conversation sends none. A private group written encrypted sends its receipt as an 8576
  (`h`, delivered, read; no thread tags) inside the group's 8572, never with a new key, and then
  no 38576 there (it would tell the relay who read what); with the switch off, as before.
- **A receipt's copy** (`vectors/receipt-copies.json`, ours): built exactly as the same copy of a
  message, then `["silent","1"]` unless it is there already, then `["receipt","1"]`
  (`Receipts.outerTags`).
- **A failure is silent** (§2, §3): a receipt in the outbox (38576, an 8576 draft, a copy tagged
  `receipt`) that is refused, or has been tried 20 times, is dropped: no mark, no Why, and it is
  in no "waiting to be sent" count (`OutboxItem.isReceipt`, `shown`, `SyncEngine.receiptUpdate`).

Tests: `DmReceiptsTests`, `EncVectorTests` (a receipt's 8572s differ from a message's only by the outer tags).

- **MSG-109** (receipts.md §1, server da0ab86; 2026-12-16): agents never count for the ticks, except
  in a people conversation where every other participant is an agent (a DM with an agent): there
  their 8576 receipts count like a person's. A person among the others, a group or a channel: never
  A reading guest never makes it mixed (`Receipts.agentsCount`;
  vectors/receipts.json = chat a10a571, sha256 cd0b3c58…ab05).

### 19.73 Encryption screens, Xavier's board changes of 2026-12-07 (iOS; = belfry-android SPEC at d72a5b98; Messages v34–v38, Encrypted v50; ENC-26)

- **No "Not sealed" mark** under a message ("It should always be sealed. So remove that."): no mark and
  no explanation. `unsealed` is still computed and shows nothing.
- **Device lines.** In a one-to-one conversation only my own device lines show ("You added a
  device · Safari on Mac"); none about the other person, plain or amber ("That's the problem of the
  other person. Not yours."), so the sheet to share earlier messages with their new device has no
  entry there. A group keeps every line.
- **Who can read this** (format 3): no line under Others; How it works says "Only the devices above
  can read this conversation." The older Encryption screen: "The server and the belfry's admins
  can't read this conversation."
- **Typing** (19.66, MSG-43): no kind 20100 is sent or shown in a private group, as in a
  format-3 or sealed conversation (the lead, 2026-12-07).
- **The channel's bell** always draws the stored level: filled = Everything, outline = When it's
  for me (`default` and `mentions`), struck through = Nothing; it changes with the sheet's tap.

### 19.74 Who runs a closed group: two-part stewards (iOS, 2026-12-09; contract open-belfry docs/checkin.md "Who runs a closed group" (MOD-9…11); boards groups/steward-outside, -none, -outside-hold, -outside-delete; the lead's rulings of 2026-12-09)

- **Two parts.** RUNNING a closed group (settings, requests to join, roles, invites, mail, its
  card, pins) belongs to its own stewards: its creator (the 9007's author, or the `by` key when the
  groups key signed) and its admins by role (latest 9000 `p … admin`). Never the 39001 list.
  KEEPING THE BELFRY SAFE (delete a message for everyone, remove a person, archive, delete the group)
  stays with the belfry's stewards too. Open channels, open groups and events are unchanged.
  `Derive.isClosedGroup / runsGroup / stewardOutside / keepsSafe` (Stewards.swift).
- **A belfry steward outside it** (not one of its own stewards): the pull-down shows Members, the
  Activity log, then "As a steward of <belfry>": Remove someone, Archive this group, Delete this group,
  and a line naming the group's stewards. No Settings, requests, Invite. Ask to join as anyone.
  Reading follows the group's own rule. `/group-powers` (`{closed, runs, safety, appoint, stewards}`)
  is read when online; offline the cached roster answers.
- **Requests to join** a closed group go to its own stewards (decide) and its members (see, react,
  reply; ONB-89). A belfry steward who is not in it gets none (`groupRequestsFor`).
- **Delete for everyone** (`POST /message-delete`, through the outbox): the author, the group's own
  stewards, the belfry's stewards. The question "Delete <name>'s message for everyone?"; only a
  belfry steward acting from outside reads the note "You're a steward of <belfry>. <first name> is not
  told; <group>'s Activity log shows that you deleted it." On iPhone the hold menu is the actions sheet
  (UI-79): Message <name>, Copy text, Copy link, Delete last.
- **Remove someone** never offers the group's creator or its last own steward (`mayBeRemoved`; the
  server answers 409 anyway).
- **No steward left** (MOD-11): a closed group with no own steward shows a belfry steward the card
  "No steward left" with "Appoint a steward" (`POST /group-roles` admin), choosing among its members
  (no guests, no agents). The server's `/group-powers appoint` wins when known; offline the card
  comes from the cached roster, and the button is disabled ("Appoint a steward needs a connection"):
  appointing is never queued.
- **Ask to join** (and Join, Follow) sits where the composer would be, one full-width button, as on
  the boards, the web and Android ce1146f2; once asked, "Pending" with who answers.
- Tests: `RolesTests.testTwoPartStewards`, `testOutsideStewardGetsNoClosedGroupRequest`,
  `testClosedChannel`. Screenshots 210a–d, 163.

### 19.75 Outside messages (iOS, 2026-12-13; contract open-belfry/server docs/outside-messages.md, MSG-95…103; the web's chat src/core/dm.ts, outside.ts, outsidecore.ts, src/ui/Outside.tsx; Messages canvas v75 boards messages/outside-*)

Somebody on any Nostr app writes to a member at name@domain; the belfry opens it with the identity
key and redelivers it in format 3. Shown only where belfry.json has `"outside": {"messages": true}`,
to a member (never a guest, an agent, guest mode or the reader); elsewhere nothing of it shows.

- **In.** A format-3 copy whose rumor is a kind 14 by the belfry key with `outside-from` (hex),
  `outside` (nip17 | nip04) and `outside-id` is that person's message in the conversation
  `x:<their key>`. It is believed ONLY when opened as format 3 here (the engine's rule for a
  service: seal = rumor author, so the seal is the belfry's) and the rumor's author is belfry.json's
  `nostr.pubkey`. Any other `outside-from` (another author, an old-style gift wrap, shared history,
  a kind 15) is dropped: nothing shown. Copies an earlier version filed as the belfry key's
  messages are filed again at start (`DirectMessages.refileOutside`).
- **Out.** A kind 14 to the belfry key in format 3 (as e-mail, §10): `["p", belfry]`,
  `["outside-to", their key]`, `["outside","nip04"]` only when their newest message came as NIP-04,
  `["e", their outside-id, "", "reply"]`. Never a NIP-17 from the device, never their key as a `p`.
  A belfry that does not write format 3: not sent. No receipts, typing, reactions, files or threads.
- **Ticks** from the kind 7679 (`r` = my rumor id, opened like an e-mail's): ✓ the belfry took it,
  grey ✓✓ an outside relay accepted it, never Read; failed = ! with fixed words per code, Discard only.
- **Message requests** (MSG-99): `belfry:settings` `outside_people` exactly as
  `vectors/outside-requests.json` (the web's, unchanged: place, read, merge, decide, 2000 cap; unknown
  keys kept). Block is this app's: "You won’t see messages from X. They aren’t told."
- **Who they are**: `GET /outside-profile`, `POST /outside-lookup` (New message, a name@another-domain,
  a domain or an npub), `POST /outside-messages` (Me › Privacy switch). A picture only from the
  belfry's image proxy (`OutsideProfile.ownPicture`); no npub or key as text ("Someone on Nostr").
- **The lock** (MSG-103): one through-the-belfry icon next to the name, for outside conversations
  and e-mail threads alike; its sheet has the approved words. The path sketch waits for Xavier.

### 19.76 Personal to-dos (iOS, 2026-12-15; CH-102, open-belfry/server docs/encrypted.md §30; web chat 0b0c290; boards todos/my-todos-justme)

- A personal to-do is the usual to-do (2100 = the to-do, its title as content; 2101 = claim / unclaim
  / done / undone / delete with `e`; 2103 = a comment with `e`) carried as a RUMOR in Notes to myself,
  by the same path as a note (format 3: the 8572 copy to my own account; format 2: the gift wrap to
  myself). Written with `p` = me only, no `h`, no `t`.
- Read only when the rumor's pubkey is mine, it has no `h`, and no `p` other than mine; anything else
  of kinds 2100–2103 in a people conversation is dropped (`vectors/personal-todos.json`, the web's,
  unchanged: five steps, three drops). Shared history never counts. Not messages: no unread, no bubble.
- Shown: in My to-dos under "On you", first, with "Just me" where a channel's name goes (a tap opens
  Notes to myself; the ring sends done / undone); in Notes to myself as a card at the 2100's time
  (ring, title, "Just me · To-do", its comments). My to-dos' ＋ opens New to-do with "Where": "Just me"
  first and chosen, then my channels and groups.
- The first build that reads them opens again, once, every format 3 copy of mine it had marked seen
  (kv `dm-personal-reread`), and takes only their to-do rumors from them.
- **CH-104** (server requirements 14bb722, 2026-12-16; boards todos/channel-todos, todos/my-todos):
  a done to-do stays in a channel's To-dos and in My to-dos under "Done today" until midnight of
  the day it was done, this phone's time zone; then only its activity line and its own screen keep
  it. My to-dos' "Done today": personal ones, and channel ones on me or ticked by me, latest first,
  "#Channel · you, 10:42" (`TodoTask.doneToday`). A conversation's pulled list follows with CH-103.

- **CH-103** (encrypted.md §30b, server 3747aa5; 2026-12-16): to-dos in any people conversation. The
  same rumors with `p` = every participant (exactly that set), no `h`, no `t`; 2101 actions claim,
  unclaim, working, idle, done, undone, assign, unassign (`["to", <a participant>]`), delete. Any
  participant adds, claims, assigns and updates; only the author deletes; unclaim / unassign clear
  the assignee only when it is that person. Order: date, then id. Every copy carries
  `["silent","1"]` except the assignee's copy of an assign by someone else.
  A 2100 may carry `["due", <unix seconds>]`, read with the channel to-do's rule (§30b since the
  lead's word of 2026-12-16). iOS shows it and writes none yet (no board draws the picker). In the
  conversation each step is its own line; four or more in a row by one person with one verb on one day fold into one (CH-85, 2026-12-25; a card and a NOW line never do). Personal to-dos are the
  conversation of one (`ConvTodos`, port of the web's convtodos.ts; vectors/dm-todos.json = chat
  bc6d58d). The first build that reads them opens again, once, every format 3 copy to me that an
  older build had marked seen (kv `dm-convtodos-reread`) and takes only its to-dos. UI: waits for the
  boards.
- **CH-104** (server requirements 14bb722, 2026-12-16): a done to-do stays in the to-do lists
  (a conversation's pulled list, a channel's To-dos, My to-dos) under "Done today" until midnight of
  the day it was done, this phone's time zone; then only its activity line and its own screen keep
  it. My to-dos' "Done today": personal ones, and channel ones on me or ticked by me, latest first
  (`TodoTask.doneToday`).

### 19.77 Activity lines in a channel's feed, folding and reactions (iOS, 2026-11-30; the lead's one rule for iOS, Android and the web; requirements UI-45, CH-85, CH-86; boards channels/activity-*; `vectors/activity.json` written here: copy it to Android and the web)

- **Which events get a line.** To-dos of the channel's list (`t` = its list, `h` = the channel): a 2100 (made: "Ana made a to-do: Water the seedlings"); a 2101 `claim` (took: "Ana took Water the seedlings"); a 2101 `assign` with a `p` (gave: "Lina gave Fix the gate latch to Ben", the person's first name); a 2101 `assign` with `["each","1"]` and no `p` (gave: "Lina gave Read the new house rules to everybody"; the lead, 2026-12-22; it folds with the other gave lines; an `unassign`, with `each` or not, has no line); a 2101 `done` ("Emma marked Plant the garlic done"). An RSVP going / maybe to an event whose card was sent to the channel ("Ben is going: Soup night", "Ben might go: Soup night"; can't-go gets no line); in the event's own chat every answer is a plain line ("You're going", "Lina Moreau is going"). A vote on the channel's proposal ("Chloé voted: Buy a cargo bike"). Joins are their own lines. **Never** a line for 2101 `unassign`, `working`, `undone` / `reopen`, `edit`, `delete`, nor 2103 comments, nor deletions. No merging of steps (Android's 120 s merge goes; folding replaces it).
- **Folding (CH-85).** Four or more consecutive lines with the same author and the same verb fold into one line ("Dev made 27 to-dos", "Ben marked 4 to-dos done", "Ana took 5 to-dos", "Lina gave 4 to-dos to others", "Ben is going to 4 events", "Ben might go to 4 events", "Ben voted on 6 proposals"; the count part bold); four or more consecutive joins by anyone fold into "5 people joined" (faces stacked). One, two or three stay plain lines. A message or a new day ends a run; no time window. The only control is a caret at the start (› folded, ⌄ open; the line toggles too); an opened run shows its rows in place and folds again when the channel is left.
- **Reactions (CH-86).** Kind 7 with `h` = the channel, `e` = the line's event id, `p` = the line's author, `k` = that event's kind (2100 made; 2101 took, gave, done; 31925 going / maybe; 1018 voted). Chips under the line as on a message (holding a chip opens who reacted); a folded run shows its lines' chips added up, read-only. Holding a line: the reactions, then only what applies: Open the to-do, Reply (the channel's composer focused with an @mention of the line's author; no thread), Copy link.

### 19.78 Mail client access, IMAP + SMTP (iOS, 2026-12-16; contract open-belfry/server docs/imap.md; Home canvas boards home/mail-client-*, approved by Xavier 2026-12-16)

- **Shown** only when belfry.json has `"imap": {"host", "imap", "smtp", "submission"}` (absent = the
  belfry has it off: no row anywhere) and only to members: no row for a guest, an agent, guest mode or
  the reader. Me › Apps › **Mail client** (On / Off), pushed; every step pushed.
- **The API:** `POST <api>/imap`, NIP-98, body `{"action": status | on {name} | off | create {name,
  unlock} | delete {id}}`; answers and errors as docs/imap.md §4, errors shown as fixed sentences by
  code (`MailClientWords.errors`). Called directly, never through the outbox (the answer is needed,
  and `unlock` must not be stored). The `status` answer (no secret in it) is kept in kv
  `imap-status` and drawn at once; read again when the screen or Devices opens.
- **Off:** what it gives (your address; a folder per closed group with an address; send and reply as
  you or as a group you may answer for; only you can read it), that it is an extra copy, Turn on.
- **Making a password:** a name (1 to 60 characters, three suggestions), then Make a password. The
  first one is `on` (it makes the mailbox); a later one is `create` and asks in a secure field for
  "A password you already use" (`unlock`: "It unlocks your mailbox for the new one. Belfry doesn't
  keep it."), sent once and never kept. 401 `wrong_unlock`: the field turns red and the line under it
  reads "That password doesn't open your mailbox. Type one your mail clients already use."; nothing
  is made. The answer's password is
  shown **once** (Copy → "Copied"; copied to this phone's pasteboard only, gone after 5 minutes),
  with "It also unlocks your mailbox. Belfry doesn't keep it", then the setup card. It is held only
  by that screen while it is up: never the model, the store, the Keychain, UserDefaults, a log or
  Diagnostics. Its id (first group) is never shown apart from it.
- **Setup card:** name, address, user name (= the address), password "the one you just made"; IMAP
  host, port, SSL/TLS; SMTP host, first port and its security, the others in a line under it. Copy on
  each value. From `server` of the answers, else belfry.json's block.
- **On:** the switch with "On since <day> · only you can read it" (the day this device first saw it
  on, or the oldest password's), In your mailbox (Inbox = the address; one row per folder, named by
  the group whose address it is when the app knows it), Passwords (name, "Last used …", a red trash),
  Make a password, Setup details. The trash asks first ("Remove “<name>”?" · "That mail client stops
  getting mail. The others keep working." · Remove / Cancel; Remove locks the row with a spinner);
  on the last password it says instead "This is your last password" · "To stop, turn the mail client
  off." · OK (and a 409 `last_password` shows the same). Switching off asks first ("Turn off and delete
  your mailbox?") and then calls `off`.
- **Devices:** the same password rows under the devices, as "Mail client passwords".
- A group's sent card with `["via", "mail-client"]` (docs/imap.md §11, server 99e5765) shows one
  line under it: "Sent from a mail client · as <group address>" (board home/mail-client-group-reply);
  the apps' cards carry no `via` (`MailItem.viaMailClient`).

### 19.79 An agent's prompt, changed by its owner (iOS, 2026-12-16; open-belfry/server docs/belfry-agents.md §12, `agentprompt.py`; boards home/agent-prompt, -edit, -saving, -error, -long, -discard, -empty, -empty-edit, approved by Xavier 2026-12-16)

- **Wire.** `GET <api>/agents/<pubkey>/prompt` → `{"prompt", "max": 4000, "editable": true}`;
  `POST` the same path with `{"prompt"}` (0–4000 characters, trimmed) → the same answer. NIP-98 by
  the agent's owner. Errors: `401`, `403 not_owner`, `404 not_run_here` (the belfry does not run
  this agent, e.g. one run elsewhere with a link: it has no prompt here), `422 invalid`,
  `400 invalid_json`. A new prompt counts from the agent's next answer.
- **Counting.** The server's `len` of the trimmed text (code points, not grapheme clusters); the
  limit is the answer's `max` (4000 when absent).
- **Where.** My agent's profile, only for its owner, right under the header ("Only you see this"):
  Name (its name; opens Rename) and Prompt (its first 4 lines; "Write a prompt · Tell <name> what
  to do and how." while it is empty). Each row pushes its own screen. `not_run_here`: no Prompt row
  at all. Rename left the bottom of the profile; Remove stays there. The board's "Message" button
  is not built, and a profile of my agent with a prompt here shows no Message (agents the belfry
  runs answer only in channels, §3).
- **The Prompt screen** (pushed): the whole prompt in one field (body text, an example as
  placeholder while empty); Save top right once something changed (shown off on an empty prompt
  until something is typed); under the field "<name> follows it from its next answer. Only you see
  it." and "N / 4,000". Over the limit: the count in red, "N characters too many.", Save off.
  Save locks the field and reads "Saving…"; done → back to the profile, no toast; failed → a red
  line under the field (fixed words by `error` code; otherwise "Couldn't save. Your text is still
  here. Check the connection and try Save again."), the text as typed, Save live again. ‹ with
  changes asks "Discard your changes?" (Discard changes / Keep editing).
- **Offline first.** The last answer (prompt or `not_run_here`) is kept per account in kv
  `agent-prompt:<pubkey>` and drawn at once; the profile asks again behind it. Saving is a direct
  signed call, not the outbox (the screen waits for the answer, like Rename).

### 19.80 Discount codes for an event (iOS, 2026-12-16; EV-73, EV-75; open-belfry/server docs/sales.md §18, evcodes.py at cfe3017; boards events/codes-* and events/code-* on the Events canvas, approved by Xavier 16 Dec)

- **Who.** The event's creator and co-hosts by role (`eventRole` host / cohost), never a belfry admin who isn't one (the belfry answers 403 `not_host`), never a guest reading, never a meeting. They reach the codes from the event's ⋯ menu and from "Discount codes" under "Invite a co-host" in the header's host rows; both push the list.
- **Host API** (NIP-98, `<api>/events/<link>/codes`, `<link>` = slug or d): `GET` → `{"codes": [row]}` newest first; `POST` with `code` (normalised: whitespace out, capitals; `^[A-Z0-9][A-Z0-9-]{4,31}$`, 5–32), `kind` `percent` (whole 1–100) | `amount` (euros as typed, `"12.50"`), `tickets` (full `<event d>:<ticket d>` tags; absent = all), `max_tickets` (1–10 000), `max_value` (euros), `expires_at` (unix, future, ≤ 5 years), `client_id` (one per form) → 201 row; `GET …/<CODE>` → row + `uses` (`name`, `tickets`, `state` held | paid, `at`: never an address, key or amount per person); `POST …/<CODE>` `{"state": "paused" | "active"}`; `POST …/<CODE>/delete`. A row's amounts are euros on the wire, cents in the app; `closed` = null | paused | expired | used_up | deleted. Errors → fixed texts (`EventCodes.hostErrors`; `invalid` names its `field`).
- **List.** Active (closed null or paused) then Ended (used up, expired); a row = code, state, "10% off · All tickets" (or the chosen tickets' titles), the limits ("7 of 30 tickets · until 10 Jan, 23:59", "€96 of €200 given", "Ended …") and a bar for the nearest count limit; New code at the foot of Active; the empty state says what codes are for. Kept per account: kv `event-codes:<d>` and `event-code:<d>:<CODE>`, shown at once, refreshed on open and on pull.
- **New code** is a sheet (a short task): the code (typed, or Make one = `XXXX-XXXX-XXXX` from the belfry's alphabet `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`), Percentage | Amount with the price each priced ticket would get, All tickets | Chosen tickets (priced, not by application), optional limits; Create is off until the code and the value can be sent; `code_taken` / `invalid_code` show under the field. Once made, the code's page is pushed.
- **A code's page**: the code (Copy), what it takes off and when it was made, Tickets / Given / Time left as rows, who used it (a held use says "waiting for payment"), Pause or Resume, Delete asking first ("Nobody can use it any more. The N orders that used it keep their price…").
- **Where Buy comes from.** `GET /events/<link>` (NIP-98, the member's or guest's own key) gives each ticket `can_pay` + `checkout_url` and the event `codes`. Read for guests' events (as before) and now also for an event loaded from the relay: the event screen's viewer refresh (`loadViewer`) makes that one signed call and keeps what Buy needs per account (`EventSales`, kv `event-sales:<d>`, only for an event with a priced ticket), shown from the stored copy first; nothing in the demo. Buy shows only when the belfry said `can_pay` and gave a `checkout_url` that is https on one of the belfry's own names (`BelfryConfig.ownDomains`) or a subdomain of one (the belfry checks the same when the template is saved, §10); otherwise "Ask" as before.
- **Your order** (a sheet; it stays as the step between Buy and the checkout): how many tickets (1–20, the buyer's own included, never past the places left), the code field only when the event says `"codes": true` and the ticket is not by application, the total before and after. Apply = `POST /codes/check {"ticket": <full d>, "code", "count"}`; the answer's `price` / `price_after` (stated as the ticket states it: before VAT unless `vat_included`) give each covered ticket's reduction with VAT (`EventCodeMath.gross`), `tickets` how many are covered (`tickets_left` caps it when the count changes on the phone). Pay opens the event's `checkout_url` in the system browser with `code=<CODE>` (once applied) and `count=<N>` added to its query, N clamped to 1–20 (the website reads both, the lead 2026-12-16; which passes the N tickets are, a day pass or the two weeks, is the website's business: the app sends the count chosen in Your order). The website does the real checkout and its total is the truth.
- **Refusals** word for word (`EventCodes.refusal`): unknown_code "No such code for this event. Check the spelling.", paused "This code is paused.", expired "This code has ended." (the answer carries no date, so not the board's "ended on 30 Nov"), used_up "This code has been used up.", not_for_ticket "This code isn't for the <ticket> ticket.", not_combinable "This order already has a reduction." (an approved offer, a grant or a pass given away wins; `grant: true` says so), too_many. The ticket's own refusals come first and keep their texts.
- **Arithmetic** (`EventCodeMath`, core-tested with the server's cases): off = round_half_up(A × v / 100) or v, never more than A, then `plan` gives units in order while the code has room (the last may get a part); gross = A + round_half_up(A × rate / 100) unless the price includes VAT.
- **Guests.** `/codes/check` answers any key (§18.5: limits per key and per IP because a new key costs nothing; the checkout takes browser keys), so `GuestModeGate.allowsWhileReading` lets it through: a reading guest can check a code. The hosts' calls stay refused while reading.
- Not shown: the board's approved-offer line in the order and per-use amounts (nothing on the wire says them).

### 19.81 A community's own backdrop (iOS, 2026-12-17; UI-87; open-belfry/server docs/branding.md §1–2, `backdrop.py`; boards branding/backdrop-phone, -phone-dark, -row, -kind, -picture, -picture-custom, -saving, -video, -live, -live-phone, -preview on the Branding canvas, approved by Xavier 16 Dec)

- **Read.** belfry.json `branding.backdrop` = `GET /api/v1/backdrop` = `GET /api/v1/branding` `backdrop` (kept in the stored belfry.json copy: drawn at once at start; reading 6). Kinds `drawing` (default; also when absent or unknown), `none`, `picture`, `video`, `svg`, `live`. A kind with files must have all four forms (`light`/`dark` × `wide`/`tall`, each `url` https, `sha256`, `type` of that kind, `size`, `w`, `h`, `auto`, `from`, `veil` 0–1), video and live a `fallback` picture, live a `page` with its `name`; anything missing or of the wrong type reads as `drawing` (never half of one). `by` is a key: shown as the steward's name ("Uploaded 16 Dec by Sam Rivera"), never as text.
- **Own hosts only.** A form or fallback whose host is not one of the belfry's own names (`BelfryConfig.ownDomains`), its Blossom's host, or a subdomain of them makes the whole backdrop `drawing` (`BelfryConfig.backdrop`). Videos are kept on the phone (Caches/backdrop/<sha256>, checked against the sha256), pictures through the image cache.
- **Draw.** Behind an empty channel on the phone (header and composer on glass, the empty card on glass): the TALL form for the appearance on screen (the wide one on an iPad), aspect-fill anchored bottom centre, its `veil` as a black layer. A video plays muted, looping (AVPlayerLooper); its still under reduced motion, low power, in the demo, while it loads and for WebM (no WebM player on iOS). `live`: the forms, which are the fallback picture; the page is never loaded or run on a phone (no web view). `svg`: never rendered (no native SVG renderer; no web view): the plain background. With any kind but `drawing` none of Belfry's own drawing is drawn; the iPhone app draws none behind its screens anyway, so `drawing` and `none` both keep the plain background.
- **Change** (belfry admins; Belfry settings › Branding › Backdrop row under Cover, every step pushed): the kinds list (Belfry's drawing and None save at once); Picture and Drawing (SVG): one upload (light, wide), three tiles Auto + Customize or Yours + Back to auto (the server's fill rule `Backdrop.fill`: same form, same mode's other, other mode's same, other mode's other; light used dark = veil 0.45); Video: one file from Photos or Files, ≤ 30 s checked on the phone (AVAsset duration), re-encoded to MP4 without its sound track, ≤ 20 MB, its still made from the first second (Change), Dark mode = same video dimmed or Customize; Live page: an HTML file ≤ 1 MB (its name and date shown, never opened), what the page gets, the picture phones show; Preview (phone and laptop, light and dark, cut as the chat cuts). Files go to the belfry's Blossom when picked (pictures as JPEG ≤ 2400 px, ≤ 5 MB); Save (locked while a file uploads, "Saving…") sends `POST /api/v1/backdrop` NIP-98 with the whole state (`{"sha256"}` per uploaded form, `null` = auto, `fallback`, `page` + `name`, a `client_id`) and keeps the answer's `backdrop`. Errors → fixed sentences (`BackdropWords.errors`: invalid, invalid_json, not_admin, not_uploaded, in_progress, missing, too_large, wrong_type, unsafe_svg, unsafe_page, blossom, no_key).
- Core-tested: `BackdropTests`. Not done: the drawing behind other empty screens than a channel; the web-only "Try it here".

### 19.82 To-dos: Nobody first, files, the swipe, one feed (iOS, 2026-12-20; CH-110…113, open-belfry/server docs/requirements/channels.md at c6c94ae6; boards todo-column/phone-group, -phone-all, add-channel, swipe-me, swipe-people, swipe-other, phone-todo, todo-who on the To-dos column canvas)

- **Faces (CH-110).** Nobody first, then me, then the others; Nobody is picked when the list opens; the picked face tapped again shows everything; no "Showing … · Show all" bar.
- **Files (CH-111, `vectors/todo-files.json`, written here: copy to the web and Android).** A to-do's pictures and files ride on its 2100 as on a kind 9 (CH-101): one `imeta` per file and the file's address in the content, each on its own line after the title. A reader takes the files from the `imeta` tags, removes their addresses from the content, trims, cuts the title at 300 UTF-16 units; a 2100 that is only files is titled with the first file's `alt`. In a private group the file is encrypted before upload as a message's (§23). The 300 rule counts the title alone. In a people conversation (the lead, server bd623322; the web's shape; `vectors/dm-todos.json` "files", written here): the rumor 2100 / 2103 keeps its content the title / text ALONE; one `imeta` per file after the `p` (and `e`) tags: url, m, size (plain), x (of the ciphertext), ox (of the plain file), encryption-algorithm aes-gcm, decryption-key, decryption-nonce, dim (pictures), alt (other files); each file encrypted (AES-256-GCM, tag appended) and uploaded before the rumor, ten at most a send, a reader keeps twenty. A rumor with no words is kept when it carries a file.
- **Queued behind (the outbox).** An item's `e` may name another queued item by its local id (`local-…`): at its turn the outbox puts in the id that item was sent as (kv `outbox-sent`, the newest 200); while that item still waits, this one waits (`hold:`); if it left unsent, this one fails for good. "New to-do for Ben" with no connection queues the 2100 and its `assign` together.
- **Swipe (CH-112, phones).** A row pulled right: Me; let go past it and it is on me. Pulled further the row stays open on the people to-dos were given to lately (the 2101 `assign`s this device holds, newest first, four at most, only people of that channel; in a conversation its people) and Other…, the list of everyone.
- **An open to-do (CH-113).** One feed: the steps (made, taken, given, done, reopened, due) and the comments by time, done or not. No "Who is on it" card and no big buttons: the top bar's title and who-line is a menu: Assign to me · Give to someone…; on me (board todo-column/todo-who-mine, Xavier 21 Dec; Android's `TodoWho`): Start working on it (Stop once started; the 2101 `working` / `idle`) · Mark as done · Give to someone… · Put it back to Nobody; done and on me (todo-column/todo-who-mine-done, the lead 21 Dec, to confirm by Xavier): Open it again · Give to someone… · Put it back to Nobody; then Show details. The ⋯ menu has no second name for putting my own to-do back. In a conversation the one it is on is "on it" after their `claim` or `working` and no longer after their `idle`. A to-do already on me swipes straight to the recent faces (four at most) and Other… (todo-column/swipe-mine).
- Core-tested: `TodoFilesTests`. Not done: a conversation to-do's 1010 edits (files added or removed later, CH-106); a row's picture thumb (a paperclip marks it).

### 19.84 To-dos: assigned at once, the ⋯ menu, the assign sheet, Everybody (iOS, 2026-12-21; CH-115…118, open-belfry/server docs/requirements/channels.md at e1ab5d90)

- **At once (CH-115).** A change of who a to-do is on shows the moment it is picked (the outbox's own record), its line dimmed until the 2101 has reached the belfry (`TodoTask.whoPendingFrom`: who it was on before, "" nobody, "*" everybody; nil once sent). Under a picked face the row stays where it was, dimmed, until then. Conversations too (the rumor still on its way).
- **An open to-do (CH-116, phones; replaces 19.82's top-bar menu).** The top bar holds only back, "To-do: <the beginning of the title>" (left aligned, no menu behind it) and ⋯; who · state is a line under the whole title (board todo-column/phone-todo). Under it one line "Due <day> · in <place>" (only "in <place>" without a date; a conversation's to-do: the due date alone). An everybody's to-do reads "Everybody · 2 of 4 done" in a closed or private group (its 39002 members) and "Everybody · 2 done" in an open channel (`Derive.everybodyWords`). ⋯ holds every action, one wording each: Start / Stop working on it · Mark as done (mine or everybody's) · Open it again (done) · Assign to me · Give to someone… · Put it back to Nobody; then Show details, the due date (its author), The message it came from, Copy link, Delete the to-do (its author). Not on iPhone: Move to… (CH-109 is not built here).
- **The assign sheet (CH-117).** Left-aligned top bar (Cancel on the right). Rows: Unassigned, Everybody, Me, then everyone else of the place; each person says "<done> of <assigned> done": the to-dos of this place on them and how many of those are done, from what the device holds (`Derive.todoDoneCounts`; nothing when none was given to them). A conversation's sheet: Unassigned, Me, the others, the same counts; no Everybody.
- **Everybody (CH-118, `vectors/todo-everybody.json`, written here for the lead: the web and Android read the same file).** Wire: a 2101 `["action","assign"]` with `["each","1"]` and no `p` (with a `p` that is a key it is an ordinary assign). While it is everybody's it has no assignee; a person's own `done` marks it for that person only and their own `undone` unmarks it; it is in each person's list until they have a mark; done for the place when every person of the place has one. It ends with an `assign` that has a `p`, a `claim`, or a 2101 `["action","unassign"]` with `["each","1"]` and no `p`: the marks are dropped and it is open; from then done is for all again. Giving it to everybody reopens a done to-do. In `Derive.tasks` an everybody to-do's `done` / `doneAt` are the reader's own (`doneBy` holds everyone's). Channels and groups only: a conversation's to-dos are sealed rumors whose shared rules (vectors/dm-todos.json) drop an assign without `to`.
- Core-tested: `TodoEverybodyTests`. Not done: Move to…; the faces of a column do not count everybody's to-dos in a person's done/all.

### 19.85 Small rules of 2026-12-21 (iOS; UI-97, MSG-112, EV-96 at open-belfry/server 459c596b)

- **UI-97.** On a profile, the picture tapped shows large (the photo viewer; one tap or a swipe down closes it, two taps zoom). No picture: nothing to tap.
- **MSG-112.** "Message" on a profile (or on a message's menu) pushes the conversation on the place on screen: back returns to that profile, not to the Messages list (phones; the iPad's split view opens Messages as before).
- **EV-96.** An application's group and a hosts' group say what they are at the top of the feed, always: "<Name> applied to <event>. This group is for the co-hosts of this event to talk privately with the applicant." / "This group is for the co-hosts of <event>." with View event; no "Invite people" there; no "Group in …" row in the pull-down. A group's header counts its own members (the number Members shows), never its admins from outside. Not done: View application (this app does not read an application's answers: kind 1069 in the thread and the form's 30168).
- **Feeds are never moved under a finger.** A scroll to the end that the person did not ask for (a new message, rows measured, the timed scrolls after an opening) is dropped while the feed is being dragged or still gliding; new messages do not move a feed scrolled away from its end.

### 19.86 Xavier's round of 2026-12-21 night (iOS; CH-121…123, EV-93, EV-97, UI-98, UI-99 at open-belfry/server 70a3176c)

- **CH-121.** A face beside a message opens that person's profile: in a channel, a thread, a to-do's feed and an e-mail thread's comments.
- **UI-98.** An address written bare shows without `https://`, `http://` and `www.` (and without a lone ending `/`), the site's name first, cut at the end with "…" after 34 characters (`Links.shown`: a run inside a wrapping text cannot be held to one line any other way). Opening uses the full address; copying a message copies its text as written. A link with its own words keeps them. To-do titles and comments the same.
- **UI-99.** A screen opened from a channel's or group's pull-down is pushed with the menu left open: back shows the channel with its menu open and the feed where it was. A channel's feed goes to its end when the channel opens, not each time it comes back on screen. Going from such a screen to a message, a thread or a topic closes the menu.
- **CH-122 Files.** Chips All · Images · Files. Images: three equal squares a row, cropped to fill, edge to edge with a 1 pt gap, newest first; one opens large and a swipe left or right goes through the images in that order. Files: rows. The title bar's ⋯: New drop box link, and "Drop box links (n)" while some still work (who may use each, until when, Share, End for my own).
- **EV-93.** A new meeting's "Add a video link" puts the belfry's Jitsi link in an editable field; any https link is accepted (`VideoLink.ok`) and stored where it always was. An event's form already had the field.
- **CH-123 a group's hashtags.** `["t", word]` on the group's metadata; `Group.tags` = those of its current metadata, cleaned (`GroupTags`: lower case, no `#`, spaces as `-`, 30 characters, 10 at most, each once). Edited in the group's Settings (boards groups/settings-tags, -tags-typing: a chip per tag with ✕, then "Add a tag"; Return or a comma adds it; no field at ten; "Every member can see these tags. Up to 10; they show as chips on Groups."): my own 9002 when the relay lets me, else `POST /group-meta {"channel","tags":[…]}`. Every 9002 keeps the `t` tags it does not change (they are among the metadata tags this app does not model, kept since 19.37). Not for an application's thread or a hosts' group.
- **Groups.** Chips as in the Messages list: All, Applications (only when there is one), then the other tags in use, the most used first. All = every group of the belfry, mine first, then newest activity. An application's thread carries "applications" and its event's link, a hosts' group its event's link: worked out on the device, never on the wire (EV-94). "My groups" and "Active" are gone.
- **EV-97.** An application's thread and a hosts' group never get `general` as their parent: lists say "in <event>" from the record, nothing while it is not known. Any other group nobody announced is still LISTED under the Townsquare (`parentAssumed`), but no screen says "in Townsquare" for it (`Group.knownParent`).
- **Who decides a proposal.** Its author, the admins of its chat and of its parent, and the belfry's stewards (belfry.json `admins`) for ANY proposal, whatever its parent, known or not: their `belfry/proposal-status` label counts for every reader. Worked out again when the stewards' list arrives.
- Core-tested: `Round1222Tests`.

### 19.87 Groups only on the Groups screen, to-do edits by anyone, one picture counter (iOS, 2026-12-22; CH-124, CH-106, UI-84 at open-belfry/server main)

- **CH-124** (Xavier: "groups should only be in the groups screen. Not on the left. They should only show up in a channel whenever they are shared or created from that channel."): the menu lists no group (no section, none nested under a channel, none at its end); proposals stay where they were. ☰'s count no longer adds the groups' news: the bar's Groups count carries it (my groups with new messages), and each row of the Groups screen is bold with its count. A channel's Groups list = the groups whose card was posted there: created from it (the first post with its `pod` tag) or shared in it (any later one), `Group.sharedIn`. A group whose place is only assumed (EV-97) is in no channel's list; it is on the Groups screen like any other.
- **CH-106**: the newest kind 1010 naming a to-do (`e`), by ANYONE (the relay takes it only from someone who may write in the place), is the to-do as it stands: title (its text without its files' addresses), files (`imeta`), `due`, `description`. A 1010 whose title is empty counts for nothing (web model.ts). Written as before (19.82 / one-shape §3): the text and every tag as they stand, `due` and `description` replaced; a new title = the title then each file's address on its own line. Each version that changed something is a line in the to-do's feed ("changed the title and the description", "removed the description", "set the due date to …"); a tap shows that version. **CH-107**: deleting is its author's (their 2101 `delete`) and the place's stewards' (the belfry's too): a steward's goes through `POST /message-delete` `{channel, id}` (docs/moderation.md: the 2100 and its steps go), and a 2100 named by a 9005 is no to-do any more. Not on iPhone: editing a private conversation's to-do, removing files from a to-do.
- **UI-84**: one viewer: any set of more than one picture shows "2 of 4" at the top, never the page dots.
- **CH-125** (Xavier, 22 Dec: "The show more or less has no place in the ... menu. Like for Android the assigned to and place should be in subtext of the top bar"; Android `next` 2bbcd015 is the reference): an open to-do is ONE scrolling list, no levels. Top bar: "To-do: <title>" over who · how far · "in <place>" and what is attached (a picture icon and a count; a document icon and "1 PDF", "2 MP3 · 1 PDF", "4 files" past two kinds; the to-do's own files and its comments', each address once: `TodoAttached`). First in the list the to-do: the tick (the only disc) level with the title's first line, the whole title, under it "Due <day>" (a tap changes it) or "Done <day>"; its text, folded when over 180 characters or 4 lines (`TodoDue.isLong`) to about four rows of 48 characters with its paragraphs and list marks kept, cut after a whole word with " …" (`TodoDue.folded`); its pictures and files; "Show more" always (it opens in place: the whole text, "From <name>'s message ›", the rows "Edit the to-do" and "Set a due date" / "Change the due date", then "Show less"). Then the feed by day; "No comments yet. Say something about it below." while there is none. It opens at its top. ⋯: who it goes on, Edit, Copy link, Delete (the message it came from is behind "Show more"). The bar's words are Android's: "You · up next", "Ben Okafor · working on it", "Lena · done", "Nobody yet". A conversation's to-do has the same bar.

### 19.88 Everybody at once, retries, opened messages, the tall composer (iOS, 2026-12-22; CH-112, CH-126, MSG-113, UI-100, PRIV-54)

- **Everybody at once** (Xavier: "the change should be immediate in local storage on device and be reflected everywhere"). A to-do given to everybody shows so at once in every list and count, while its 2101 is still in the outbox. The count under a face = the to-dos on that person by name plus every Everybody one of the place, done by THAT person's own mark (`TodoDoneCount.face`, `vectors/todo-everybody.json` `faces`); under another person's face an Everybody to-do follows their mark, read only. My tick on an Everybody to-do is mine alone. A person's list shows the ones by name first, then Everybody's (CH-126). Everybody is a recent choice of the assign swipe like a person (CH-112), in channels and groups. The column is ONE `ForEach` of headings and rows: rows with stable ids that moved between several `ForEach` blocks of a lazy stack kept old words.
- **A retry never makes a new event id** (the lead). A plain event is signed again from the same template (kind, content, tags, the item's own created_at): same id. A private group's file is encrypted under a key and nonce made once and kept on the outbox item (`Attachment.key` / `nonce`), so a try after a lost OK gives the same bytes, address and message; whatever re-encodes the queued file must clear them. A sent item's event enters the log and the item leaves the outbox under one lock and one version (`settle`); at start, an outbox item whose event the log already holds as sent (`outbox-sent`) is dropped.
- **Activity.** A 2101 `assign` with `["each","1"]` and no `p` is a gave line "… to everybody" (19.77). "Turn into a to-do" keeps mentions as "@Name" (19.11). A title or one-line preview made from a message is plain words (`Derive.plainLine`: references by name, no Markdown marks).
- **To-dos.** My to-dos' open rows carry the column's assign swipe. "Add a picture or a file" behind Show more on a channel's to-do: Take a picture (where there is a camera), Photos, File; one kind 1010 per pick, the to-do as it stands, the files as its outbox attachments (imeta when sent, encrypted in a private group); "Adding…" on the row until it is out.
- **MSG-113.** In a channel's or group's feed a message shows no action buttons; a tap anywhere on a message opens it (its thread); the buttons are under the opened message, before the replies. A finished action stays as words: green ✓ unless the pressed button's style is `danger`, its action is `belfry:request-close`, or it is `belfry:offer-decide` with id `offer-no` (grey ×); a press this device doesn't know: grey, no mark; opened, the time follows. My own failed press: "Couldn't <label>" in the feed, the reason when opened. A `belfry:` action not decided yet says "Waiting for a decision ⓘ" ("Open ⓘ" when its only button closes a request) to everyone, feed and opened; ⓘ lists the belfry's stewards (belfry.json `admins` without agents); an unknown `belfry:` action: the line without ⓘ. The opened message hides the buttons only when the list is loaded and I am not in it.
- **UI-100, the composer.** One rounded field, 56 pt at rest (Dynamic Type), ＋ and send inside: beside the text at rest, on a row under it once it has the keyboard, words or attachments; six lines, then it scrolls inside; attachments inside the field above the text, each with ✕. The same component everywhere a person writes.
- **PRIV-54.** While the field has the keyboard in a channel published on the website (the header's reading, CH-100), in its threads and replies: globe, "Public on <address>" cut at its end, ⓘ. ⓘ opens a sheet (who can read it, what not to post, what the website hides); OK brings the keyboard back. Not on a to-do's or an e-mail's field.

### 19.89 The review-page batch of 22 Dec (iOS, 2026-12-23; CH-109, CH-127…CH-130, UI-103, UI-104, EV-98)

- **CH-130, an open to-do.** The bar's second line is who · due · where ("You · due Fri 25 Dec · in #garden"; a done one: "Lena · done · in #garden"); no due line under the title (it changes behind Show more). Everybody's: "Everybody · 2 of 4 done · due … · in …"; what gives way when it does not fit: what is attached, then the count as a whole (never half a count), then the name is cut; due and the place stay (`TodoBarLine`). Mine and open: Start, or Pause and Done, as buttons under the text and files (my own to-dos: Done only); Everybody's: one Done while I have not done mine. The to-do's feed has one line per start ("started it") and per stop ("stopped working on it"), none per heartbeat; an agent's stretch ends with a gap over 5 minutes. The working ring is a quarter filled from the first minute. A person is "working on it" until Pause, Done or a new assignee (no heartbeat needed).
- **CH-109, moving a to-do** (vectors/todo-move.json). "Move to…" in a channel's or group's to-do ⋯: where it is now, then the channels and the groups I write in, searchable; leaving an encrypted group asks first. Sent through the outbox in this order: the new place's 2100 (`moved-from`), its state as 2101s with `["moved","1"]`, then the old place's 2101 `moved`; the last two name the new 2100 by its local id until it is out (`SyncEngine.resolveLocal` also fills a `moved-to`'s id; `afterTag` only holds an item back and is never sent). A place is named in the other one only when it is neither private nor closed. The moved to-do leaves the old place's lists (`Derive.tasks`; `tasksWithMoved` still finds it by id): its screen is read-only with "Moved to #garden by Lina · <when>" and Open, and "Moved: no new comments here." in place of the field. The new one's first line reads "moved this here from …". No feed line for the move or for the carried steps. NOT yet on iPhone: moving from or to a conversation or Just me.
- **UI-103, one picture viewer.** Black; ✕ top left, a swipe down closes; "2 of 4"; Save top right (into Photos, then a tick); bottom left the face, who posted it and when, and "Go to the message ›", which closes the viewer and opens the post (a to-do's picture: the to-do). Who posted it is found from the picture's address (`Derive.mediaSource`). A direct message's pictures use the same frame, without the bottom line.
- **UI-104.** In Messages and Groups the time is in one column at the right, the number of new messages below it; Messages has no dot.
- **CH-127, Files.** Chips Images · Files, no All; it opens on Images; ⋯ holds only "New drop box link".
- **CH-128.** A channel's or group's Settings have one switch, "Reachable by e-mail" (`POST /api/v1/mail-alias {"channel","on"}`; the answer's `on` and `may_turn`). Shown when the answer says `on`; greyed when I may not turn it. Off: the address, "E-mails from anyone" and "Forward e-mails" are hidden, and an e-mail thread there offers no answer by e-mail, with one line saying why.
- **EV-98.** New meeting has a "Video call" switch, off by default; on, the link shows right below, filled in (Jitsi) and editable.
- **CH-129.** A group's context link ("View event") is a line of its own with ›.
- **PRIV-54, more.** The Public line also shows above a to-do's comment field in a published channel.

### 19.90 Applications to an event with their answers, step 1: reading (iOS, 2026-12-23; open-belfry/server docs/event-applications.md at 103a551f)

Vectors `forms.json` and `groupkeys.json` = open-belfry/chat faaa1c4, unchanged (sha256 156ff43e… and 858875d2…).

- **Who.** The event's hosts only (its creator and co-hosts): "View application ›" in the context block of someone else's application thread (pod-apply-…) opens it. Holders (a ticket, no application) have a thread too: "Holds a ticket".
- **What is read.** The belfry's record (`GET /events/<link>/applications`: applications, holders, earlier; never any answer), the event's questions (the newest kind 30168 with d = the event's id by a current host, from the community relay; plus the ticket's own prompt under id `prompt`), and the thread from the groups relay: both groups' member lists (39002 / 39001 by the relay's own key), the hosts' group's announcements (8571 role group), the thread's envelopes (8571 role thread) and messages (8572).
- **Checks, all of them, also when only reading** (`Enc.readThread`): an announcement's declare by its maker device, the belfry's label for that device (account, group, age: 37 days before to 15 minutes after what it proves; not behind the newest device list known at that date), membership, the envelope's shape (one g: entry exactly when `for` is there), and on every message the label of the seal's signer, the author = the outer event's, h, the dates. What fails is treated as not there. Every thread key that opens is used (older keys stay for the thread's history).
- **Keys.** This phone opens a hosts' key only from its own entry in an announcement, and a thread key through such a key (or its own entry). It makes, wraps and rotates nothing (step 3).
- **Shown.** Name, "Applied to <event>" or "Holds a ticket for <event>", the state (Asking, Approved, not paid yet, In, Declined, Withdrew) · ticket · Waitlist; each question with its answer (an option's label, never its id) or "No answer yet"; "Hasn't answered N questions" (required ones; a newer 1069 replaces the earlier one whole). No answers: "Answers not received yet."; sealed messages this phone has no key for: "This phone can't read the answers yet. Open the event on another device you use, or ask a co-host to open it." (nothing about keys, ENC-29). Not a host: "This application isn't here. Only the event's hosts can open it."
- **Kept** per account with the cache (kv `application:<thread>`): the record, the form and the newest answers, so it reads offline.
- **One switch (the lead, 23 Dec; Android's HOST_APPLICATIONS): `HostApplications.on`, OFF in every uploaded build (Release), on in debug builds and so in the UI tests.** Behind it: the Asking / Earlier rows, "View application", the Application screen and every read of a hosts' or thread key and of the belfry's applications list. They may not reach the public before step 3, and internal and public TestFlight are the same build. Off: the event page keeps its "Asking · N" section with Approve and Decline (9021), as before. On: one list, the threads first, then the earlier requests (face, name, their words, Approve / Decline behind ⋯; the header is not a List, so no swipe), someone with a thread listed once. NOT behind it, in every build: applying through the web page, no writes in pod-apply-… / pod-hosts-… groups, "Answer in the web chat for now", the Not sent leftovers.
- **On the event's page, for its hosts.** In the fully opened header: "Asking" (each application waiting, the newest first) and "Earlier" (approved, declined, withdrew, holders), a row per person with the state; a row opens the application. No buttons on rows, as on the web.
- **Applying (Xavier, 23 Dec: "the web is enough").** On a belfry whose `belfry.json` says `"event_applications": "thread"`, Apply / Ask / Waitlist on any ticket that takes applications opens `https://chat.<domain>/events/<link>` in Safari's own view inside the app (`SFSafariViewController`: the address is also this app's universal link and must not come back into the app). No Apply sheet, never a 9021 with content, never `request`. `applyTicket` refuses there before making anything. Elsewhere: the sheet, as before.
- **Nothing is written from this phone in a pod-apply-… or pod-hosts-… group** (the lead, 23 Dec; Android's rule), whatever the config says: the outbox takes no write tagged with such an `h` (no item, no error, nothing thrown), and nothing queued there ever leaves. Opening one sends no seen mark and no receipt; typing sends nothing. Before this, those went down the private-group path, which makes a group key of the phone's own and wraps it per member device (against ENC-26 for hosts).
  - Where the composer would be: "Answer in the web chat for now" and **Open** (the conversation at the web chat, `#/c/<id>`, in Safari's view). No hold menu on messages.
  - The pulled-down header keeps People only (no To-dos, Files, Photos, Pinned, Log, Notifications, Settings); the card at the top keeps "View application" and "View event".
  - What an older build left queued there, settled when the app starts: a message with words (kinds 9, 10, 11, 12, 1111) stays as **Not sent** above that line with its text, "Copy text" and Discard, and is never tried again; everything else (seen marks, receipts, reactions) is dropped.
- NOT yet: Approve / Decline / Mark paid from this screen (step 2); the hosts' key from an iPhone and writing in a thread or a hosts' group (step 3); reading a thread's sealed messages in the chat itself; `POST /events/<d>/apply` for a ticket that asks nothing; the check that an announcement's entries are exactly the members' devices (§5 check 3, members only).

### 19.97 An agent the belfry runs: not end to end (server docs/belfry-agents.md §13, 2026-12-25)

belfry.json `agents_run` (+ `agents_run_models`): the belfry holds these agents' keys and sends their conversations to a model provider. A conversation with one of them shows the single lock and the sheet "Your belfry can read this" (readers: me, the belfry, every such agent by its name with its model; the words of docs/panes.md), never the double lock; Who can read this and the empty conversation say the belfry can read it. A member's own agent (`agents`) keeps the double lock. When belfry.json was never read on this phone (or only by a build that did not look at `agents_run`), a conversation with any agent has no lock and no promise. The rule holds for a private group's members too (`BelfryConfig.reads`); this app shows no lock on groups. Until 2026-12-25 this app showed the double lock for both. Tests `testAgentsTheBelfryRuns`, `testAnAgentTheBelfryRunsIsNotEndToEnd`.

### 19.100 Today, search and what was sent, after Xavier's use (UI-111 to UI-114, 2026-12-25)

Today: the first row of Your to-dos is always an empty one, written in place (Return adds it; where it goes is under it, "Just me" first; no + and no form). Latest activity (`Derive.latestActivity`): who did what across the belfry in the last 14 days, only places the viewer can read, never what was written; the same person, kind and place within an hour is one row with a count; five rows. A section with nothing in it isn't shown. My picture opens my profile; its gear the settings, which hold Accounts. The searches of Messages and Contacts are the list's first row and come when the list is pulled down (`pullForSearch`; iOS 17 and VoiceOver: always there). "Sent to the belfry" in the settings lists what this phone sent (`SyncLog`), with Try again and Discard for what was refused; a red ! on my picture, the gear and that row meanwhile.

### 19.96 Town as one conversation, and what counts as read there (docs/panes.md in open-belfry/chat)

`Derive.townFeed(channels, limit)`: the newest messages of the town's channels, oldest first; e-mails, joins and activity lines stay in their channel. `Derive.townMark`: a channel is read only up to the newest of its messages that stood on show for a second (half of it, or half the list's height for a long one), with the app in front and nothing over the feed. Never past a message that names me and was not on show; once that one was seen, up to the newest seen before, on the screen or not. Never back. The rule is `OnShow`, its cases `vectors/read-on-show.json` (made by Android, the same file on web, iPhone and Android). Tests `TownFeedTests`.

### 19.104 Links to anything, and reactions on comments (CH-134, CH-135, 2026-12-25)

- A comment on a to-do: `#/c/<channel>/todo/<id>/c/<comment id>`, opens the to-do at it, else the to-do. In a private conversation, by the inner event's id: `#/dm/m/<id>`, `#/dm/todo/<id>`, `#/dm/todo/<id>/c/<id>`; `#/dm/<conv>/todos/<id>` is still read, never written (it names the people). `vectors/references.json`, cases from "a comment on a to-do" on.
- Copy link is in the menu of a private message, a private to-do (⋯) and a comment (held). Not on e-mails or messages with somebody outside.
- A box or name of a private link shows who wrote it or the to-do's title and state, never a message's words. What isn't on this phone reads "a link into a private conversation" and the one sentence of CH-135, the same for a message and a to-do; such a link never opens the browser.
- A comment on a private to-do is held for reactions: kind 7 rumor, `k` "2103", format 3 only. Personal to-dos in Notes have neither yet; files sent in a conversation have no Copy link yet.
- Test `testPrivateLinksAndCommentReactions`.

### 19.103 The bar's order, and a to-do's preview (UI-118, CH-136, Xavier, 2026-12-25)

- The bar: Today, Calendar, Contacts, Messages, Town.
- The box of a link to a to-do says who is on it and "started", "paused" or "Done · Ben"; a tap opens the to-do (`Derive.todoState`, `testShown`).

### 19.102 The channel's bar, and long messages (UI-116, MSG-92, Xavier, 2026-12-25)

- Nothing stands top right of a channel, a group or a conversation but the caret of its menu; Search and Notifications are rows of that menu, for guests Search too. An application's thread and a hosts' group have both rows as well (the bar had them). A proposal's Search is in its ⋯ menu. Town on All keeps its search.
- A message over about 600 characters or 12 lines is shortened to 8 lines from the first time it is seen, with Show more. Opened, it stays open until the app is closed, also scrolled away and back. E-mails are untouched. Tests `testLongMessageIsShortenedAtOnce`, `testChannelMenuOrder`.

### 19.99 What a new device writes waits for its list (the lead, 2026-12-25; docs/encrypted.md §28)

A key or a message by a device that by the author's lists held here was not in force at its date (on none of them, taken off, not yet on) is never refused yet (what no list can change is refused at once): this device asks for the author's lists itself, at once, and judges it again when they come. One read answers for all that waits; the reads for one author come 10 s, 30 s, 2 min, then 10 min apart until their list changes, 30 s after no answer, all reads at least 1 s apart and at most 200 accounts in one (`ListAsks`). Refused only after a complete read that BEGAN after it was first held here (`EncEngine.readSinceHeld`, this phone's running clock; never a date of the sender's), and never while the lists held have gaps. A key naming accounts of which none has a list is refused after such a read; a message whose author has no list at all is kept, asked for no more on that connection. An account is followed live only while something waits for it. The same in a private group, also for a member I have no conversation with. Once after the update the people copies of the last 30 days marked seen are judged again (`dm-second-look`); what had been taken is not taken twice, what this phone discarded stays away, so does what belongs to an outside conversation deleted (up to the time of the deletion) or blocked, what comes back is never unread nor announced (`Dm.late`, ONB-83). Tests `EncNewDeviceTests`.

### 19.107 Time ran out is not an answer (the web's find; the lead, 2026-12-25)

- Only the relay's own EOSE on a signed-in connection says "that is everything". A read that ran out of time, a CLOSED or a lost connection = not known. (Already so: device lists, group members before a private send, envelopes, anchors, the §28 read.)
- **The catch-up mark.** The live subscription asks from the newest event held; an answer cut off half-way (newest first) or at the relay's own limit left a hole before it that was never asked for again; in private groups also after a restart. Now, once per connection after the sign-in, everything since the last complete catch-up less an hour (3 days more for gift wraps) is read in pages until an empty one (a second with more events than a page holds is stepped over, and Diagnostics says it was cut); only when every page ended with the relay's EOSE does the mark move, never past the newest event held. Not complete: again after 60 s, or on the next connection. Marks (MSG-115): private messages (`enc-caught-up`), one per private group, the channels, the community relay. No mark yet: once from the beginning; the newest page first, and one that breaks off goes on where it was (`catch-up-rest-<stream>`), after what is new since. What is dated before the read marks stays read; nothing of it notifies.
- A newly learned group's history from 0 is owed until one complete answer (kept over restarts).
- The belfry's relays always ask for the sign-in, so no answer before it ever counts, on a new install or after any number of lost connections: what is public is shown, but no mark moves, no read state goes out and nothing counts as gone or empty. A timer used to make the public answer count after 5 s. No challenge within 10 s of that answer: a new connection, with the waits of 19.106.
- A mark, and the position of a read, move only once the events are on the disk: a failed write (disk full) is tried again with the next events, every 15 s and before each move, for events held in memory too. Marks and events are in one database file, which is in no backup. An older build on the same file leaves the marks alone (they stay older: more is read); what it took in meanwhile (a new group, my being put in one) is compared with `joins-seen` / `groups-seen` and read from the beginning.
- "Is this group gone?" and "is this channel empty?" count only signed in; the first is paged too.
- The groups relay cuts every answer at 1000 events, newest first, with a real EOSE, whatever limit was asked: no page is ever the last one because of its size, only an empty one ends a read. Put in a group again after being taken out (a 9000 that names me, my own 9021, a member list that has me again): that group is read from its beginning, each time. When a guest becomes a member the marks are forgotten and everything is read from the beginning.
- Asked again after the sign-in, a subscription has a new id on the wire (`live-main~1`): an end of the question asked before it, come late, ends nothing.
- Tests: `SlowRelayTests` (a relay that answers after 7 s; one that breaks off in the middle; a late challenge).

### 19.108 A key is never shown as text (UI-120, the lead, 2026-12-26)

`NoKeys` (vectors/no-keys.json, made by Android, the same file on web, iPhone and Android). In what is drawn, an npub or nprofile of somebody known reads as their name, like a mention (in a link's own words as plain text); any other npub, nprofile, naddr, nevent, note and every nsec reads "…". 64 hex characters stay where they are a word (a checksum) and are cut inside an address: "https://a.example.org/p/…". Code stays as written but for an nsec. One-line texts (`plainRefs`, `plainLine`) read the same, only plain; they have no code. An address is hidden first and shortened afterwards (`Links.shown`); a preview card's title, description and site line too; a notification's words.
Never for what is saved, sent, edited or copied: a to-do made from a message (`todoText`), Copy text (`plainRefs` with `links: false`), the tags of a preview, the address a tap opens. Tests `NoKeysTests`.
Names and titles of channels, groups, events and proposals follow the same rule (the lead, 2026-12-26): `Group.name`, `CalEvent.title` and `Proposal.title` ARE what is drawn; `fullName` / `fullTitle` hold the whole one, for the edit fields and for everything that is written (a 9002 that keeps the name, a new version, a vote). A person's name is looked up in profiles and invitations only, never in the groups: a group's name needs it. Tests `testTitlesHideKeys`, `testEditingKeepsTheWholeTitle`.

### 19.109 How long a start took (iOS, 2026-12-26; the lead)

Diagnostics, "This start": seconds from the app's first line to "Messages loaded", "App in front", "Encryption started" and "First message shown", and how often the app's state changed in the first ten seconds. Also in what Copy copies. Times and a count only. `StartMarks`. The store check (`scripts/store-check.sh`) names each change with its time, in both versions.

### 19.110 Group keys in a key pack (the lead, 2026-12-26; docs/encrypted.md §7.5)

- Sharing earlier messages gives the keys of my conversations and of the groups this account is in NOW: the groups relay's own member list (39002), read after AUTH when Share is tapped. The other groups' keys are left out and the rest goes. Only the groups of keys held are asked about, never those of keys set aside. No complete read: nothing is sent.
- A group key that comes in a pack is set aside (kv `enc-keys-aside`): it opens nothing, encrypts nothing and is never given on, until that group's 39000 and 39002 were read to the end after AUTH. In the 39002: held. Not in it: dropped. A 39000 and no 39002: not a member (the relay serves a private group's 39002 to its members only), dropped. Nothing at all of the group, or no complete answer: it stays aside, asked again on the next connection, a minute after no answer, or when this account comes into the group.
- A key that also came in the group's own envelope always stays, whatever a pack or a member list says, also when an earlier version took it from a pack first: the envelopes are looked at before a key is set aside and before it is dropped; one still waiting for its maker's lists keeps the key aside.
- Dropped is for good: the same pack does not bring the key again, not after a start and not after joining (kv `enc-packs-dropped`); a new pack is judged anew.
- Keys taken from packs by earlier versions are judged the same way, once.
- Tests `testAGroupKeyFromAPackWaitsForTheMembers`, `testKeysTakenBeforeTheRuleAreJudged`, `testAKeyInTheGroupsOwnEnvelopeStays`, `testWhatTheRelaySaysOfAGroup`, `GroupKeyPacksTests` (`vectors/group-key-packs.json`, made by Android, the same file in the three apps), `testAPackHoldsOnlyCurrentGroups`.

### 19.111 An account's place on the phone (the lead, 2026-12-26)

- **A place given to the next account starts empty**: its settings, a guest's request, the last screen, drafts, the notification key, the older-format keys, database, files and recordings are removed before the new session is stored, whatever was left there and by whatever way the last one went. The names of the settings: `AccountPlace.settings` (a test reads the app's source for new ones). Co-host invitations put aside and the Messages filter are per account now.
- **Every way of signing out** (Sign out, ended from another device, a guest session ended, Log out on a printed card's screen, two accounts merged into one) takes the same, and the account's delivered notifications and Lock Screen cards, the copies made to open files, the kept pictures and link pictures (they carry no account's name: all of them, other accounts' come again from the network), and what the phone remembers of things seen.
- **Files** (attachments waiting, opened private files, e-mails) lie in one folder for all accounts, as in every version: a file is an account's when its database speaks of it. Signing out removes what no other account's database speaks of (only its own while another can't be read). The first start of this version removes what no account on the phone speaks of, and the settings and keys left by accounts that are gone; only when every account's session and database can be read to the end, else at the next start. Nothing is moved, so an older version finds everything again. Recordings lie in a folder per account. The first account too (`recordings@first`): "recordings", which earlier versions had for all accounts together, gets nothing new; nothing says whose those are, so they go only with the last account. No screen lists recordings left behind.
- **An answer of the belfry that comes after its account was closed** is not handed on (`BelfryAPI.open`): it would have been shown and kept in the account open by then.
- **A private message that did not go** returns to the field of its own account and conversation; when another account is open by then it waits there as a draft, before anything typed since.
- Signing out says what would be lost: "2 messages or changes have not been sent and 1 recording has not been posted. Signing out deletes them." On a printed card's screen too, where nothing was asked before.
- Tests: `AccountPlaceTests`; `scripts/places-check.sh` on a store made by the released version: two accounts and a third that signed out, there and back; the same with a database that can't be read; signing out and a new person in the freed place.

### 19.113 Signed out elsewhere: closed, not cleared (the lead, 2026-12-26; docs/encrypted.md §16.6; boards encrypted/signed-out*)

- `removed: true` without the person's own request or without a proof (also for a device no held list ever named): the account **closes**. Nothing of it runs, connects, sends or notifies; everything it kept stays, hidden by the app (not encrypted by it). Screen: "You were signed out on this phone.", Log in, Clear everything here (asked once; "Your messages stay on your other devices." only when the newest list held names another device, else "This is the only device with your messages…"). With messages waiting: "1 message hasn't been sent yet." **No person's name** on that screen, in the accounts list for a closed account, or filled in when logging in: whoever finds a lost phone must not read who it belongs to or whom they write to. Other accounts on the phone are reached from the community's name on that screen.
- Every account on the phone is asked about at each start and when the app comes back, closed ones too; its own device key signs the question, no session is opened. A closed one that turns out to be removed by the person, proved, is cleared.
- **By which key the lists are judged:** the belfry key by which this phone first saw itself listed (kv `enc-listed-by`), kept from then on. If belfry.json names another since, `removed: true` closes the account and clears nothing, whatever the lists say (a changed key alone does nothing here: the session goes on as before): whoever could swap that key could else sign both lists and wipe the phone. Held lists by more than one key that name this phone when the key is first noted (a swap before this version): none is noted, and the account can only close. A new session starts afresh. Tests `testASwappedBelfryKeyClearsNothing`, `testListsByTwoKeysClearNothing`.
- It opens again only when the same account (its key, in the same belfry under any of its names) signs in: a new session with a new device key; the old key is deleted. Another person gets a place of their own.
- **Nothing the old device key sealed or signed is sent** (`RemovedDevice.renew`, `DirectMessages.sealAnew`): messages wait as held ones and are sealed by the new key once it is listed; reactions, to-do steps and files wait in `dm-anew`; receipts, envelopes, packs, asks and answers of the old device are dropped. What has nothing kept to make it from is counted: "1 message wasn't sent. Send it again if you still want to." on top of Messages. What is sealed only when it leaves (group messages) goes on as it is.
- Guests' sessions too: the belfry ends them when their time is over (`belfry`), and the guest's phone closes.
- **Put away, not marked** (`ClosedPlace`): database, files, recordings, drafts, settings and older-format keys are copied to `closed/<id>`, the account is listed under `belfry-closed`, then it is removed from the accounts and from its place. A stop in between is finished at the next start. An earlier version sees no such account: it neither opens nor clears it. Coming back is a copy too; the folder goes once the new session is stored.
- While closed, the old device key signs the question to `/sessions/removed` and nothing else; it is deleted before the new session is stored.
- **Only messages written less than a day before go by themselves** (the lead, 2026-12-26; the three apps), and are said on the same line: "1 message you wrote before is being sent now." Older ones, in conversations and groups, files and e-mails too, stay where they were written as not sent, with Try again, and count in "wasn't sent" (`DirectMessages.tooOld`, `testWhatIsOlderThanADayWaitsForTryAgain`). What sets something to a state (to-do steps, event answers, votes, settings) and is older than a day is dropped with a record in the log, not counted: sent late it would beat what others did meanwhile. Reactions, deletions, edits (1010) of one's own message (14, 15, 9, 1111) and things made (a to-do, a comment, a poll, an expense 2110, a group) go whatever their age. An edit is judged by the kind and author of what its `e` names: one of a to-do (CH-106, by anyone in the place) or an expense sets a state and is dropped like a step, one's own too, and so is an edit of something this phone does not hold (belfry-encryption, 2026-12-27); with a group that waits to be made (9007) all its own 9002s, 9000s and 9001s, in order: else it would arrive without a name or people, or open although its maker closed it.
- Tests `testWhatWaitedIsSealedByTheNewDevice`, `testAnAccountThatIsNotOpenIsJudgedFromItsStore`, `testAClosedAccountIsPutAwayAndComesBack`.

### 19.112 A device removed while it was closed (the lead, 2026-12-26; docs/encrypted.md §16.6)

- An ended session is not let in at the relay any more, so the fresh read of the device list this check wanted never came: the app looked signed in for good, with its messages on the phone.
- `GET /sessions/removed`, signed by the device's own key, is asked at the start, when the app comes back, every 5 minutes while it runs, and at once when a list that no longer names this device comes in; after no answer, or "removed" without proof, again after 10 s, doubling to 5 minutes. No relay is needed for any of it.
- Cleared only on `removed: true` with `why: "you"` (the person's own request) AND lists that prove it: those held, the one in the answer (`list`) and what the relay still gives, judged as one chain signed by the belfry for this account, where an earlier list names the device and the newest doesn't (`Enc.removalProof`). A fork at any `n`, or a newer list that can't be read: not cleared. Named with any marker is named.
- Any other `why`, or no proof: closed, nothing deleted (19.113).
- "They're still on your other devices" is said only when the newest list names another device.
- The answer counts for the account it was asked for, not for one opened meanwhile.
- Tests `testOnlyANewerSignedListProvesARemoval`, `testARemovedDeviceLearnsItWithoutTheRelay`.

### 19.114 A guest's word must be fresh (the lead, 2026-12-26; docs/encrypted.md §25)

- Found by reading: who is a guest was asked once per start. Somebody who became a member while the app ran went on writing direct messages, notes to themselves, files, reactions and e-mails unencrypted, and a member who still took them for a guest wrote to them unencrypted.
- Where the belfry encrypts: anything private goes the old way for a guest's sake (I am one, or somebody in the conversation is) only when `POST /whois` said "guest" less than 60 s ago, counted from the question, on a clock that also runs while the phone sleeps (`GuestWord`). Asked where the message LEAVES, not where it is written: what was written offline, or waited over a start or an update of the app, is asked about too.
- No answer (10 s): the message waits in the outbox like one written without a connection, and is tried again with it.
- A key the answer leaves out has no active pass and is no guest (the lead, 2026-12-27). Somebody else: the message goes on to encryption, or waits with that one's own reason. Me: no encryption is set up for this account, nothing goes out, and the message waits with "Waiting for the belfry to let you in again" (belfry-canvas; the same on all three). Asked again at each start, when the app comes to the front, and about once a minute while something waits; an answer that names me lets it go on by itself. Nothing on the phone is closed or removed by this (only a 403 `app_off` or `removed` does that, 19.113).
- The reason shown is the true one: "Waiting for the belfry to answer" only without an answer.
- A receipt in a conversation with a guest that was never encrypted goes the old way on the same fresh word, as its messages and reactions do.
- The answer says member or agent: the app takes it at once (the encryption starts), the message is made again encrypted under its own id, and its unencrypted copies are taken back; until this device is listed it waits.
- Some of its unencrypted copies had left already: they can't be taken back. The rest are replaced by encrypted ones; the encrypted copy is silent for whoever has the message, who sees it once (same id), and it says "Not encrypted" for good, on the writer's phone and on theirs, whichever copy came first. An e-mail the belfry already has is never sent again: only my own copy is left, and it goes as it is.
- Only whoever is taken for a guest is asked about: never an outside key, and an e-mail only for its writer.
- A receipt or typing sign that can't be confirmed is not sent. No typing sign goes the old way before this device's encryption runs.
- Private groups were not concerned: a guest's writes there wait, never in clear.
- Tests: `GuestWordTests`. Not tested on the wire.

### 19.106 Connected but not signed in (belfry-android's find; the lead, 2026-12-25)

- A relay that never answers the signed AUTH event, or says "auth-required" and sends no challenge, left the socket open for good: it answered pings, and nothing private arrived until the network changed or the app started again.
- 10 s after the signed answer went out without an OK (either way), or 10 s after "auth-required" without a challenge: the socket is dropped and opened again. The signer's own time is not counted; a signer that fails ends its wait itself. A newer challenge replaces an older one.
- The waits grow (the reconnect steps) while connections open but are not signed in: opening alone does not start them over, signing in does; so do the app coming back, a network change and "Retry". The 15 s watchdog keeps to that wait; something to send connects at once.
- A relay that answers "no" to the signed event keeps the socket (public events still come) and is asked again on a new one: after 30 s, 2 min, then every 5 min; at once when the app comes back, on a network change and on "Retry". The first words of its reason stand in Diagnostics. Nobody is told they have no access because of it.

### 19.105 "Read since?" is asked before the lists are looked at (belfry-android, 2026-12-25; docs/encrypted.md §28)

Whether an author's lists were read whole since a message came is asked BEFORE the lists held are looked at, and gaps are judged on those same lists. Asked after, a read that ended in between brought the new list and counted at once, while the verdict was still the older lists': refused for good. In a conversation, a group, both kinds of key and the packs. Tests `testAReadThatEndsWhileJudgingRefusesNothing`, `testSharedCases` (`vectors/new-device.json`, by belfry-android: 19 of 21; the two of `refused_before` are dated 1970, outside the second look's 30 days, which has its own test).
- In a private group too, a message by a device on none of its author's lists is refused after that read. Before, it waited for good (never shown, judged again at every pass).
- A group key refused after that read is judged again by the lists held only: its author's lists are not asked for again because of it. Before, they were read again every 10 minutes for as long as a message under that key stayed unopened.

### 19.101 The card about a new device says what it is (ENC-112, Xavier, 2026-12-25)

- `GET /me/sessions` also gives `website`: `[{client_pubkey, website, device, created_at, last_activity}]`, my sign-ins on the community's website. Such a key can stand on my encryption list: no card, no Share, never a key pack (`EncEngine.setWebsites`), also when it stands in `sessions` too, and it is not named among the devices that can share. Devices and Who can read this show it as "Chrome on Mac, on example.org"; its trash is `POST /me/sessions/revoke {"client_pubkey"}`.
- A key in neither list: nothing is shown until the belfry answered; then "A device this app can't name was added" with Remove only. It is asked for again after 1, 5 and then every 30 minutes, while something changes (`DeviceCard`). Remove answered with 404: my lists are read again; the key gone from them, the card goes without an error, else "its session wasn't found" (the belfry takes a key without a session off within 10 minutes).
- **An answered card goes.** Another device's answer (8575) takes the card away when it arrives. This device's own answer counts at once, also while it waits in the outbox: before, the card of a device that had asked stayed until the answer was out (`enc-answered-at`). Still as §7.7 is written: an answer counts only while the device that gave it is on the list.
- Tests: `testAnAnsweredCardGoes`, `testNoPackForAWebsiteSignIn`, `testWebsiteSignIns`.

### 19.99 What a new device writes waits for its list (the lead, 2026-12-25; docs/encrypted.md §28)

A key or a message by a device that by the author's lists held here was not in force at its date (on none of them, taken off, not yet on) is never refused yet (what no list can change is refused at once): this device asks for the author's lists itself, at once, and judges it again when they come. One read answers for all that waits; the reads for one author come 10 s, 30 s, 2 min, then 10 min apart until their list changes, 30 s after no answer, all reads at least 1 s apart and at most 200 accounts in one (`ListAsks`). Refused only after a complete read that BEGAN after it was first held here (`EncEngine.readSinceHeld`, this phone's running clock; never a date of the sender's), and never while the lists held have gaps. A key naming accounts of which none has a list is refused after such a read; a message whose author has no list at all is kept, asked for no more on that connection. An account is followed live only while something waits for it. The same in a private group, also for a member I have no conversation with. Once after the update the people copies of the last 30 days marked seen are judged again (`dm-second-look`); what had been taken is not taken twice, what this phone discarded stays away, so does what belongs to an outside conversation deleted (up to the time of the deletion) or blocked, what comes back is never unread nor announced (`Dm.late`, ONB-83). Tests `EncNewDeviceTests`.

### 19.98 Closed is not private (the lead, 2026-12-25)

The groups relay hides only groups that carry `private`; an open or a closed one is read by every member of the belfry. Every sentence about who reads a place comes from `WhoReads`. Test `testClosedIsNotPrivate`.

A link to a message or a to-do of a closed place opens for every member (`Derive.mayRead`), read only: Ask to join stands where the field would be (`AppModel.readsOnly`, `AskToJoinFoot`). A private one stays shut. What this phone does not hold is asked of the groups relay, after sign-in, by id with the group's `#h`, with its replies and edits (`RefFinder`, tests `RefFinderTests`); it shows when it comes, and only a complete answer without it says "This message can't be found." An e-mail thread's lock sheet says every member can read it, comments too, unless the channel is private.

### 19.95 No card for a device that came and went (ENC-111, Xavier, 2026-12-25)

A device added and removed again while this one was away gets no card. This app never made one: every card is for a device on the account's CURRENT list (`EncEngine.addedDevices`, `SealedEngine.addedNotices`). The card of a device that is still there and the warning about two different lists stay. Test `testNoCardForADeviceThatCameAndWent`.

### 19.94 A ticket of the parent event at the door (iOS, 2026-12-24; EV-118; open-belfry/server docs/checkin.md; boards events/checkin-parent, -pass-count, -used-up, -done)

- `POST /events/<d>/checkin {"code"}` → 409 `sign_up` (nothing recorded): a sheet with the person, the ticket they showed and its event, and "Not signed up for <event> today yet."; "Sign up and check in" / Cancel. A pass that opens a number of days: "2 of 3 days used", the days, and "This uses the last day." `full`: "No places left. You can still let them in." A tester's ticket: "Test ticket" after the person's name (the same words on every app, 2026-12-24). The camera waits while the question stands.
- The yes: the same call with `sign_up: true` and a `client_id` of its own, the same on every try. Then "<name> · checked in", "Signed up for today · 2-week pass".
- 409 `requires_used_up`: the same facts, "All 3 days are used. Ask them for another ticket.", Close. Also when it comes as the answer to a yes.
- The card a ticket's address opens (`peek`): the same facts and the yes.
- Days in the event's time zone.
- **Errors.** A code this app has no words for: the belfry's `message` beside it, plain and cut short, never one holding an address and never a 5xx's; ours come first (all calls to the belfry's API).

### 19.93 A ticket in Apple Wallet (iOS, 2026-12-24; EV-111 to EV-117; open-belfry/server docs/wallet.md; boards wallet/ticket-iphone, -dark, -none)

- `GET /events/<link>` gives `wallet.apple` in `me` / `viewer`: the address of a signed `.pkpass`, or null. Taken only when it is https, ends in `/t/<my code>/ticket.pkpass` and is on this belfry's own API host; kept with the ticket.
- "Your ticket", under the QR code: the system's own `PKAddPassButton` (black; outlined in dark mode). A tap fetches the file (no cookies, no cache) and opens the system's `PKAddPassesViewController`. No address, or a device without Wallet: no button.
- What goes wrong is one fixed line under the button; without a connection: "Adding to Wallet needs a connection. The QR code above works without one."
- The address holds the ticket's secret code: never in a log, Diagnostics or an error.
- NOT here: "View in Wallet" for a pass already added (`PKPassLibrary.containsPass` answers only with the Wallet capability on the app id).

### 19.92 Saving a form keeps what it does not show (iOS, 2026-12-24; the lead)

- Editing an event (31922 / 31923) or a ticket (30402) writes the fields of the form and puts back EVERY other tag as it was, in order: the event it is part of (`a`), further `r` links, a second `location`, `requires` (all its elements), `price_at`, anything unknown. A value the form could not read and left empty stays too. Three tags are about ONE save and are never carried to the next version, in every path that makes one (edit, cancel, reopen, invite to a meeting, take someone off it): `notify`, `changed` (they would mail the people going again) and `client`. 
- **Saving an edit asks first** (EV-63, EV-65; the web's words): "Save changes?", a line per change ("Starts at 11:00 (was 10:00)", "Place: …"), in the event's time zone, and with people going the switch "Tell the N people going" ("A line in the event's chat and an e-mail."): on when the date, the time, the place or the Join online link changed, else off. On: `["notify","1"]` and a `["changed", …]` per change on this version, and "📅 " + the lines in the event's chat. Nothing changed: nothing is written. `EventChanges`, tests `EventChangesTests`, `testTellThePeopleGoing`. Before: an event lost everything but a meeting's own tags, a ticket everything but `price_at`.
- The event keeps its own time zone; a host's phone abroad no longer replaces it. NIP-52's `D` tags follow the new times when the event had them.
- Tests: `KeepsUnknownTagsTests`.

### 19.91 The system's tab bar, background snapshots, encryption at the moment of a send (iOS, 2026-12-23)

- **Bar.** The system's `TabView`: Today · Calendar · Messages · Groups · Town (guests: Today, Calendar, Town). Counts: Messages (conversations with news), Groups (my groups with news), Calendar (invitations not seen); none on Town. A pushed screen covers it.
- **Snapshots.** What arrives is worked out off the main thread; the screens change once, a moment later. My own action shows in the same frame.
- **Encryption never follows the screens.** Private or clear, the members, the guests and the groups whose keys are shared are read from the log at the moment of the send. A write decided "clear" is checked again right before it is published (after the uploads and the signature): a group that became private meanwhile holds it, and the next try encrypts it. A file already uploaded by then was uploaded in clear.
- **Tested**: the engine's decisions when "private" and a removal arrive with no new snapshot. **Not tested on the wire** (no relay in the tests; read in the code only): that a removed person gets no copy of the key (`wrapForGroup` reads the 39002 from the relay before it picks, makes or wraps one), the second check before a clear publish, and the typing notice's own decision.

### 19.83 A message folds at its author's `---` (iOS, 2026-12-20; MSG-111, open-belfry/server main ab5bda26)

A line holding only `---` (spaces around allowed; the first one; never inside a code block) is where a message folds: what is before it shows, then the pictures as usual, then "Show more"; always, also the first time the message is seen. Open: the line is a thin rule, then the rest, "Show less". Only when that line comes before the place the message would fold anyway (19.x long messages: about 600 characters or 12 lines). In channels, thread replies, a reply shown in the feed (its text before the line), conversations, and a message link's box (the excerpt is of the text before the line). Not in e-mail bodies. `Markdown.fold`, core-tested.

### 19.115 A new member's first minutes (the lead, 2026-12-27)

- The app never opens `general` by itself. It took a belfry for a new one when it saw no 39000, and before the relay's sign-in it sees none: a member approved seconds earlier queued a 9007 and a 9002, the relay refused both, and the Town square said "The new name and description weren't saved". The belfry opens `general`.
- What earlier versions queued so is dropped at the start, waiting or refused, without a word: a 9007 for `general`, and the 9002 with those versions' own words ("Everything about …. Say hi 👋", name `general`, neither `open` nor `closed`). A person's own change of `general` stays.
- "Your request is pending" asks every 5 s, and at once when the app comes back, beside a question that may hang on a dead connection. No answer is asked again; one question lasts 30 s at most (20 s without data). "Handed out already" counts only when no other question is on its way. Opened without a connection, the app keeps looking for the belfry of the waiting request, every 5 s.
- The answer that carried the session was lost: the belfry says approved with `signed_in: false`, and the person logs in with a code. It can't go on by itself from here.
- Tests: `PendingAskTests` (a stub belfry), `EngineTests.testTheChannelEarlierVersionsOpenedIsDropped`. Not tested: the screen itself.

### 19.116 A guest's word, right before it leaves (the lead, 2026-12-27; docs/encrypted.md §25)

- The word of 19.114 was asked for at a copy's turn in the outbox. After it came the signer (two answers of up to 15 s) and the connection to the relay with its sign-in: an answer from a minute before could be older than that when the copy left. It is asked for once more when the socket is there, right before the event goes on it, and again when the relay wants a sign-in first (`Relay.publish(before:)`, `SyncEngine.mayLeave`). An answer still fresh is not asked for twice.
- The outcomes are those of 19.114: guest = it leaves; no answer = it waits; a member now = made again encrypted, once, and its old copies are taken back.
- A file is uploaded before its copies are made, so they are judged after the upload. It is always encrypted by a key of its own that only the message holds: until a copy has left, nobody else can read what was uploaded, and the message made again points to the same file.
- Receipts (8576) are wrapped at once and could wait for a connection for as long as the outbox tried them: they carry their rumor (`OutboxItem.oldWay`) and are judged the same way. A receipt never starts a conversation's key: one that must be encrypted now waits for the first message that makes it, or is forgotten after its 20 tries. Those an earlier version left waiting carry nothing to judge them by and are dropped at the start (belfry-encryption, 2026-12-27); sealed ones are left alone. "Typing" is judged again when it goes on the socket; else it is dropped.
- After a start: answers are kept in memory only, never counted over a start. Before the app knows who is a guest and before its encryption runs, a copy made for a guest's sake waits; then the belfry is asked afresh.
- Limit (the lead, 2026-12-27: left as it is): this covers copies made for a guest's sake. Copies marked as not for a guest (queued on a belfry of format 1, a conversation over the device limit, an outside key) leave after a start without anybody being asked; one queued on format 1 would go the old way if the belfry had switched to format 3 meanwhile. All six belfries run format 3 since 1 December 2026, and new ones start with it.
- A copy is marked "for a guest" by what was true when it was decided that it goes the old way (before it is signed), also when that changes before it is queued; the mark is kept with it over a start. A receipt whose guest stopped being one meanwhile is not queued: the next try encrypts it.
- Tests: `GuestWordTests` testAfterAStartNothingLeavesOnAnEarlierWord, testWhoStopsBeingAGuestWhileItIsMade, testACopyIsJudgedAgainWhenTheConnectionIsThere, testNoAnswerWhenTheConnectionIsThere, testAFileIsJudgedAfterItsUpload, testAWaitingReceiptIsJudgedAgain, testAnEarlierVersionsReceiptsAreDropped. Typing has none.

### 19.117 A guest becomes a member while the app is open; redraws while messages arrive (iOS, 2026-12-27)

- Encryption starts at once, not at the next start of the app, and what was held for it is tried again. A session that only read had nothing set up for it when it was opened: its device key is announced to the engine then, and what arrives encrypted is opened from then on. Before, that session's encryption came with a later redraw and messages arriving encrypted were not opened until the app was started again.
- A guest with an ordinary sign-in (no guest record on the phone) is treated the same: everything is read again from the start, as a member may read more.
- The app notices by asking the register about itself when it comes back to the front and when a line about this person arrives (9000, 9001, 1985), at most every 20 s (a line that comes sooner is asked about when they are over). The role is only ever the register's word. A line that says "member" (1985 `belfry/guest` `member` in a channel of the guest; 9000 with ["joined","belfry"] in general; either may be missing or come first: `Derive.saysMember`) may come before the register knows: while that says "guest" or nothing, it is asked five times. It is also asked once each time the relay's lines make this person a guest and the register has not said so. This comes besides the answers it already read (a member link, "not a guest" from the application's status).
- What arrives never builds a snapshot on the main thread: a redraw between an arrival and the next snapshot keeps the one it has and asks for the next.
- The keys this phone keeps are read when the encryption is set up, before anything can be sent. A key made by another device of the same account that has arrived but was not looked at yet is looked at before a new one is made for the conversation (`EncEngine.encrypt`).
- Tests: `GuestWordTests` testWhatCameBeforeTheRoleChangedIsOpenedThen, testTheFirstSendUsesTheKeyThatIsThere. The app's own part, in the simulator against a belfry and a relay inside the app (`PretendBelfry`, simulator builds only): `testAGuestWhoBecomesAMemberWritesEncrypted` (the 1985 alone), `testAGuestMadeAMemberByTheLineInGeneral` (the 9000 alone, the register 30 s late). The redraws: `testABurstInTheApp`.

### 19.118 A private group stays private (ENC-114, 2026-12-27; server b0842aa6)

- Every 9002 for a private group carries `closed` and `private`, never `open` or `public`, whatever is changed and also from a form opened before it became private; the same for `/group-meta`. The groups relay refuses anything else, `/group-meta` answers 409 `always_private`. Public to private stays possible.
- "Who can join" of a private group shows only "Private". Both refusals read "a private group stays private".
- Test: `Round1222Tests.testAPrivateGroupStaysPrivate`; the form itself has none.

### 19.119 Just let in, and the relay does not know it yet (the lead, 2026-12-28; the web's `notListedYet`)

- A refusal by the community relay that names the whitelist (`/^restricted\b.*whitelist/i`) is tried again with the outbox's usual steps for ten minutes from the FIRST such refusal of that item (`OutboxItem.notListedAt`, stored with it, so a restart does not begin them again), however long ago it was written; then it is "Not sent" with Try again. Refused again after Try again: "Not sent" at once. Every other `restricted:` is final at once, and so is this one from the groups relay.
- It holds only its own line (per person); the others are tried too. While it waits, Why? reads "The belfry doesn't know you're a member yet. Trying again by itself." (the lead's words). A receipt waits as silently as it is dropped after the ten minutes.
- An unencrypted copy that waited is judged again right before it goes (19.114, 19.116).
- Tests: `GuestWordTests` testRefusedTwiceThenTakenItLeavesByItselfAndOnce, testWrittenOfflineLongBeforeItStillWaits, testTenMinutesAfterTheFirstRefusalItIsNotSent (over a restart, and Try again), testACopyThatWaitedToBeListedIsJudgedAgain, testAReceiptThatWaitedIsDroppedSilently, testOnlyTheCommunityRelaysWhitelistIsWaitedFor.

### 19.120 What is deleted (MSG-24, CH-107; the server's docs/moderation.md)

- A kind 5 counts only for what its own author wrote; a 9005 counts for all; a 2101 `delete` counts from the to-do's author. Every kind 5 is looked at on its own: another person's never replaces the author's. In people conversations, where it may be read before its reaction, everyone who sent one is remembered and compared when the reaction comes (vectors/dm-reactions.json).
- What is deleted is shown nowhere: feeds, replies, reactions, Mentions and their count, a to-do's comments, what a person did on their profile, "Go to the message" of a picture.
- A drop box link looked up by its token: each person's newest 30078 with that token; of those neither deleted nor expired the oldest counts; "ended" only when none is left.
- The channel's log keeps the line of a deleted thing without its words (text, subject, title, file names), and it opens nothing; the same for an edit of it and for the comments of a deleted to-do.
- A 9005 in the log: "<by> deleted a message by <p>" (`k` 2100 "a to-do", 2103 "a comment", 7 "a reaction", 1010 "an edit", 30023 "a note"; `thread` "a thread"; `p` = the groups key "an e-mail", or "a message by <the belfry>" while the phone holds the event and it is none; `by` = `p` "deleted their message"; mine "your message"; no name known "somebody"). The author's own kind 5 reads the same, "took back a reaction" for a reaction; its kind is the 5's `k`, else that of the event while it is held, else "a message"; for something somebody else wrote it is no line. `by` counts only from the groups key; any other 9005 names its own signer. With `part`, or from the groups key without `by`: no line.
- Tests: `GoneTests`.

### 19.121 What is replaced whole is written on the newest copy (UI-74)

Kind 0, 30078 `belfry:profile`, `belfry:pins`, `belfry:settings`, `belfry:channel-order`, a channel's `belfry:web:<id>` and `belfry:inbox:<id>`: each write replaces the whole event.

- A change says what it was changed FROM (what the screen showed) and what it is now. It waits in the outbox like any write, with the clock, and "Not sent" with Try again when it is refused for good.
- Right before it is signed, the newest copy is asked for at the relay it goes to: signed in, answered up to EOSE. "None" is an answer: it goes as it is. No answer: nothing is written, it is tried again. A question the relay refuses (`restricted`, `blocked`) is a refused write (19.119, else "Not sent"). The authors asked for are those whose copies count: mine; the belfry's admins for the channel order; the channel's admins and the relay's key for its web settings. A newer copy held on the phone counts too. In a private group, where the relay can't tell the events apart, the held copy alone counts.
- Only the fields that differ between FROM and now are put on that copy; every other field stays, known to the app or not. Empty and absent are the same. A value the app only filled in where it saw none (`share` "city"; `on`, `visibility`, `slug` of web settings) gives way to what is there. A list or a place is one value. FROM is the copy as it was held: what a form trims or rounds is no change.
- A field changed here AND there since FROM, to something else: nothing is saved. The change stays as "Somebody changed this meanwhile", with whose is there, theirs and mine; "Keep mine" puts only my changed fields over it, "Keep the other one" drops mine. Never asked: `belfry:settings` (only I write them, the last word stands), `outside_people` (person by person, the later `at` stands, what an entry holds beside is kept), `periods` when the other one opened or closed the channel just as I did.
- After the write the copy is read once more: a relay may say yes and keep a newer one, and `duplicate:` or `replaced:` is never taken for sent. A newer one without my change: asked as above, or tried again when nothing clashes.
- Queued by an earlier version, without a FROM: what stands in it counts as changed, what is absent is no deletion.
- Its date is the change's own, at least one second after the copy it replaces; more than 300 s ahead of now, which the relays refuse, it waits.
- Several waiting changes go in the order they were made, each on the copy the one before left. A waiting change of pins or settings is replaced by the next one, which keeps the first one's FROM. One whose try is running is let go, and the next one starts from what it wrote. A change made on top of one that was refused is one change with it, from the refused one's FROM.
- A form that is open fills in, as they arrive, the fields nobody touched.
- `belfry:read` is merged already (19.27).
- Code: `Rebase`, `SyncEngine.newestCopy`, `OutboxItem.base`. Screen: `ConflictSheet`. Shared cases: vectors/save.json (the web's), vectors/rebase.json (dates). Tests: `RebaseTests`.

### 19.122 A guest only by the belfry's own answer

- The screens call me a guest, and offer Apply, only when the belfry said so (`POST /whois`, or its answer when it let me in as a guest). Its last answer is kept per account and used at the next start. No answer yet: neither.
- Asked at the start, and again once online (a relay answered) or back in front while this run has no answer: at most every 20 s, five times, then at the next of these moments.
- A 9000 with `invited-by` makes a guest's line only when it also has `guest`, or `agent` `1` (the web's `guestJoins`): a co-host's invitation has neither.
- What the app does by itself (sending, keys, what it shares) goes on treating somebody whose lines read like a guest's as one until the belfry answers. 19.114 is unchanged: the kept answer is never enough to send unencrypted.
- Code: `Derive.amGuest` (screens), `Derive.maybeGuest` (the rest). Tests: `testAGuestOnlyByTheBelfrysWord`, UI test `testAMemberOfflineIsNoGuest`.
