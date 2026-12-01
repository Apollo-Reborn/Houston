# Mapping spec

How Houston answers each legacy endpoint Apollo calls with Reddit's GraphQL API: which operations to call, how their replies map onto the legacy JSON, and which rules every renderer shares. One file per endpoint is in [`endpoints/`](endpoints/); the field tables for the objects they share (posts, comments, subreddits, users, `more` stubs) are in [`things.md`](things.md).

How requests go over the wire (persisted queries, host, token, failures) is in [`transport.md`](transport.md). Where each claim about Apollo's own behaviour comes from is in [`apollo-notes.md`](apollo-notes.md). Background on how the API behaves is in [`api-notes.md`](api-notes.md), the rich-text body format in [`richtext.md`](richtext.md), and the captures behind every claim in [`../fixtures/`](../fixtures/) (steps and findings in [`SCENARIOS.md`](../fixtures/SCENARIOS.md)). Fixture paths below are relative to `fixtures/` and name a scenario and source folder, e.g. `api-info/ios-2026.46.0-2026-11-24`.

## Endpoints

In build order: `/api/info.json` first (one call, a plain listing, and its legacy route is often blocked), then the reads, then the writes.

**Default route.** The tweak tries routes in order per endpoint, and `.json` stays first for every endpoint until Houston's version has passed its fixture tests and has run as an opt-in setting with no new problems; only then does Houston become the first route, with `.json` as the fallback. API-key (OAuth) accounts don't use Houston for these endpoints at all. Where a spec says "the default route stays `.json`", it means this. Decision: comments are no exception any more. They had been held on `.json` because the iOS operation's first page was small, and Android's `PostComments` removed that reason ([`comments.md`](endpoints/comments.md)).

| Legacy endpoint | Spec | Operations |
|---|---|---|
| `/api/info.json` | [`api-info.md`](endpoints/api-info.md) | `FeedPostDetailsByIds` |
| `/comments/<post>.json` (and `/comments/<post>/_/<comment>.json`) | [`comments.md`](endpoints/comments.md) | `PostInfoById`, Android `PostComments` |
| `/api/morechildren.json` | [`morechildren.md`](endpoints/morechildren.md) | Android `PostComments` |
| `/r/<sub>/<sort>.json` | [`subreddit-listing.md`](endpoints/subreddit-listing.md) | `SubredditFeedSdui`, `FeedPostDetailsByIds` |
| `/r/<sub>/about.json` | [`subreddit-about.md`](endpoints/subreddit-about.md) | `SubredditsForNames`, `FetchStructuredStyleAndWidgets` (icon only) |
| `/best.json` (front page) | [`front-page.md`](endpoints/front-page.md) | `FollowingFeed`, `FeedPostDetailsByIds` |
| `/r/popular/hot.json` | [`popular.md`](endpoints/popular.md) | `PopularFeedSdui`, `FeedPostDetailsByIds` |
| `/subreddits/mine/subscriber.json`, `moderator.json` | [`subreddits-mine.md`](endpoints/subreddits-mine.md) | `CommunityDrawerItemsV2` (+ `SubredditsForNames`) |
| `/user/<name>/about.json` | [`user-about.md`](endpoints/user-about.md) | `GetRedditorByNameApollo` |
| `/user/<name>/submitted.json` | [`user-submitted.md`](endpoints/user-submitted.md) | `ProfileFeedSdui`, `FeedPostDetailsByIds` |
| `/user/<name>/comments.json` | [`user-comments.md`](endpoints/user-comments.md) | `UserComments` |
| `/user/<name>/overview.json` | [`user-overview.md`](endpoints/user-overview.md) | both of the above, merged |
| `/api/v1/user/<name>/trophies` | [`user-trophies.md`](endpoints/user-trophies.md) | `UserTrophies` |
| `/search.json` | [`search.md`](endpoints/search.md) | Android `SearchPosts` + `FeedPostDetailsByIds` |
| `/subreddits/search.json` | [`subreddits-search.md`](endpoints/subreddits-search.md) | `SearchDynamic` |
| `/users/search.json` | [`users-search.md`](endpoints/users-search.md) | `SearchDynamic` |
| `/message/messages.json`, `sent.json` | [`message-messages.md`](endpoints/message-messages.md) | none (chat is Matrix) |
| `/message/inbox.json`, `unread.json` | [`message-inbox.md`](endpoints/message-inbox.md) | `GetInboxNotificationFeedV2`, a focused iOS `PostInfoByIdComments` lookup per item, `FeedPostDetailsByIds` for the posts, `MarkNotificationAsRead` for `mark=true` |
| `/api/v1/me` | [`api-me.md`](endpoints/api-me.md) | `GetAccount` (`/api/me.json`, the tweak's session probe, isn't covered) |
| `/api/vote` | [`vote.md`](endpoints/vote.md) | `UpdatePostVoteState` |
| `/api/save`, `/api/unsave` | [`save.md`](endpoints/save.md) | `UpdatePostSaveState`, `UpdateCommentSaveState` |
| `/api/comment` | [`comment.md`](endpoints/comment.md) | `CreateComment` |
| `/api/editusertext` | [`editusertext.md`](endpoints/editusertext.md) | `UpdateComment` |
| `/api/del` | [`del.md`](endpoints/del.md) | `DeleteComment`, `DeletePost` |
| `/api/submit` | [`submit.md`](endpoints/submit.md) | `CreateSubredditPost` |

### Captured but not used

These operations are in the fixtures but back no legacy endpoint here:

| Operation | Why |
|---|---|
| `PollVote` | Apollo has no legacy poll-vote route; Apollo-Reborn's poll voting is its own tweak feature, which may move to Houston later as a direct operation. Only the iOS capture shows a successful reply; the replay got "Can't vote twice on a poll" |
| `GetCommunityHighlights` (`direct-highlights`, `subreddit-feed*`) | A direct feature (Community Highlights), not a legacy endpoint |
| `BadgeCountsV2` (`launch`, `inbox`) | The app's unread badges; Apollo's Inbox badge comes from the inbox requests |
| `FetchStructuredStyleAndWidgets` (except its icon), `GetModerators`, `SubredditTaxonomyTopics` | Sidebar widgets, moderators and topics: other legacy endpoints (`/r/<sub>/about/moderators`, widgets) that aren't specified yet. [`subreddit-about.md`](endpoints/subreddit-about.md) calls `FetchStructuredStyleAndWidgets` for its 256 px icon only |
| `UserPublicTrophies` | The newer achievements case; `/api/v1/user/<name>/trophies` uses `UserTrophies` |
| `UpdateInboxActivitySeenStateV2` | The inbox's "seen" state (the badge); legacy has none |
| `PostDetailComponents` | Display components for the app's post page; replies differ by token and legacy rendering doesn't need them |
| `HomeFeedSdui` | The app's For You feed, which isn't the front page ([`front-page.md`](endpoints/front-page.md)) |

## Interface

Houston is a pure library: the tweak does all networking and calls Houston through one entry point that takes and returns Foundation types.

**Input**, one call per round of a legacy request:

| Key | Foundation type | Value |
|---|---|---|
| `account` | `NSString` | An opaque string the tweak chooses per signed-in account (its `t2_` ID, say). Houston keys its store by it and never interprets it |
| `username` | `NSString`, optional | The signed-in account's username, without `u/`. Needed for the inbox's `dest` and to tell sent from received messages; endpoints that don't use it work without it |
| `method` | `NSString` | `GET` or `POST` |
| `path` | `NSString` | The legacy path, e.g. `/r/pics/hot.json`, without host or query, **percent-decoded** by the tweak (Apollo sends `/user/%5Bdeleted%5D/about.json`, `edge-deleted/ios-2026.46.0-2026-11-24/meta.json`; Houston sees `/user/[deleted]/about.json`). Decision: the fixed segments (`r`, `user`, `comments`, `about.json`, …) match case-sensitively, as Apollo sends them; subreddit and user names match case-insensitively, as Reddit treats them |
| `query`, `form` | `NSDictionary<NSString, NSString>` | The URL query parameters and, for `POST`, the form fields, decoded. `form` is absent for `GET` |
| `now` | `NSNumber` (double), optional | The current time in epoch seconds, so store lifetimes are testable. Decision: absent → the device clock |
| `state` | `NSData` | Absent on the first round. On later rounds, exactly the `state` Houston returned with the last `steps`, unchanged |
| `responses` | `NSArray<NSDictionary>` | Absent on the first round. On later rounds, one entry per step of the last `steps` output: `id` (`NSString`), `status` (`NSNumber`, 0 when there was no HTTP reply), `headers` (`NSDictionary<NSString, NSString>`, **keys lowercased** by the tweak) and `body` (`NSData`, the raw reply body) |

Decision: a missing `account`, `method` or `path`, or any input of the wrong Foundation type, declines with `code: "failed"` (it's a tweak bug, not a Reddit failure).

**Output**, an `NSDictionary` with `kind` and exactly one of these shapes:

| `kind` | Contents | The tweak then |
|---|---|---|
| `steps` | `steps`: an `NSArray` of GraphQL requests, each with `id` (`NSString`), `host`, `path`, `method` (`NSString`), `headers` (`NSDictionary<NSString, NSString>`), `body` (`NSData`, the JSON body of [`transport.md`](transport.md)) and optionally `retry: "new-token"`. Plus `state` (`NSData`) | Adds the token header (and its own `user-agent`) to each step, sends them (they're independent; in parallel is fine), and calls Houston again with the same request, `state` and the `responses` |
| `reply` | `status` (`NSNumber`; 200 unless an endpoint says otherwise) and `body` (`NSData`, always a JSON document, whatever the status) | Hands it to Apollo as if it came from Reddit |
| `decline` | `code` (`NSString`, below) and `reason` (`NSString`, for logs) | Uses the next route (`.json`), as if Houston didn't exist for this request, and acts on `code` |

**State between rounds.** `state` is Houston's own record of the request in progress: the round number, the partial results of a walk (feed calls so far, search pages, overview buffers, inbox lookups, an inbox reply waiting on its marks, the comment load-more), and which steps have already been retried. Houston serialises it into `state`, the tweak keeps it opaque and passes it back, so nothing a request needs between rounds depends on the store. The store holds only what later *requests* may reuse. Decision: an opaque blob rather than all earlier `responses`, because it keeps each round's input small and leaves the format to Houston.

**Steps.**
- `id`s are unique within a request's rounds (decision: `"<round>-<n>"`, from 1). A step sent again after a 401 keeps its `id`.
- `retry: "new-token"` is per step: Houston sets it on a step whose last reply was HTTP 401 and that hasn't been retried yet (`state` records which). The tweak mints a new token before sending such a step. A step that gets a second 401 → `decline` with `code: "failed"`. Exception: the inbox's `MarkNotificationAsRead` steps are never retried, and a 401 on one doesn't change the reply ([`message-inbox.md`](endpoints/message-inbox.md) "Marking read"). Decision: when a step is retried after a 401, the other steps' replies from that round are kept in `state` and not sent again. A step with no entry in `responses` counts as failed (`code: "failed"`).
- The tweak may change a step's `host` to `cf.gql-fed.reddit.com` ([`transport.md`](transport.md) "Host") and may add its token and `user-agent` headers. It changes nothing else.

**Rounds.** A legacy request takes one or more rounds of `steps` before its `reply`; each endpoint spec's "Calls" section is that sequence. Decision: a request that would need more than 8 rounds is declined with `code: "failed"` (so a 9th round is never emitted) (the longest planned walks: a feed page of 4 feed calls + details is 5 rounds; a search page of 3 calls + details is 4; an `unread.json` page of 3 notification calls, then lookups and posts, then marks, is 5, or 7 when dropped lookups empty a page; a user overview page is 6; a 401 retry adds one).

**Decline codes:**

| `code` | When | The tweak |
|---|---|---|
| `unsupported` | Houston doesn't handle this request: a path not in the Endpoints table, a sort or parameter an endpoint spec declines, a write the spec doesn't cover | Uses `.json` |
| `stale-hash` | A `PersistedQueryNotFound` reply ([`transport.md`](transport.md)); `reason` names the operation | Uses `.json`, and stops sending that operation until it has a fresh hash |
| `rate-limited` | HTTP 429 | Uses `.json`, and stops GraphQL calls for this account until `x-ratelimit-reset` has passed |
| `not-found` | The object doesn't exist (a null root where the endpoint spec says so) | Uses `.json` (legacy gives its own not-found reply) |
| `failed` | Any other failure: errors, 401 twice, 403, 5xx, an unusable reply, a missing stored key | Uses `.json` |

**Any request whose path isn't in the Endpoints table is declined** with `code: "unsupported"`. Where an endpoint spec says "decline" without a code, the code is `unsupported` when the reason is the request itself (a sort, a parameter, an ID form, a write not yet covered) and `failed` otherwise.

Two more entry points manage the store ("Store and cache"):

- **Clear an account's store:** for sign-out, account removal, or an account switch if the tweak wants a clean slate.
- **Forget things:** takes an `account` and an `NSArray<NSString>` of fullnames (`t3_` posts, `t1_` comments, `t5_` subreddits) and evicts those entities from that account's store, so the next request that needs one fetches it again and stores the new copy. Fullnames that aren't stored, or have another prefix, are ignored. It doesn't touch listing pages, feed leftovers, tokens or stub keys. It's for a caller that polls one thing for a change the store would hide: the tweak holds a freshly submitted video post until Reddit has attached its video, checking `/api/info.json` every 1.5 s, and without the eviction every check after the first would get the first check's copy for the post's 30 s lifetime. Decision: an eviction the caller asks for, rather than an input key that skips store reads, because the tweak decides to poll outside the request (Apollo's own client sends the lookup), and a fresh copy is worth storing for the next reader anyway.

### Terms

- **Planner:** the part of Houston that turns a legacy request plus the store into the next `steps`.
- **Renderer:** the part that builds the legacy reply from the store once nothing is missing.
- **Decline:** the `decline` output. Every "decline" in this spec means: Houston gives no answer, and the tweak's next route answers.
- **The `.json` route:** the tweak's existing way of answering the request from Reddit's legacy `.json` and `/api/` endpoints with the account's cookie.
- **Store, fresh:** see "Store and cache". An entry is fresh while its lifetime hasn't passed.
- **Decision:** marks a rule that is a design choice rather than something a capture showed.
- **Walk:** the sequence of pages Apollo requests for one list (a feed, a search, a subscription list) by following `after`.
- **API-Key-Free account:** an Apollo account signed in with a reddit.com cookie and no Reddit API key; the accounts Houston is for. **API-key (OAuth) accounts** use Reddit's OAuth API with their own key and don't use Houston for these endpoints.
- **The alt, the test subreddit:** the throwaway account all captures and replays used, and its private subreddit (where every write went). Both appear only as placeholders in the fixtures.
- **Direct operation:** a GraphQL operation that backs one of the tweak's own features (poll voting, Community Highlights) rather than a legacy endpoint; out of scope here.

## What Apollo reads

Apollo parses legacy JSON into model objects with a fixed list of key paths per model, and ignores everything else. Those lists are in [`things.md`](things.md). A renderer must fill every field on its list; fields not on it can be left out of Houston's output, even where legacy sends them (e.g. `pwls`, `treatment_tags`, `gildings`, `name` on posts and comments). The `expected/` files show the full legacy reply; renderer tests compare only the listed fields.

Rules that follow from how Apollo reads them (sources in [`apollo-notes.md`](apollo-notes.md)):

- **Listings** must have `kind: "Listing"` and `data.children`, each child with `kind` and `data`. Unknown kinds are dropped. `data.after` and `data.before` drive paging; `dist`, `modhash` and `geo_filter` aren't read.
- **Page sizes are free.** Apollo never compares a page's size with `limit`, so a page may hold fewer or more items than asked for. **But an empty page ends a feed**, even with an `after`. A renderer must keep fetching until it has at least one item, or return `after: null`.
- **`after` is opaque.** Apollo stores the string and sends it back unchanged; it never builds one or sends `count`. A renderer may put any token in it (see "Cursors").
- **HTML fields are left out, except a post's.** Apollo renders bodies from the markdown (`selftext`, `body`, `description`). The HTML (`selftext_html`, `body_html`, `description_html`, `submit_text_html`) is only a hint: when it's present and holds no formatting tags, Apollo skips its markdown parser and shows the markdown as plain text. Without it, Apollo always parses the markdown, which is always correct. So renderers send `null` for these fields rather than guessing HTML. **A post's `selftext_html` is the exception:** Apollo shows a post's text, in a feed and above its comments, only when `selftext` and `selftext_html` are both present and not empty, so a post with text carries a fixed stand-in ([`things.md`](things.md) "Self text"; the source is in [`apollo-notes.md`](apollo-notes.md) "Bodies and HTML").
- **Fullnames.** Apollo's models build a post's or comment's fullname from `kind` and `id` and don't read its `name`. A `more` stub's `name` is read, though (see [`morechildren.md`](endpoints/morechildren.md)). Renderers still send `name` on posts and comments, as legacy does, because the tweak's own parsers key things by it ([`apollo-notes.md`](apollo-notes.md) "Models"; [`things.md`](things.md)).

## Conventions

- **IDs.** GraphQL IDs are fullnames (`t3_…`, `t1_…`, `t5_…`, `t2_…`). Legacy `id` drops the prefix; `*_id` and `*_fullname` fields keep it.
- **Timestamps.** GraphQL sends ISO 8601 (`2026-11-24T04:47:09.150000+0000`); legacy sends epoch seconds as a float. `created_utc = seconds(createdAt)`, as whole seconds: decision, the fraction is dropped (every legacy `created_utc` in the fixtures is whole, e.g. `1792949631.0`). The same for `edited`. `created` (local time) isn't read.
- **`edited`** is `false` when `editedAt` is null, else the epoch seconds of `editedAt`. Apollo turns any true-ish number into a date.
- **Enums** become lowercase strings: `distinguishedAs: MODERATOR` → `distinguished: "moderator"`, `removedByCategory: MODERATOR` → `"moderator"`, `subreddit.type: PRIVATE` → `subreddit_type: "private"`, `suggestedCommentSort: NEW` → `suggested_sort: "new"`. `suggestedCommentSort: BLANK` → `null` (`edge-*` fixtures), and `null` stays `null`.
- **Votes.** `voteState` `UP` → `likes: true`, `DOWN` → `false`, `NONE` → `null`.
- **Score.** `ups = score`, `downs = 0`. Legacy and GraphQL scores differ by a few points (vote fuzzing and timing), so tests compare scores loosely.
- **Missing fields.** A field Apollo reads that GraphQL doesn't have gets the value a normal, non-moderator legacy reply has: `null` for moderation fields (`approved_by`, `banned_by`, `mod_note`, `num_reports`, …), `[]` for report lists, `false` for flags. [`things.md`](things.md) gives each default.
- **Signed media URLs.** Image and media URLs from Reddit's CDNs (`styles.redditmedia.com`, `preview.redd.it`, `external-preview.redd.it`, …) carry a signature in the query (`s=…`), and the image host refuses a resize whose query was changed (observed on a subreddit icon: an unsigned `?width=256` got 403, [`api-info.md`](endpoints/api-info.md) "Subreddit IDs"; the other hosts weren't tested). Unsigned URLs such as `v.redd.it` playlists are unaffected ([`things.md`](things.md) `hls_url`). Decision: a renderer passes every such URL through exactly as GraphQL sends it, never rebuilding, editing or stripping its query, even where legacy's size or parameters differ. The scrubber drops `s=` (and other signature keys) from every URL in the fixtures, so fixture URLs aren't usable as they stand and tests compare host and path only.
- **Authors.** `author = authorInfo.displayName`; a null `authorInfo` (deleted account, removed content) gives `author: "[deleted]"` and no `author_fullname`.

## Cursors

Legacy cursors are fullnames (`after=t3_…`); GraphQL cursors differ by operation. Houston keeps the GraphQL cursor and hands Apollo a token it can map back.

| Where | GraphQL cursor | What Apollo gets in `after` |
|---|---|---|
| Feeds (subreddit, front page, popular, profile posts) | `pageInfo.endCursor`, the base64 of a fullname (`dDNf…` = `t3_…`), usually but not always the reply's last post | A fullname (`t3_…`), as legacy: the last returned post when leftovers are stored under it, else the decoded `endCursor`. Re-encode it on the next request ([`subreddit-listing.md`](endpoints/subreddit-listing.md) step 5) |
| User comments | `pageInfo.endCursor`, base64 of a `t1_` fullname | The decoded fullname, as above. |
| Overview | two cursors (posts and comments) | A token for a stored pair (see [`user-overview.md`](endpoints/user-overview.md)). |
| Post search | `SearchPosts` `pageInfo.endCursor`: the base64 of the last result's index | A token for the stored cursor, query, sort and `t` (see [`search.md`](endpoints/search.md)) |
| Subreddit and user search | `SearchDynamic`: opaque base64 JSON | A token for the stored cursor plus any results fetched but not yet returned (see [`subreddits-search.md`](endpoints/subreddits-search.md)) |
| Inbox | `pageInfo.endCursor`: the base64 of the last notification's `id` (a UUID) | A token for the stored cursor and the items carried past the lookup budget (see [`message-inbox.md`](endpoints/message-inbox.md) "Reply"). Decision: a token, since the carried items need one and the cursor format isn't documented. |
| Comment threads | `MoreComments.cursor`, per stub | The stub itself stands for the cursor (see [`morechildren.md`](endpoints/morechildren.md)). |

Decision: a **stored token** looks like a fullname so it survives anything that expects one: `t3_` (or `t1_` for comment listings) followed by `hz-` and a short key into the store, e.g. `t3_hz-1a2b`. Real IDs are base 36 and never contain `-`, so a token can't be mistaken for a post, and the key is per account. What a `.json` route does with such a token is untested, so when the tweak falls back to `.json` mid-list it should drop a `hz-` token (start from the first page) rather than send it. When a token is missing from the store (expired, app restarted), the renderer answers with an empty page and `after: null` rather than guessing; Apollo then shows the end of the list, and a pull to refresh starts over. **One namespace:** listing tokens (`t3_hz-…`, `t1_hz-…`) and stub keys (`t1_hz-…`, [`morechildren.md`](endpoints/morechildren.md)) share the account's key space, and every key is unique in it, so a key alone says what it is.

Feed cursors that decode to a fullname are kept as fullnames rather than tokens, so a legacy `after` Apollo saved before switching routes still works, and so does the reverse (`.json` fallback after a GraphQL page).

## Deleted and removed content

Decision: **render what legacy renders**, with one exception (a focused tombstone, below).

- **Comments.** A `DeletedComment`, or a `Comment` with `isRemoved: true`, that has no replies is **left out** of `/comments/…` and `morechildren` listings, as legacy does. The server already does this for a normal thread read: `edge-edited` (the same post as `edge-deleted-comment` and `edge-removed-comment`) returns only the two live comments, with no tombstone. Houston still drops any reply-less tombstone it gets, as a safety net.
- **A focused tombstone is kept.** In the single-thread read (`/comments/<post>/_/<comment>.json`, Apollo's link to one comment), GraphQL returns the focused comment even when it's a reply-less tombstone. Legacy returns an empty comment listing there (`edge-deleted-comment/replay-desktop-web/expected/comments-0000004-_-0000000000006.json`, and the same file in `edge-removed-comment`). Houston deliberately departs from legacy here and renders the tombstone, so someone opening a link to a deleted or removed comment sees that it was deleted or removed, instead of a thread with nothing in it. On the Android route this holds only where the focus can be found: a reply-less deleted top-level comment comes back first, without `id`, and is matched by position (observed, `count-check-android/replay-android-web/06`); a tombstone with replies is matched by its recovered ID. A reply-less tombstone deeper in a thread hasn't been captured on Android and can't be matched, so that read declines `not-found` and `.json` answers it with legacy's empty listing; the departure is suspended there until one is captured ([`comments.md`](endpoints/comments.md) "Single thread"). A focused reply-less *removed* comment isn't captured on Android (it isn't in the deleted focus's reply either, `count-check-android/06`); if no entry matches it, the read declines `not-found`. Tests: the deleted focus (`edge-deleted-comment`'s comment, the same one as `count-check-android/06`'s) expects the placeholder, not legacy's empty `expected/` listing; the removed focus (`edge-removed-comment`) expects a decline (`not-found`) until it's captured on Android.
- **Tombstone placeholder.** A tombstone that's kept (it has replies, or it's the focused comment) renders as legacy's placeholder: `author: "[deleted]"`, `body: "[deleted]"` for `DELETED` and `"[removed]"` for `MODERATOR`, `removed_by_category` from GraphQL for a removed `Comment` (lowercased; a kept `DeletedComment` sends `null`, as legacy does, with the rest of its fields per [`things.md`](things.md) "`DeletedComment`"; legacy leaves the key out on every kept tombstone captured, removed `Comment`s and `DeletedComment`s alike: the one in `edge-video/ios-2026.46.0-2026-11-24`, and all 8 in `deep-thread-android/replay-android-web/expected/comments-000004.json` and in `edge-android/replay-android-web/expected/comments-00000e.json`; so tests skip `removed_by_category` on kept tombstones), `author_fullname` absent, so its replies keep a parent. "No replies" means no child in the reply and no `MoreComments` stub under it (`childCount == 0`).
- **Posts.** Deleted and removed posts still render (legacy shows them). The field rules (a `DeletedSubredditPost`'s defaults, `[deleted]`/`[removed]` text, thumbnails) are in [`things.md`](things.md) "Self text" and "`DeletedSubredditPost`"; that's the one place they're kept.
- In user listings (`user-comments`, `user-submitted`) GraphQL leaves deleted items out, and so does legacy. A *live* comment on a *deleted* post still appears: its `postInfo` is then a `DeletedSubredditPost` with no `subreddit` ([`user-comments.md`](endpoints/user-comments.md)).

The alternative, showing every tombstone, would make Apollo show rows the website doesn't, and Apollo already has its own UI for deleted comments that have replies.

## Store and cache

Houston keeps GraphQL replies split into entities (posts, comments, subreddits, users) and listing pages, with short lifetimes.

- **Where:** in memory, inside Houston. Nothing is written to disk, so the store is empty after every app launch; the rules for missing stored tokens and stub keys assume exactly that.
- **Per account:** every entry is keyed by the `account` string of the request that fetched it (see "Interface"). One account's data never answers another's request.
- **Size:** capped (decision: about 2,000 posts, 5,000 comments and 2,000 subreddits in all, counted across every account), oldest-used entries dropped first; going over a cap evicts down to 90% of it. Decision: reading an entry doesn't extend its lifetime (a post read at 25 s still expires at 30 s), except where a row says it does (stub keys). A 200-comment thread adds up quickly. Decision: stub keys, feed walks' stored pages, and listing, search, overview and inbox tokens have their own cap, about 5,000 entries in all, also oldest-used first, so a big thread's comments never evict the token or key a user is about to send back.

Decision: the lifetimes below are starting values, to be tuned once the endpoints run in the app. Which operation's data may answer which endpoint:

| Data from | May answer | Lifetime | Why |
|---|---|---|---|
| `FeedPostDetailsByIds`, `PostInfoById` (posts) | `api-info`, the post half of `comments`, feed pages built from the same IDs | 30 s | `/api/info.json` is often called right after a feed loads, for posts already on screen |
| `SubredditFeedSdui`, `FollowingFeed`, `PopularFeedSdui`, `ProfileFeedSdui` pages | the next page of the same feed only (leftover posts after a 25-post page) | 2 min | A first feed call holds 6–7 posts and later ones about 25; a legacy page of 25 leaves a remainder |
| `PostComments` stub keys (from thread, load-more and focused pages) | `morechildren` for that key only | Decision: 30 min from the key's creation or last use, each key on its own | A key holds everything its load-more needs ([`morechildren.md`](endpoints/morechildren.md) "The stub's key"), so it needs no tree; it should outlive the time a user spends in one thread |
| `PostComments` comments (thread, load-more and focused pages), as entities | No read. Decision: a `/comments` read (thread or single thread) **always** fetches `PostComments`; nothing builds a thread from the store. The entities serve `editusertext`'s `parent` and `link`, and refresh the inbox lookups' copies | 5 min from the fetch | Serving a thread from the store would hide new comments, scores and edits on a pull to refresh. A focused reply is also ordered chain-first and holds only part of the thread (190 of 272 comments in `focused-followup-android/01`) |
| `CommunityDrawerItemsV2` | `subreddits/mine/subscriber.json` and `moderator.json`, every page of one walk | 60 s | Apollo walks pages of 100 one after another and fires the walk for every account on a timer; one drawer call answers the whole walk |
| `SubredditsForNames` | `subreddit-about`, subscription details | 10 min | Rarely changes |
| `FetchStructuredStyleAndWidgets` (the 256 px `styles.icon` only) | `subreddit-about`'s `community_icon` | 10 min | Kept with the subreddit it belongs to; stored apart because a `SubredditsForNames` node can come from subscription details without it |
| `GetRedditorByNameApollo` | `user-about` | 2 min | |
| `GetAccount` | `api-me` | Decision: 30 s; an `ok: true` `MarkNotificationAsRead` evicts it | Keeps `has_mail` close to the inbox |
| `ProfileFeedSdui` + `UserComments` | `user-submitted`, `user-comments`, `user-overview` of the same user | 2 min | Overview is the merge of the other two |
| Feed walks' pages: each page's returned post IDs, its walk's navigation session and the page it continued, stored under the `after` it handed out; per feed, the `after` of the page stored last ([`subreddit-listing.md`](endpoints/subreddit-listing.md) "The walk's returned IDs", "The navigation session") | the duplicate check and the feed calls of the request that sends that `after` back, and so of the same walk's later pages only | Decision: 10 min from when the page went out; a request reads back at most 1,000 IDs, newest pages first | A user scrolls a feed for minutes; a lost page only means a rare repeated post, and a lost session only means the next page is asked under a new one. Stored by `after` and not by feed, so the same feed open in two views is two walks that share nothing |
| `SearchPosts` cursors (post search `after` tokens) | the next page of the same query, sort and `t` | 2 min | One call per page, so no leftovers; the token holds the cursor and guards the query |
| `SearchDynamic` pages (subreddit and user search) | the next page of the same query and tab | 2 min | Pages of 7: one legacy page spans several calls |
| `GetInboxNotificationFeedV2` | `message/inbox.json` and `unread.json` | 30 s. Decision: an `ok: true` `MarkNotificationAsRead` sets `readAt` on the stored item | Apollo fetches inbox and unread close together |
| Inbox `after` tokens (cursor plus carried items, [`message-inbox.md`](endpoints/message-inbox.md) "Reply") | the next page of the same endpoint | Decision: 10 min | A user may read a page for minutes before scrolling |
| Inbox comment lookups (`PostInfoByIdComments`, focused) | the same comment in later inbox pages | Decision: about 2 min. A fresh `/comments` read holding the comment updates it | Each lookup is a call, but a replier's edit shouldn't lag in the inbox list |

Decision: writes update the store: a vote or save changes the stored entity, a new comment is stored as an entity (so a later `editusertext` of it finds its `parent` and `link`), a deleted comment is removed, and a deleted post is evicted ([`del.md`](endpoints/del.md)). Since no thread is answered from the store, none of this changes a later `/comments` read, which fetches.

Decision: concurrent identical requests are coalesced by the tweak, not Houston; if two arrive anyway, the planner returns the same steps for both, and whichever finishes second finds the store filled. Two requests that each start a feed walk are the exception: they are two walks, so their feed calls differ in navigation session (`endpoints/subreddit-listing.md` "The navigation session") and each stores its own page. When both hand out the same `after`, the page of whichever finishes second is the one stored under it.
