# `/api/info.json`

Posts by fullname. The first endpoint to build: one GraphQL call, a plain listing, and its legacy route is often blocked (it gets the www block page and only works on oauth.reddit.com).

## Request

`GET /api/info.json?id=t3_a,t3_b,…`. Apollo also sends `raw_json=1`, and `api_type=json` with its ID lookups (seen running Houston in the simulator; the fixtures' legacy requests come from the replay tool and don't carry `api_type`).

**Other lookups.** `GET /api/info.json?sr_name=<subreddit>&raw_json=1`, with no `id`, looks up subreddits by name (seen in the simulator, on the www host; replayed in `subreddit-lookup/replay-android-web`, `expected/api-info.json`). It comes from the tweak's icon refresh, not Apollo ([`apollo-notes.md`](../apollo-notes.md) "Subreddit icons"). Legacy's endpoint also takes `url=` (posts linking a URL). Neither is covered by this spec. Decision: a request with `sr_name` or `url`, with or without `id`, declines (`unsupported`), so the tweak falls back to `.json`.

Decisions for odd input: duplicate IDs are fetched once and rendered once, at their first position; an empty or missing `id` → reply with an empty listing, but only when the query holds nothing besides `id`, `raw_json` and `api_type` (any other parameter → decline `unsupported`, since it may be a lookup this spec doesn't cover); more than 100 IDs → decline (`unsupported`); an ID is plain only in lowercase base 36 (`t3_[0-9a-z]+`, `t5_[0-9a-z]+`); an empty entry (`t3_a,,t3_b`, or a trailing comma) or any whitespace in `id` → decline (`unsupported`); the 100-ID limit counts IDs after duplicates are removed. The `ios-…` legacy replies in `api-info/` and `api-info-deleted-removed-video/` were fetched without `raw_json=1`, so their text is HTML-escaped (their `meta.json` marks this with `"raw_json": false`). Compare text fields against the `replay-desktop-web` replies. Every hand-captured request asked for posts only. `t5_` (subreddit) IDs are answered as their own case ("Subreddit IDs" below); `t1_` IDs decline ("Comment IDs"); any other kind declines. Decision: a request that mixes kinds (`t5_` with `t3_` or `t1_`) declines (`unsupported`). Apollo never mixes them: its subreddit lookups and its Inbox lookup are separate callers ([`apollo-notes.md`](../apollo-notes.md) "Subreddit icons", "Inbox").

**Comment IDs.** Decision: a request with any `t1_` ID declines (`unsupported`), mixed with `t3_` or not, until Houston has a rich-text → HTML renderer ("Not covered" below). The reason: Apollo's only `t1_` lookup is the Inbox's, for the parents of comment replies, and it reads just `name` and `body_html` ([`apollo-notes.md`](../apollo-notes.md) "Inbox"). No GraphQL operation found returns `body_html`: `TranslationsComments`' `content.html` was null for every comment, even with `includeCommentsHtmlField: true` (observed, `comment-lookup-android/replay-android-web`). The alternatives are rejected (decisions):
- `body_html: null` would silently drop the quote Apollo shows in each reply's title.
- HTML made from the plain text misrepresents Reddit's data to suit what Apollo reads. Houston doesn't do that; a faithful rendering of the formatting is acceptable even if not byte-identical to legacy's.

Houston can't tell Apollo's Inbox lookup from other callers' (the tweak also sends `t1_` lookups that read more fields), which is a further reason not to answer with a partial comment.

## Calls

1. Drop IDs already in the store (fresh for 30 s, see README "Store and cache").
2. One `FeedPostDetailsByIds` with `ids` = the remaining fullnames, in request order. The app batched up to 11 in one call (`api-info/ios-2026.46.0-2026-11-24`, call 03); legacy accepts 100. Observed with the web token (`api-info-batch-size/replay-desktop-web`): batches of 25 and of 100 public posts both succeeded, each returning every requested post, in request order, with no `null` elements (25 posts, 512 KB; 100 posts, 2.2 MB). Each counted as one call against the rate limit (`x-ratelimit-used` rose by 1 per call). Decision: one batch of up to 100, legacy's own limit, so a legacy request is always one call; more than 100 IDs already declines ("Request"). Not measured: reply time, and parse time for a 2.2 MB reply on a device. If that proves slow, split into batches of 25 sent together in one round.

   The reply's order is always the request's, whichever IDs came from the store and whichever from the call. When the store covers every ID, Houston replies on round 1 with no steps.
3. Only plain `t3_` IDs (base 36 after the prefix) may go in. A batch holding an ad's `t3_<id>-<uuid>` failed while capturing (api-notes "Feeds"; observed, no fixture). Apollo never sends such IDs to `/api/info.json`, so any other ID means decline, not filter.

`PostInfoById` (variables copied from `api-info/replay-desktop-web/02-PostInfoById.request.json`, changing only `id`) returns the same post node one at a time and may stand in for a batch of one; the app used it per post when opening each (`api-info/*` calls 04–12, `api-info-deleted-removed-video/*`). It is also how a deleted post comes back (`DeletedSubredditPost`); whether `FeedPostDetailsByIds` returns deleted posts or leaves them out hasn't been captured, so when a requested ID is missing from a batch reply, fetch it with `PostInfoById` before deciding it's gone: at most 5 such calls per request (decision), and an ID whose `postInfoById` comes back null is left out of the reply. Decision: missing IDs past the fifth are left out too, as unresolved. A `null` element in a batch reply (none captured) counts as a missing ID.

Request variables: copy the captured request (`api-info/ios-2026.46.0-2026-11-24/01-FeedPostDetailsByIds.request.json`) and change only `ids`.

## Reply

```json
{"kind": "Listing", "data": {"after": null, "before": null, "dist": <n>, "modhash": "", "geo_filter": "", "children": [{"kind": "t3", "data": {…}}, …]}}
```

`dist` is the number of children (decision; Apollo doesn't read it).

- One child per requested ID that exists, **in request order** (legacy keeps it: `api-info/ios-2026.46.0-2026-11-24` asked in a different order from the GraphQL calls and `expected/api-info.json` follows the request).
- IDs that don't resolve are left out, not returned as errors.
- Each child is a post rendered per [`things.md`](../things.md) "Post" (`SubredditPost`, `ProfilePost`, `DeletedSubredditPost`). A node of any other `__typename`: decline the whole request (decision: an unknown type means the API changed). Deleted and removed posts render per README "Deleted and removed content".
- `after` and `before` are always `null`.

## Subreddit IDs

`GET /api/info.json?id=t5_a,t5_b,…&api_type=json&raw_json=1`: Apollo's subreddit-icon fetches, in batches of up to 100 ([`apollo-notes.md`](../apollo-notes.md) "Subreddit icons"). The input rules in "Request" apply unchanged (duplicates fetched once and rendered at their first position, the 100-ID limit after dedupe, lowercase base 36, empty entries and whitespace decline).

**Call.** One `SubredditsInfoByIds` (template `catalog/android-2026.46.0/SubredditsInfoByIds.request.json`) with `ids` = the fullnames, in request order. Observed (`subreddit-lookup/replay-android-web`, call 01): 3 of 3 answered under `subredditsInfoByIds`, one `Subreddit` per ID in the order sent, the same order as legacy's. Decision: no store lookup; every request makes the call (the store holds posts and comments). `GetSubredditListByIds` answers the same way (call 02) but has no `legacyPrimaryColor`, so it isn't used (decision).

**Null nodes decline the whole batch.** Observed (`subreddit-lookup-profile/replay-android-web`): profile subreddits (`u_<name>`) come back `null` from `SubredditsInfoByIds`, `GetSubredditListByIds` and `SubredditsForNames` alike, by ID and by name, with no errors, while legacy returns them as `t5` with `subreddit_type: "user"`, `community_icon: ""` and the user's avatar in `icon_img`. A subreddit that doesn't exist would presumably also be `null` (not captured), and legacy leaves that one out. Houston can't tell the two apart. Decision: if any node in the reply is `null`, or the reply holds fewer entries than IDs sent, decline the whole request with `code: "unsupported"`, so the `.json` route gives legacy's answer either way. `unsupported` rather than `not-found`: a `null` doesn't show that the subreddit is missing, and legacy's reply for the batch isn't a not-found. A batch with a nonexistent ID declines too; that's intended, since legacy simply omits it. A node whose `__typename` isn't `Subreddit` also declines the whole request, as for posts.

Cost, accepted: Apollo's subreddit list sends every subscription for icons, followed users' profiles included ([`apollo-notes.md`](../apollo-notes.md) "Subreddit icons"), so for an account that follows any user, the batch holding that profile always declines.

Open questions (not decided, not verified):
- Once Houston renders `subreddits/mine/subscriber`, it might answer profile IDs from what that listing returned (the ID, the `u_` name and the avatar, its signed URL unchanged), or through `ProfileDetailsByNames` with the names from there. That needs Houston to keep that state across requests and `SubscribedSubreddits` to include followed profiles; neither is verified.
- Whether GraphQL also returns `null` for a private subreddit the user belongs to.

**Reply.** A `Listing` as in "Reply", with one `t5` child per ID, in request order. Each child is partial (decision): only the fields below, which `SubredditsInfoByIds` carries with Reddit's real values; every other legacy key (legacy has 98) is left out, not defaulted, since Houston has no value for it. This is unlike the [`things.md`](../things.md) "Subreddit" defaults for partial nodes, which exist for screens that read the whole object; Apollo's icon fetches read only `display_name`, `community_icon`, `icon_img`, `primary_color` and `key_color`.

| Legacy | Source | Observed against legacy `?id=t5_…` (`expected/api-info-2.json`) |
|---|---|---|
| `kind` | `"t5"` | |
| `name` | `id` (the fullname) | Equal, 3 of 3 |
| `id` | `id` without `t5_` | Equal |
| `display_name` | `name` | Equal |
| `display_name_prefixed` | `"r/"` + `name` | Equal (decision: derived) |
| `url` | `"/r/"` + `name` + `"/"` | Equal (decision: derived) |
| `icon_img` | `styles.legacyIcon.url`; `""` when null | Equal, including `""` for the two without one |
| `community_icon` | `styles.icon` exactly as GraphQL sends it; `""` when null | The same image (host and path equal), at Reddit's other size: GraphQL's is 64 px (`?width=64&frame=1&auto=webp&s=…`), legacy's 256 px (`?width=256&s=…`). Decision: never rewrite or strip the query, which carries Reddit's signature (README "Signed media URLs"); the size difference is accepted, since it's Reddit's own value. Checked 2026-11-30 for this endpoint only: Apollo draws these icons at 16 to 28 pt and none opens full size, and the image is scaled to the node's pixels before it's drawn, so 64 px costs no memory against 256 px and looks the same at 16 pt, slightly soft at 24 and 28 pt ([`apollo-notes.md`](../apollo-notes.md) "Subreddit icons"). The two other ways to a larger icon don't fit here: `SubredditsInfoByIds` takes no size variable, so 256 px would mean a second call per subreddit ([`subreddit-about.md`](subreddit-about.md) "Calls"), and the original upload (the URL with no query, which loads unsigned) runs up to about 250 KB ([`api-notes.md`](../api-notes.md) "Subreddit icon sizes"). With `auto=webp` the CDN serves WebP only to a client that says it accepts it; Apollo's default `Accept: */*` gets PNG (observed 2026-11-27, below) |
| `primary_color` | `styles.primaryColor`, lowercased; `""` when null | Equal apart from letter case (GraphQL `#00A6A5`, legacy `#00a6a5`) |
| `key_color` | `styles.legacyPrimaryColor`, lowercased; `""` when null | The same |
| `subscribers` | `subscribersCount`, as an integer | Equal (GraphQL sent a float for the busy one) |
| `user_is_subscriber` | `isSubscribed` | Equal (all three `true`; `false` not seen) |

Fields missing from a node (not observed: all three subreddits in `subreddit-lookup` had every source above; decisions):
- **No `name`:** leave out `display_name`, `display_name_prefixed` and `url`, and render the rest of the object; don't decline. Apollo matches icon results by lowercased name and skips an entry without one ([`apollo-notes.md`](../apollo-notes.md) "Subreddit icons"), so the entry is ignored, whereas declining would send the whole batch to the `.json` fallback over one entry.
- **`subscribersCount` or `isSubscribed` null or missing:** leave out `subscribers` or `user_is_subscriber`. Unlike the icon and colour fields, they have no `""` fallback: with no value there's no field, and Apollo's icon fetches read neither.

Observed 2026-11-27, with the alt account, on one public subreddit's icon fetched directly (not in a fixture, since the scrubber drops `s=`): GraphQL's URL as sent → 200, a 64 px PNG; legacy's as sent → 200; the same path with `?width=256` and no signature → 403; the bare path with no query → 200, the original image. An earlier rule that rewrote the query to `?width=256` loaded no icons in the tweak.

Colour case: decision, lowercase to match legacy (as [`things.md`](../things.md) does). A hex colour's case carries no meaning, so this misrepresents nothing; Apollo strips the `#` and parses the hex either way.

Left out though `SubredditsInfoByIds` has a source:
- `title`: the fixture's values are scrubbed placeholders, so it wasn't compared. Add it once a replay compares it.
- `public_description`: `description.preview` isn't it. It matched for one subreddit, but for another legacy's was `""` where `preview` had text.
- `communityStats.weeklyActiveUsersCount` has no legacy counterpart (legacy's `active_user_count` and `accounts_active` were `null`).

Considered: `SubredditsForNames` fills far more of the 98 keys (it's the [`things.md`](../things.md) "Subreddit" node), but it takes names, and a `t5_` request carries only IDs; getting names first would mean two calls in two rounds to fill fields no caller reads. Decision: not used here.

## Not covered

**Comment (`t1_`) lookups, once a rich-text → HTML renderer exists.** The renderer would turn `content.richtext` (or `markdown`) into HTML faithful to the formatting. It shares the document model and the open questions in [`richtext.md`](../richtext.md) "Phase-3 prerequisites for the converter", and can be tested against the fixtures' legacy `body_html` and `selftext_html` values (about 2,300).

Observed, not decided: `TranslationsComments` (template `catalog/android-2026.46.0/TranslationsComments.request.json`) is a batch lookup under `commentsByIds`, one entry per ID in the order sent, giving `id` (→ `name`) and `content.markdown`/`content.richtext` (→ `body`, and `body_html` through the renderer): everything the Inbox reads. A deleted comment comes back as `DeletedComment` without an `id`. None of the four comment operations captured returns a whole legacy comment (no comment `createdAt`, `parentId`, edit state or flair; no `score` from the batch ones). Details in `fixtures/SCENARIOS.md` "comment-lookup-android".

Open question, not a decision: with a faithful renderer, README "HTML fields are left out, except a post's" could be revisited for every endpoint, since faithful HTML also serves as Apollo's hint to skip its markdown parser ([`apollo-notes.md`](../apollo-notes.md) "Bodies and HTML").

## Fixtures

| Fixture | What it covers |
|---|---|
| `api-info/ios-2026.46.0-2026-11-24` | Three `FeedPostDetailsByIds` batches (5, 1 and 11 posts) and nine `PostInfoById` (calls 04–12); `expected/api-info.json` is Apollo's request for 9 of them in its own order |
| `api-info/replay-desktop-web` | The same with the desktop-web token: one batch of 10 plus `PostInfoById` for each; `expected/api-info.json` for all 10 |
| `api-info-deleted-removed-video/*` | A deleted post (`DeletedSubredditPost`), a removed post and a video post, one `PostInfoById` each, with `expected/api-info.json` |
| `api-info-batch-size/replay-desktop-web` | Batches of 25 and 100 public posts (IDs from legacy `/r/<sub>/new.json?limit=100`, `expected/r-oddlysatisfying-new.json`): both succeed, in request order |
| `subreddit-lookup/replay-android-web` | `t5_` lookups: `SubredditsInfoByIds`, `GetSubredditListByIds` and `SubredditsForNames` for the busy, small and highlights subreddits; legacy `?id=t5_…` (`expected/api-info-2.json`) and `?sr_name=…` (`expected/api-info.json`, declined) |
| `subreddit-lookup-profile/replay-android-web` | Two profile subreddits (`u_<name>`): `null` from all three operations, by ID and by name; legacy `sr_name` and `t5_` lookups return them as `subreddit_type: "user"` |
| `comment-lookup-android/replay-android-web` | `t1_` lookups (declined): `CommentMediaDetails`, `TranslationsComments` (twice, the second with `includeCommentsHtmlField: true`), `LinkedCommentInfoById`, `GetModActionComment`, with legacy `/api/info.json` for the same four comments in `expected/api-info.json` |

The 10 posts in `api-info` cover self, image, link, gallery, NSFW and flaired posts from the test subreddit; the `edge-*` scenarios add the rest of the post kinds (their post is the first listing of `expected/comments-*.json`).

## Test notes

- The two iOS-source `expected/api-info.json` files were fetched without `raw_json=1`, so their text fields are HTML-escaped (`&gt;`, `&lt;`); Apollo always sends `raw_json=1`. Compare text fields against the `replay-desktop-web` files only.

- Compare only the fields in [`things.md`](../things.md) "Post". Scores, comment counts and upvote ratios move between the GraphQL call and the legacy call; compare them loosely.
- `url`: galleries follow the outbound-link rule in [`things.md`](../things.md) "Post"; compare host and path, since some link posts carry tracking parameters.
