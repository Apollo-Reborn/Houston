# Capture scenarios

Fixed steps for each capture, so captures of the same scenario from different clients line up: the same content, the same sort, the same amount of paging. Renderer tests compare Houston's output for a GraphQL capture with Apollo's legacy reply for the same content, so both sides have to cover the same thing.

## Sources

| Source | What it gives | `--source` value |
|---|---|---|
| Reddit iOS app | GraphQL calls (`gql-fed` / `cf.gql-fed`) | `ios-<app version>`, e.g. `ios-2026.46.0` (from the `User-Agent`, or Settings → About) |
| Apollo (API-Key-Free) | Legacy `.json` replies, imported into `expected/` | Captured in the same session as the GraphQL source; no separate `--source` |
| Hydra | GraphQL calls from another client | `hydra-<version>` |
| Website (www.reddit.com) | Mostly HTML and `/svc/shreddit` fragments, little GraphQL | `web-<date>`; low priority |

Reddit's Android app is optional: it pins its certificates.

## Before every capture

1. **Account:** the alt account, on every client in the capture. Note whether it's currently rate-limited (`--account-type api-key-free-ratelimited` or `api-key-free`).
2. **Sort:** comments on **Best**, feeds on **Hot**, unless a scenario says otherwise. The iOS app sends Best as `CONFIDENCE`; Apollo's default comment sort may differ, so set it before you start.
3. **Proxyman:** clear the session, so the export only holds this capture. SSL proxying must cover `gql-fed.reddit.com`, `cf.gql-fed.reddit.com`, `www.reddit.com` and `oauth.reddit.com`.
4. **Targets:** pick the content from the targets list (below) and write its real IDs in `fixtures/targets.local.json` (gitignored), so every source of a scenario uses the same post, subreddit or user. Real IDs never go in this file.
5. **Cold start where the scenario says so:** force-quit the app first.
6. **Wait for each screen to finish loading** before the next step. Don't touch anything a step doesn't mention: every tap fires more calls.

## Exporting and importing

1. **Export only the scenario's calls.** Each scenario lists the GraphQL operations and legacy paths to keep. The scrubber keeps every GraphQL call it's given, so the selection is yours. Filter Proxyman by the target's ID where you can.
2. **Leave out background traffic.** Typically: `DynamicConfigsByNames`, `GetAllExperimentVariants`, `ExposeExperimentBatch`, `GetEligibleUXExperiences*`, ad operations (`PdpCommentsAds`, `GetUserAdEligibility`), `BadgeCountsV2` (except in Launch), push-notification registration, payments, gold and awards, Devvit games, `Translations`, `gql-fed.reddit.com/v2p`, `pi.reddit.com`, `alb.reddit.com`, `/svc/shreddit/events` and `client-errors`, and calls for content other than the target.
3. **Export as HAR** to a folder outside `Houston/`.
4. **Import the whole scenario in one go**, GraphQL and legacy together. IDs are replaced per import, so a call imported separately later gets different fake IDs. To add a call afterwards, export everything again and re-import over the old folder.
   ```bash
   python3 tools/scrub/scrub.py import <har> --scenario <name> --source <source> --date <YYYY-MM-DD> \
       --account-type <type> --out fixtures/
   python3 tools/scrub/scrub.py check fixtures/
   ```
5. **Delete the HAR.** It holds cookies and tokens.

## Targets

Pick once and reuse for every source. Public content is fine (its text and other users are replaced on import); content in the private test subreddit keeps its text.

| Target | Use | Needs |
|---|---|---|
| Long thread | Post detail, comment paging | Several hundred comments, deep reply chains |
| Test-subreddit post set | Edge content | One of each kind listed under Edge content |
| Busy subreddit | Subreddit feed | Enough posts for 3+ pages; a stickied post |
| Small subreddit | Subreddit feed, sidebar | The private test subreddit works |
| Active user | User pages | Both posts and comments, a few pages of each |
| Search term | Search | A term with posts, communities and users in the results |

## Scenarios

### launch

Signed-in start-up: account and unread counts. The first home feed page is imported as `home-feed`.

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Force-quit, then open the app | Force-quit, then open Apollo |
| 2 | Wait for the home feed to load; don't scroll | Same |
| 3 | Open the community list (the subscriptions drawer); wait | Same (the subreddits tab) |

Keep: `GetAccount`, `BadgeCountsV2`, and whichever operation lists subscriptions. Apollo: `me.json`, `/subreddits/mine/*`, `prefs`.

Captured: `launch/ios-2026.46.0-2026-11-24` (opening on Following, then the community drawer). What it showed:
- `GetAccount` takes only `environment: "PRODUCTION"` and `includeIsActionNeeded: true`.
- `CommunityDrawerItemsV2` is the community list: one call (`pageSize: 1000`, a page cursor per list) returning subscribed subreddits, moderated subreddits, followed users and recently visited subreddits (`recentlyVisitedSubredditIds` is sent by the app; the replay sends it empty). Its subscribed list matched Apollo's `/subreddits/mine/subscriber.json` (same 5 subreddits, different order), so it backs `subscriber.json` and `moderator.json`.

Note: the `launch` replay reads `/api/me.json`; `/api/v1/me` itself is in `me` below.

### me

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Open the app; wait for the home feed | Force-quit, then open Apollo (API-Key-Free); wait for the home feed |

Needs unread mail on the alt, so `has_mail` is `true`. Keep: `GetAccount`. Apollo: `/api/v1/me` and one of the tweak's `/api/me.json` session probes.

Captured: `me/ios-2026.46.0-2026-11-26`, with two unread inbox items. What it showed:
- Apollo sends `GET /api/v1/me?api_type=json&raw_json=1`, which goes to www with the session cookie. The reply is HTTP 200 with only `features` (flags and growth experiments) and no account fields (`expected/api-v1-me.json`).
- `/api/me.json` on www returns the full account wrapped as `{kind: "t2", data: {…}}` (`expected/api-me.json`).
- `GetAccount`'s `identity.inbox.unreadCount: 2` against legacy `has_mail: true`, `inbox_count: 2`; `modMail.isUnread: false` against `has_mod_mail: false`; karma, `isModerator` and `isEmailVerified` match `link_karma`/`comment_karma`, `is_mod` and `has_verified_email`.
- `identity.phoneNumber.__typename` reads `[redacted]` (the scrubber's phone rule matches the parent key); `number` and `code` are null.

### post-detail

The post and its comments: first page, paging at the bottom, and a collapsed reply chain.

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Open the long thread (from search or a link, not a feed, to keep feed calls out) | Same |
| 2 | Scroll to the bottom until new comments load automatically **once**, then stop | Scroll to the bottom and tap "load more comments" **once** |
| 3 | Scroll back up, tap one "(N) more replies" button on a deep chain | Tap "continue this thread" (or the "more replies" row) on the same chain |
| 4 | — | In a browser signed in as the alt, load `https://www.reddit.com/api/info.json?id=t3_<post id>` |

Keep: `PostInfoById`, `PostDetailComponents`, `PostInfoByIdComments` (every call for the target). Apollo: `comments/<id>.json`, `morechildren.json`, `api/info.json`, the author's `about.json`.

Captured: `post-detail/ios-2026.46.0-2026-11-24`, with Best on both (Apollo `sort=best`; the app's paging calls send `CONFIDENCE`, its first-page calls no `sort`). The replay sends Apollo's two `morechildren` calls as GET on www instead of POST on oauth.

Resolved, no longer to capture: **a focused read of a reply.** It was listed here as a prerequisite for the comment and inbox endpoints. Replays answered it without a hand capture: Android's `PostComments` with `count` and `maxDepth: 10` (`focused-diag-maxdepth`, `focused-followup-android`), the iOS lookup at a small `count` (`focused-count-ios`), and the app's own inbox lookup (`inbox-open-reply`).

### android-comments-shape

Replay only: Android's `PostComments` (request template `catalog/android-2026.46.0/PostComments.request.json`) with the desktop-web token, on the long thread and on the edge video post (chains deeper than 10), to learn its reply shape and what `count`, `maxDepth` and `truncate` do. No legacy steps. Source folder `replay-android-web`.

Captured: `android-comments-shape/replay-android-web` (2026-11-26, 8 calls). What it showed:
- **Same shape as iOS.** The reply root is `postInfoById.commentForest`, with `trees[]` entries holding `depth`, `parentId`, `childCount` and either `node` or `more` (`count`, `cursor`, plus a new `isTooDeepForCount`). `pageInfo` has `commentCount` and `hasNextPage` but **no `endCursor`**: the rest of a thread is reached through its trailing depth-0 `commenttree:…::0:ex:…` stub. The post node is partial (`id`, `title`, `commentCount`, `isLocked`, `isNsfw`, `subreddit`), as on iOS.
- **`count` unset gets whole threads.** The long thread (270 comments): 268 comments and 2 stubs in one call, `hasNextPage: false` (717 KB). `count: 200`: 200 comments, 5 stubs, `hasNextPage: true`. The video post (2,745 comments): 929 comments, 217 stubs, a top-level stub of 1,207 (2.2 MB).
- **`maxDepth`:** unset and 10 gave identical replies (comments to depth 9, stubs at 10). `maxDepth: 3` gave comments to depth 2 and stubs at depth 3. So unset means 10.
- **`truncate: 8`** gave an 8-comment preview on both threads; unset is the full tree.
- **Deep stubs** at depth 10 are `commenttree:…::10:d1:t1_<parent>` cursors (13 on the video post), not iOS's `deep_comment:` form; their `parentId` is the depth-9 comment.
- **A reply-chain load-more** (`after` = a depth-1 stub's cursor) returned its comment at depth 0, with the right `parentId`: depths restart below the stub, as with the iOS operation and the web token.
- **Tombstones:** all 41 `DeletedComment`s returned had replies; reply-less ones are left out, as on iOS.
- **Comment nodes** match iOS's except: the author's name is `authorInfo.name` (there's no `displayName`; `DeletedRedditor` has `name: "[deleted]"`, `id: "t2_0"`), and `commentPrivateInfo`, `isOwnComment`, `commentStats`, `isGildable`, `tombstone` and `annotations` are absent; `languageCode` and `content.typeHint` are extra.

### comment-sorts-android

Replay only: Android's `PostComments` on the long thread with each `sortType`, and Apollo's legacy `/comments/<post>.json?sort=` for each legacy sort. `LIVE` and `RANDOM` weren't sent: they have no legacy counterpart, and a refused enum stops a run.

Captured: `comment-sorts-android/replay-android-web` (2026-11-26, 6 GraphQL and 6 legacy calls). **Every sort matches legacy:** `CONFIDENCE` = `best`, `TOP` = `top`, `NEW` = `new`, `CONTROVERSIAL` = `controversial`, `OLD` = `old`, `QA` = `qa`. For each, the first 10 top-level comments are identical, and every comment both replies hold (91 to 99, legacy being limited to `limit=100`) is in the same depth-first order. Android returned all 268 comments of the thread for every sort.

### focused-android

Replay only: Android's `PostComments` with `focusedCommentContext: {commentId}` on a top-level comment, a depth-2 reply and a depth-9 reply of the long thread, each with `numParents` 3 and 0, plus Apollo's legacy single-thread reads (`context=3` for each, `context=8` for the depth-9 reply).

Captured: `focused-android/replay-android-web` (2026-11-26, 6 GraphQL and 4 legacy calls). What it showed:
- **Every focused `PostComments` call failed**, the top-level one included: `errors: [{message: "Dependency failure", path: ["postInfoById", "commentForest"], extensions: {code: "DEPENDENCY_FAILURE"}}]`, with the post's fields returned and `commentForest: null`. The same input shape (`{commentId}`) works on the iOS `PostInfoByIdComments` for a top-level comment (`edge-deleted-comment`), so either Android's `FocusedCommentContext` needs other fields, the focused form needs other variables (`count`, `maxDepth`, `callerContext`), or the web token can't use it on this operation. Not settled.
- **Legacy's single-thread reads** (`expected/`): one top-level entry, then the focused comment's ancestors one per level (up to `context` of them), the focused comment, and its replies, with depths **renumbered from 0** at the first ancestor shown. For the depth-9 reply, `context=3` shows depths 0–4 and `context=8` depths 0–9.

### focused-diag-count, focused-diag-maxdepth

Replay only: diagnostics after `focused-android` failed. Android's `PostComments` focused on the long thread's depth-2 reply with `numParents: 3`, plus the legacy `context=3` read of the same reply, one call each, run in order and stopped once one worked.

Captured: both `replay-android-web` (2026-11-26, 2 GraphQL and 2 legacy calls). What they showed:
- `focused-diag-count` (`count: 200`): the same `DEPENDENCY_FAILURE` on `commentForest`.
- **`focused-diag-maxdepth` (`count: 200` and `maxDepth: 10`) works.** So the focused form needs both set, and fails with either missing (`count` alone fails; the earlier calls had neither).
- **It returns the ancestors.** `trees` starts with the focused comment's chain: its ancestors (here both, at depths 0 and 1; `numParents` 3 was more than the reply has), the focused comment at its **absolute** depth (2), then a `MoreComments` stub under it (`count: 2`, a `::3:d1:` cursor) instead of its replies, then the stubs for the chain's other branches. **After that block, the rest of the thread follows** (62 top-level entries, 190 comments, `hasNextPage: true`), unlike iOS's focused read of a top-level comment, which returned only a few top-level comments.
- **Legacy** (`expected/`): the two ancestors and the focused comment, then the focused comment's two replies inline, depths 0–4, parent IDs the same as GraphQL's.
- Not shown: whether `numParents` caps the ancestors for a deeper reply (the depth-9 case), and what `numParents: 0` does.

### focused-followup-android

Replay only: Android's `PostComments` in its working focused form (`count: 200`, `maxDepth: 10`) on the long thread's depth-9 reply, with `numParents` 3, 8 and 0, then a load-more on the focused comment's reply stub, plus the legacy `context=3` and `context=8` reads of the same reply.

Captured: `focused-followup-android/replay-android-web` (2026-11-26, 4 GraphQL and 2 legacy calls). What it showed:
- **`numParents` is ignored.** 3, 8 and 0 gave identical replies: the full chain from the top-level ancestor (depth 0) down to the focused comment (depth 9), all at absolute depths, then a `::10:d1:` stub for the focused comment's reply, then `::<n>:ex:` stubs for the chain's other branches, then the rest of the thread (199 entries in all).
- **Legacy crops and renumbers.** `context=3` shows the last 3 ancestors, the focused comment and its reply at depths 0–4; `context=8`, the last 8 ancestors at depths 0–9. The first ancestor shown keeps its real `parent_id` (an ancestor that isn't shown). Legacy shows no stubs for the chain's other branches.
- **The load-more** (`after` = the focused comment's `::10:d1:` stub cursor) returned exactly the one reply legacy shows inline (same comment), at depth 0 below the stub with the focused comment as its `parentId`.

### focused-count-ios, focused-count-android

Replay only: what an inbox comment lookup costs. Both focused on the long thread's depth-9 reply with a small `count` (1, then 5). iOS `PostInfoByIdComments` uses the variables the Reddit app sent when opening a reply notification (`numParents: 3`, `maxDepth: 10`, `sort: CONFIDENCE`, `callerContext: {referrer: INBOX}`), with `count` changed. Android `PostComments` uses `maxDepth: 10` and `numParents: 3`.

Captured: `focused-count-ios/replay-desktop-web` and `focused-count-android/replay-android-web` (2026-11-26, 2 GraphQL calls each). What they showed:
- **A small `count` cuts both down, and the ancestors don't count against it.** `count` 1 and 5 gave identical replies on each operation.
- **iOS:** 5 entries (16 KB): **2** ancestors, the focused comment, a stub for its reply and one stub for a sibling branch. No rest of the thread. Depths are **relative to the focused comment**: the ancestors are at −2 and −1, the focused comment at 0 and its reply stub at 1. `numParents: 3` gave 2 ancestors, where legacy's `context=3` shows 3.
- **Android:** 17 entries (38 KB): all 9 ancestors at absolute depths 0–8 (`numParents` is ignored), the focused comment at 9, its reply stub, the chain's side-branch stubs, then one more top-level comment and a stub (`hasNextPage: true`). With `count: 200` the same read was about 199 entries.

### search-android-subreddit

Replay only: `SearchPosts` restricted to the busy subreddit with the `subreddit_names` filter (what the Reddit iOS app sends when searching inside a subreddit, with the query untouched), sorted new and by relevance; the same search sorted new with `subreddit:<sub>` in the query instead; legacy `/r/<sub>/search.json?restrict_sr=1` sorted new and by relevance.

Captured: `search-android-subreddit/replay-android-web` (2026-11-26, 3 GraphQL and 2 legacy calls). What it showed:
- **The filter works.** Sorted new: the same 25 posts in the same order as legacy, and as the `subreddit:` form. By relevance: 23 of 25 shared with legacy, in order, the first 9 identical. Every post was from that subreddit.
- The reply echoes `subreddit_names` in `appliedState.filters` and `feedMetadata.appliedFilters`; the `subreddit:` form doesn't show there.

### search-android

Replay only: Android's `SearchPosts` (template `catalog/android-2026.46.0/SearchPosts.request.json`, `productSurface: "search"`, `pageSize: 25`) against legacy `/search.json` on the `search` scenario's query. Sort, time range and safe search are sent as `filters`, using the keys and values the reply's own `search.dynamic.modifiers` lists. Steps: relevance and new, two pages each; hot, top, comments; top with `time_range` week and all; a `subreddit:<busy subreddit>` query sorted new; `safe_search` on and off; `FeedPostDetailsByIds` for relevance page 1. Legacy: the same sorts and pages, `/r/<busy subreddit>/search.json?restrict_sr=1&sort=new`, and relevance with `include_over_18=on`.

Captured: `search-android/replay-android-web` (2026-11-26, 13 GraphQL and 11 legacy calls). What it showed:
- **Every call returned 25 posts**, `hasNextPage: true`. The cursor is the base64 of the last result's index (`MjQ=`, `NDk=`); page 2 shared nothing with page 1.
- **Order against legacy:** relevance page 1, new pages 1 and 2, hot and top-week were identical (25 of 25, in order). Top and comments shared 23 of 25, the shared ones in order. Top with `time_range: all` equalled top without it, as on legacy. Relevance page 2 was offset: Android's first 8 are in neither legacy page, its items 9–25 are legacy's items 1–17.
- **Applied state:** `feedMetadata.appliedSort` is `null` (relevance), `timestamp` (new), `hot`, `upvotes` (top) or `comments`; `appliedFilters` gives `time_range` and `nsfw`.
- **Restrict:** `subreddit:<name>` in the query gave the same 25 posts as legacy `restrict_sr=1`, all from that subreddit.
- **NSFW:** `safe_search` on, off and unset gave identical relevance results, the same as legacy with `include_over_18=on`; none of them held an NSFW post, so the filter's effect isn't shown.
- **Post node:** Android's post fragment, close to `FeedPostDetailsByIds`' node for the same 25 posts, but with `postTitle` for `title`, `authorInfo.name` for `displayName`, and no `isOriginalContent`, `authorOnlyInfo`, `media.previewMediaId`, sized `richtextMedia` renditions or `playbackMp4s`.

### api-info-batch-size

Replay only: how big a `FeedPostDetailsByIds` batch the web token accepts. Legacy `/r/<busy subreddit>/new.json?limit=100` supplies 100 public post IDs; then one batch of the first 25 and one of all 100, with the variables of `api-info/ios-2026.46.0-2026-11-24/01` and only `ids` changed.

Captured: `api-info-batch-size/replay-desktop-web` (2026-11-26, 2 GraphQL calls and 1 legacy call). What it showed:
- **Both batches succeeded:** HTTP 200, no `errors`. 25 IDs gave 25 `SubredditPost`s (512 KB); 100 gave 100 (2.2 MB).
- **Request order is kept**, and there were no `null` elements. No missing, deleted or removed IDs were in the batches, so their handling isn't shown.
- **Each batch is one call** against the rate limit, whatever its size.

### count-check-android, tombstone-flag-android

Replay only, for the third spec review: Android's `PostComments` on the long thread with `count` 100 and 300, against legacy `limit=100`; the long thread's depth-2 reply focused (`count: 200`, `maxDepth: 10`, `numParents: 3`) and a load-more on its reply stub; its top-level comment focused the same way, with legacy `context=3`; and the edge post's reply-less deleted comment focused, with `includeCommentTombstone: true`. `tombstone-flag-android` repeats the depth-2 focus with the flag and the deleted focus without it.

Captured: `count-check-android/replay-android-web` (2026-11-26, 6 GraphQL and 2 legacy calls) and `tombstone-flag-android/replay-android-web` (2 GraphQL calls). What they showed:
- **`count` is honoured up to 200 and capped there.** `count: 100`: 100 comments, 12 stubs (the last a top-level stub of 122), `hasNextPage: true`, 278 KB. `count: 300`: 200 comments and 5 stubs, as `count: 200`.
- **Against legacy `limit=100`:** legacy held 96 comments (62 top-level), Android 100 (44 top-level). The first 10 top-level comments are the same, in the same order; 72 of legacy's 96 are in Android's page.
- **Depth-2 focus:** the chain (depths 0–2), a `::3:d1:` stub of 2 for its replies, two side-branch stubs, then the rest of the thread (197 entries). The load-more on the stub returned 2 comments, the reply and its own reply, at depths 0 and 1 with the right `parentId`s and no stubs. Their `createdAt` equals legacy's `created_utc` for the two comments `focused-diag-maxdepth`'s legacy `context=3` read shows at depths 3 and 4.
- **Top-level focus:** the focused comment first, then a `::1:d1:` stub of 1 for its reply, then the rest of the thread; no side-branch stubs. Legacy `context=3` shows the comment at depth 0 and its reply at depth 1.
- **Deleted focus:** a `DeletedComment` first at depth 0, without `id` and with no replies, then the post's 5 live comments; the same with and without `includeCommentTombstone`. A plain thread read of the post leaves it out (`edge-android/replay-android-web/14`). The removed comment on the same post isn't in either reply.
- **`includeCommentTombstone` on a live focus** only added `tombstone: null` to every `Comment`; the entries were the same.

### comment-lookup-android

Replay only: is there an operation that answers `/api/info.json` for comment (`t1_`) IDs, as Apollo's Inbox sends for the parents of reply messages? Android operations that take comment IDs (templates in `catalog/android-2026.46.0/`), against legacy `/api/info.json` for the same four comments: the long thread's top-level comment and depth-2 reply, the edited comment and the deleted one. `CommentMediaDetails` and `TranslationsComments` get all four; `LinkedCommentInfoById` and `GetModActionComment` get the depth-2 reply.

Captured: `comment-lookup-android/replay-android-web` (2026-11-27, 5 GraphQL and 1 legacy call; `TranslationsComments` twice, the second time with `includeCommentsHtmlField: true`). What it showed:
- **Two batch lookups exist,** both under `commentsByIds`, one entry per ID in the order sent. The deleted comment comes back as `DeletedComment` (with its `id` from `CommentMediaDetails`, without one from `TranslationsComments`).
  - `CommentMediaDetails`: `id`, `authorInfo.displayName`, `isRemoved`, `content.richtextMedia`.
  - `TranslationsComments`: `id`, `content.markdown`, `content.richtext`, `content.html` (null), `translationInfo`, `isTranslatable`, `postInfo.id`.
- **Two single lookups,** both under `commentById`, taking only the comment ID (no post ID):
  - `LinkedCommentInfoById`: `id`, `score`, `isRemoved`, `authorInfo` (`id`, `displayName`, `icon`), `content` (`preview`, `richtext`, `richtextMedia`), `postInfo` (`id`, `title`, `createdAt`, `subreddit.prefixedName`, `subreddit.type`).
  - `GetModActionComment`: `id`, `permalink`, `distinguishedAs`, `isLocked`, `isSaved`, `isStickied`, `authorInfo` (`id`, `displayName`, `isBlocked`), `moderationInfo` (null for a non-moderator).
- **None carries a whole legacy comment.** Legacy's reply has 69 keys per comment. No operation here returns the comment's `createdAt`, `parentId`, edit state or author flair, and the batch ones have no `score`. Together the two batch lookups give body, author name, post ID and removed or deleted state for a whole batch; the comment's parent and creation time still need a per-comment read (`PostComments` with `focusedCommentContext`, now possible because `TranslationsComments` gives the post ID).
- **Enough for Apollo's Inbox lookup.** Apollo reads only `name` (to match the parent to its message) and `body_html` (a one-line quoted snippet in the reply's title) from the parents, and drops `t3_` parents. `TranslationsComments` alone has both, except that `content.html` is always null: with every flag at its default, and also with its one flag, `includeCommentsHtmlField: true` (step 3), for all four comments. So `body_html` has to come from `markdown` or `richtext`. Other `/api/info.json` callers of `t1_` IDs, such as the tweak's, read more.

### subreddit-lookup

Replay only: can GraphQL answer `/api/info.json` for subreddits? Legacy `/api/info.json?sr_name=…` and `?id=t5_…` (the forms the tweak's icon refresh and Apollo's icon fetches send) for the busy, small and highlights subreddits, against Android `SubredditsInfoByIds` and `GetSubredditListByIds` (templates in `catalog/android-2026.46.0/`, by ID) and the iOS app's `SubredditsForNames` (by name, variables from `subreddit-feed-sorts`).

Captured: `subreddit-lookup/replay-android-web` (2026-11-27, 3 GraphQL and 2 legacy calls). What it showed:
- **All three answer, in the order sent.** Both by-ID operations reply under `subredditsInfoByIds`, `SubredditsForNames` under `subredditsInfoByNames`, one entry per subreddit, the same order as legacy's.
  - `SubredditsInfoByIds`: `id`, `name`, `title`, `description.preview`, `subscribersCount`, `communityStats.weeklyActiveUsersCount`, `isSubscribed`, `styles` (`icon`, `legacyIcon.url`, `primaryColor`, `legacyPrimaryColor`).
  - `GetSubredditListByIds`: `id`, `name`, `prefixedName`, `title`, `publicDescriptionText`, `subscribersCount`, `taxonomy.generatedDescription`, `styles` (`icon`, `legacyIcon.url`, `primaryColor`).
  - `SubredditsForNames`: about 55 fields, including `styles` with the same four plus banner fields.
- **Against legacy (98 keys per subreddit):** `name` = `display_name`; `subscribersCount` = `subscribers`; `styles.legacyIcon.url` = `icon_img`; `styles.icon` is `community_icon`'s image with different resize parameters (`width`, `auto`, `frame` against legacy's `width`); `styles.primaryColor` = `primary_color` and `styles.legacyPrimaryColor` = `key_color`, except for letter case. A subreddit with no icon or colours has them empty on both sides.
- **What Apollo reads** (from Apollo's binary): from `t5_` results, only `display_name` (results are matched by lowercased name, not by ID or position), `community_icon` with `icon_img` as fallback, and `primary_color` with `key_color` as fallback. The tweak's `sr_name` icon refresh reads `community_icon` and `icon_img`. So `SubredditsInfoByIds` carries every field both read.

### subreddit-lookup-profile

Replay only: profile subreddits (`u_<name>`). A tweak build showed `SubredditsInfoByIds` returning `null` for them. Legacy `sr_name` and `t5_` id lookups for the alt account's own profile and an active user's, against the same three operations as `subreddit-lookup`.

Captured: `subreddit-lookup-profile/replay-android-web` (2026-11-27, 3 GraphQL and 2 legacy calls). What it showed:
- **No GraphQL lookup resolves a profile subreddit.** `SubredditsInfoByIds` and `GetSubredditListByIds` (by ID) and `SubredditsForNames` (by `u_<name>`) all returned `null` for both, with no errors.
- **Legacy returns both** as `t5` with `subreddit_type: "user"`, an empty `community_icon` and the user's avatar in `icon_img`, which Apollo uses as the icon.
- The APK has no operation that looks up a profile by its `t5_` ID; its profile lookups (`ProfileDetailsByName`, `ProfileDetailsByNames`, `GetUserInfoByUserName`) take usernames, which a `t5_` request doesn't carry.
- So a `null` node can't be told apart: it's either a profile subreddit (legacy has it) or a subreddit that doesn't exist (legacy leaves it out).

### post-detail-android, deep-thread-android, edge-android, big-thread-android

Replay only: checks of Android's `PostComments` against legacy on a post page, a thread with chains past depth 10, the edge posts and a thread big enough to page. Each runs Android's `PostComments` (`count` unset unless noted), next to Apollo's legacy reads:
- `post-detail-android`: the long thread, with a reply-chain load-more, the legacy thread and its two `morechildren`.
- `deep-thread-android`: the edge video post (2,745 comments, chains past depth 10), with a load-more of a depth-5 chain stub and the legacy thread plus its chain `morechildren`. The legacy top-level `morechildren` is left out: its children list made the replay's GET URL too long (HTTP 414).
- `edge-android`: the 14 edge posts, each with legacy `/comments/<post>.json`.
- `big-thread-android`: the video post's first page, then four load-mores, each on the previous page's top-level stub.

Captured: all four `replay-android-web` (2026-11-26; 23 GraphQL and 19 legacy calls, plus a first `deep-thread-android` attempt of 2 GraphQL and 3 legacy calls that stopped at the 414). What they showed:
- **The tree matches legacy wherever both have a comment.** Same parents; the same depths when they're derived from the parent chain; the same order, except swaps between siblings of near-equal Best score. Checked on the long thread (96 shared comments), the video post (99) and every edge post with comments (131). The swaps come from the server's own tie-breaking: iOS `PostInfoByIdComments` shows the same swaps against legacy on `edge-crosspost` and `edge-edited`. On the busy video post a few more siblings swapped as votes moved between the calls. Android holds far more: 268 against legacy's 96, and 929 against 99.
- **Comment fields match on all 131 shared edge comments:** author (`authorInfo.name`), body, created time, edited, distinguished, stickied, score hidden, locked, collapse reason (`MOD_REMOVED` → `DELETED`), vote, saved and flair text.
- **Tombstones:** reply-less ones are left out, as legacy does. Legacy's 8 visible tombstones on the video post are all among Android's 47, shown there as `[deleted]` or `[removed]`. **An Android `DeletedComment` has no `id`**: only `createdAt`, `isInitiallyCollapsed`, `moderationInfo` and `removedByCategory`. Its ID is its first child's `parentId`; every returned tombstone has a child, and the recovery held for all 123 in these replays. Unlike iOS's, it does have `createdAt`.
- **Depth and stubs:** comments reach depth 9, with deep stubs at 10 (`commenttree:…::10:d1:`, 13 on the video post); legacy shows `id: "_"` stubs there. A reply-chain load-more returns its comments at depth 0 below the stub, with the right `parentId`s.
- **Top-level paging** is by the trailing depth-0 `::0:ex:` stub (there's no `endCursor`). After a first page of 929 comments (2.2 MB, top-level stub count 1,207), each load-more on that stub returned 139, 124, 111 and 99 comments (334 KB down to 237 KB), almost all top-level, with no repeats. The stub shrank to 667 after five calls: about 11 calls for the whole thread.

### subreddit-feed

The small subreddit on the app's default sort, with its sidebar.

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Open the small subreddit (search for it, don't come from the home feed) | Same |
| 2 | Wait for the first page | Same |
| 3 | Scroll until the second page loads, then stop | Same |

Keep: `SubredditFeedSdui`, `FeedPostDetailsByIds`, `SubredditsForNames`, `FetchStructuredStyleAndWidgets` (sidebar), `GetModerators`, `GetCommunityHighlights`, `SubredditTaxonomyTopics`. Apollo: `/r/<sub>/best.json` (both pages), `about.json`.

Captured: `subreddit-feed/ios-2026.46.0-2026-11-24`. The app's default subreddit sort is `BEST`.

### subreddit-feed-sorts

The busy subreddit: two pages of Hot, then New and Top for the week. Ads show up here, which the test subreddit doesn't have.

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Open the busy subreddit (search for it, don't come from the home feed) | Same |
| 2 | Switch the sort to Hot; wait | Same |
| 3 | Scroll until the second page loads, then stop | Same |
| 4 | Switch the sort to New; wait | Same |
| 5 | Switch the sort to Top → This Week; wait | Same |

Keep: the same operations as `subreddit-feed`. Leave out the `PostInfoByIdComments` calls the app makes while you scroll: it prefetches comments for posts on screen. Apollo: `/r/<sub>/hot.json` (both pages), `new.json`, `top.json?t=week`, `about.json`.

Captured: `subreddit-feed-sorts/ios-2026.46.0-2026-11-24` (Reddit app only; the replay fetches Apollo's legacy replies). What it showed:
- `sort` is `BEST`, `HOT`, `NEW` or `TOP`; Top's range is a separate `time` variable (`ALL`, `WEEK`, …). Switching to Top first fires a call with no `time`, then one with the range.
- Page 2 adds `after` (the base64 fullname cursor) and sets `adContextInput.distance` (an ad setting); there's no top-level `distance` in the app's requests.
- Ad units have a plain `t3_<id>` `groupId`, but their base64 unit `id` decodes to `t3_<id>-<uuid>`, and their first cell is an `AdMetadataCell`. A `FeedPostDetailsByIds` batch containing an ID of the `-<uuid>` form was rejected while capturing (observed, not kept as a fixture), so only plain post IDs go in.

### home-feed, following-feed, popular-feed

The three tabs at the top of the Reddit app's home screen.

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | From a started app, on For You, wait for the first page | Same, on the front page |
| 2 | Scroll until the second page loads, then stop | Same |
| 3 | Switch to Following; wait | — (the front page is the closest match) |
| 4 | Switch to Popular; wait, then scroll until the second page loads | Open r/popular; same |

| Scenario | Operation | Reply root | Apollo |
|---|---|---|---|
| `home-feed` | `HomeFeedSdui` | `homeV3` | `best.json`, both pages |
| `following-feed` | `FollowingFeed` | `homeV3` | `best.json`, both pages (closest match; see below) |
| `popular-feed` | `PopularFeedSdui` | `popularV3` | `/r/popular/hot.json`, both pages |

Keep the feed operation and `FeedPostDetailsByIds` for each tab; leave out the comment and post prefetches.

Captured: all three, `ios-2026.46.0-2026-11-24`. What they showed:
- All three take the subreddit feed's variables minus `subredditName`, with `sort: "BEST"`; page 2 adds `after`.
- `filterPosts` lists posts the app has already shown (about 50, even on page 1), so the server leaves them out. The replays send it empty.
- Feeds mix post cells with other units: `PostCarousel` (video carousel) on Home; `PostPreviewComponent` and `CarouselCommunityRecommendationsFeedUnit` on Following.
- **Home (For You) isn't Apollo's front page.** It's recommendation-driven: each post has a `recommendationContext` (`typeIdentifier` such as `user_post_cold_start_two_tower`, `global_good_visits`, `personalized_trending`, plus `isSubscribed`), and only 1 of about 63 captured posts was from a subscribed subreddit. `MetadataCell.isRecommended` was `false` on all of them.
- **Following is the closest match to the front page.** With the alt subscribed to busy subreddits, every non-ad post in it came from a subscribed subreddit, and it pages (`hasNextPage: true`); with only quiet subscriptions it's empty. The order isn't `best.json`'s: some posts carry `typeIdentifier: subscribed_personalized_sort`, and in the replay it left out the quieter subscriptions (TestSubreddit, ApolloReborn) that `best.json` included. Whether that's ranking or a recency cutoff is still open.

### user, user-self

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Open the active user's profile (search for them) | Same |
| 2 | Wait for the posts tab; scroll until the second page loads | Same, on Overview |
| 3 | Open the Comments tab; scroll until two more pages load | Same |
| 4 | Open your own profile; wait, then open Comments | Same |

Import the other user as `user` and your own profile as `user-self`. Keep: `GetRedditorByNameApollo` (the header), `ProfileFeedSdui` and its `FeedPostDetailsByIds`, `UserComments`, `UserTrophies`, `UserPublicTrophies`. Leave out `GetProfilePostFlairTemplates`, `GetActiveSubreddits`, `ProfileImageByName` and achievements. Apollo: `/user/<name>/about.json`, `overview.json`, `submitted.json`, `comments.json`, `/api/v1/user/<name>/trophies`.

Captured: both, `ios-2026.46.0-2026-11-24` (Reddit app only; the replays fetch Apollo's legacy replies). What they showed:
- Posts come from `ProfileFeedSdui` (`username`, `sort: "NEW"`, `after`; reply root `profileFeed`, the same cell structure as the other feeds) and comments from `UserComments` (`name`, `sort: "NEW"`, `range: "ALL"`, `after`; reply root `redditorInfoByName.comments`, each comment with its `postInfo`).
- **There's no overview operation.** Apollo's default tab, `overview.json`, mixes posts and comments; Houston has to merge the two lists by date and carry both cursors behind one legacy `after`. In both replays, merging `ProfileFeedSdui` (New) and `UserComments` (New) by `createdAt` reproduced `overview.json`'s first page exactly, same items in the same order.
- Apollo's trophies read (`/api/v1/user/<name>/trophies`) returns 403 to cookie requests on both www and oauth.reddit.com, so the replays don't fetch it; for API-Key-Free accounts, `UserTrophies` is the only source.
- The header is `GetRedditorByNameApollo` (`name`, `includeProfile`, `includeEntities`).

### search

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Search the term; wait for the default (All) results, then scroll once | Same |
| 2 | Open Posts; scroll until three more pages load | Same |
| 3 | Open Communities, Media, Comments and People in turn | Same where Apollo has the tab |
| 4 | Back on Posts, change the sort to New | Same |

Keep every `SearchDynamic` call; leave out `SearchDynamicTypeahead` (typing) and `SyncSearchHistory`. Apollo: `/search.json` (each type and sort), `/subreddits/search.json`, `/users/search.json`.

Captured: `search/ios-2026.46.0-2026-11-24` (Reddit app only; the replay fetches Apollo's legacy replies). What it showed:
- Every tab is the same operation, `SearchDynamic`, with `query`. The tab is `searchComponentOptions` `pane` (`""`/`all`, `posts`, `communities`, `media`, `comments`, `people`); the sort is `filters` `sort` (e.g. `NEW`); Media adds `filters` `post_types: image,gif,video,gallery`. Both are key/value lists, not named variables.
- Paging: `search.dynamic.components.main.pageInfo.endCursor` goes back as the `after` entry in `searchComponentOptions`. The cursor is opaque base64 JSON (result counts per pipeline), not a post ID, so Apollo's `after=t3_…` can't be converted; Houston has to keep the cursor itself.
- Replies are `search.dynamic.components.main.edges[]`: `SearchListComponent` (or `SearchGridComponent` for Media) with children `SearchPost`, `SearchCrosspost`, `SearchCommunity`, `SearchMediaPost`, `SearchComment` or `SearchAuthor`, plus extras such as `SearchQuerySuggestion` and `SearchContributorInspirationPrompt`. A `SearchPost` carries the post inline (title, author, subreddit, score, comment count, media, flair), but with fewer fields than a legacy listing, so a `FeedPostDetailsByIds` lookup may still be needed.
- The replay (desktop-web token) gave the same structure, but posts sometimes come as `SearchPostWithContentPreview` instead of `SearchPost`. Compared with Apollo's legacy searches:
  - **Pages are small: 7 posts per page**, against 25 per legacy page, and no variable for page size has been seen. One legacy page would cost about 4 GraphQL calls.
  - Sorted New, the results match: the first 5 posts were identical and in the same order. Sorted by relevance, they barely overlap (2 of 25), so the default sort is a different ranking.
  - Communities and People came back in the same order as `subreddits/search.json` and `users/search.json`.
  - Apollo's legacy searches all hit the block page on www and only worked on oauth.reddit.com.

### inbox

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Force-quit and open the app; open the inbox and pull to refresh | Same |
| 2 | Open Messages / Chats; wait | Same (Messages) |
| 3 | Open one conversation | Same |

Needs comment replies and mentions on the alt first (they're what fills the notification feed), plus a few messages. Proxyman's SSL proxying must also cover `matrix.redditspace.com`. Keep: `GetInboxNotificationFeedV2`, `BadgeCountsV2`. Apollo: `/message/inbox.json`, `unread.json`, `messages.json`.

Captured: `inbox/ios-2026.46.0-2026-11-24`, with a username mention, a comment reply, a post reply and a reminder. What it showed:
- Notifications are GraphQL: `GetInboxNotificationFeedV2` (`pageSize: 20`, `includeAnnouncement`), each item an `InboxNotificationV2` with a context type (`messageType`), `viewedAt` and a page cursor. Opening the inbox also sends `UpdateInboxActivitySeenStateV2`.
- Each reply notification has a `context` (`CommentInboxNotificationContext` with `messageType: COMMENT_REPLY`, or `PostInboxNotificationContext` with `POST_REPLY`; non-reply types such as `GAMIFICATION_REMINDER` use `BasicInboxNotificationContext`), the reply's `comment.id` and its `parent`, a `body` preview, `sentAt`, `readAt` (null while unread) and a `deeplinkUrl` to the comment. The replay's legacy `/message/inbox.json` and `unread.json` held the same two replies with the same comment IDs (`type: comment_reply` / `post_reply`, `new: true`), so the mapping is `messageType` → `type`, `readAt == null` → `new`, with non-reply types left out.
- A username mention (`messageType: USERNAME_MENTION`, `icon: REDDITOR`) uses the plain `BasicInboxNotificationContext` with `comment: null`: its post and comment IDs appear only in `deeplinkUrl` (`/r/<sub>/comments/<post>/<slug>/<comment>/`), so Houston has to parse them out of the URL. Legacy calls it `type: username_mention`.
- A legacy inbox item also needs `author`, the full `body`, `link_title`, `subreddit`, `parent_id`, `context` and `num_comments`, which the notification doesn't carry: Houston needs a second lookup for each reply. Which operation fetches comments by ID in a batch is still open.
- **Messages aren't GraphQL.** Chats and messages go to Reddit's chat server, `matrix.redditspace.com`, over the standard Matrix client API (`/_matrix/client/r0/sync`, `/rooms/<id>/members`, …), authenticated with the same kind of access token as the app's GraphQL calls. The app keeps its history on the device, so after a restart it only runs an incremental, streaming `/sync?since=…` and opening a conversation only fetches its members: message contents don't show up in a capture without signing out first. The chat calls aren't imported; the scrubber doesn't handle Matrix yet.
- Apollo's legacy `messages.json` and `sent.json` returned empty lists for the alt, though it has chat conversations: chats never reach the legacy message API. Showing them in Apollo would be a new direct operation over the chat protocol, not a translation.

### inbox-open-reply

| Step | Reddit iOS app | Apollo |
|---|---|---|
| 1 | Open the inbox and tap an unread "replied to your comment" notification; wait for the thread | — |

Keep: `GetInboxNotificationFeedV2`, `UpdateInboxActivitySeenStateV2`, `MarkNotificationAsRead`, and the target post's `PostInfoById`, `PostDetailComponents` and focused `PostInfoByIdComments`. Leave out `PdpCommentsAds`, `GetRedditUsersByIds`, `BlockedRedditors` and the feed's unfocused `PostInfoByIdComments` prefetch.

Captured: `inbox-open-reply/ios-2026.46.0-2026-11-26`, opening the comment reply in a feed that also holds a mention, a post reply and two gamification items, all unread. What it showed:
- **The lookup is a focused `PostInfoByIdComments`:** `focusedCommentContext: {commentId}`, `numParents: 3`, `count: 200`, `maxDepth: 10`, `sort: CONFIDENCE`, `callerContext: {referrer: INBOX}`. It returned the reply's parent (depth 0), the reply itself (depth 1, its `parentId` the parent), then the thread's other three top-level comments. The thread is small, so this capture doesn't show how far `count: 200` reaches; `focused-count-ios` shows `count: 1` cuts the reply down to the chain.
- **Marking read is `MarkNotificationAsRead`** with `{input: {notificationId}}`, the notification's `id` from the feed, sent when the item is opened; it replies `ok: true`. Opening the inbox first sent `UpdateInboxActivitySeenStateV2` (`{lastSentAt}`), which is "seen", not "read". This is the call `mark=true` in `message-inbox.md` was missing.
- Notification IDs are server UUIDs and aren't replaced by the scrubber, as in `inbox/` (the same notifications appear in both).
- No Apollo side in the capture; the replay adds it (below).

Replayed: `inbox-open-reply/replay-desktop-web` (2026-11-26, with the user's go-ahead for its one write). It sends the notification feed, `MarkNotificationAsRead` once on the comment-reply notification (already read, so it changed nothing), the focused lookup and `PostInfoById`, then Apollo's `/message/inbox.json?mark=false` and the legacy `context=3` read of the reply. It leaves out `UpdateInboxActivitySeenStateV2` (also a write) and `PostDetailComponents`. What it showed:
- **`MarkNotificationAsRead` works with the desktop-web token:** `{markNotificationAsRead: {ok: true, errors: null}}`.
- **The lookup's chain matches legacy's single-thread read:** the parent (depth 0, `parentId` null) then the reply (depth 1, `parentId` the parent), with the same IDs and authors as legacy's `context=3` reply. The lookup then lists the thread's three other top-level comments, which legacy doesn't show (dropped when rendering).
- **Depths aren't the same convention in every iOS focused read.** Here, with `count: 200`, they're absolute (parent 0, reply 1). In `focused-count-ios`, with `count: 1` on a depth-9 reply, they were relative to the focused comment (−2, −1, 0). Derive depths from the parent chain, as `spec/endpoints/morechildren.md` already does.
- **Legacy and GraphQL read states are separate.** After the notification was marked read (`readAt` set in the feed), legacy `inbox.json` still listed the reply with `new: true`, as it did the unread mention and post reply. Legacy's `new` doesn't follow GraphQL's read state.

### edge-content

One capture per item, all in the private test subreddit (or a public example where the test subreddit can't have it). Use the post-detail steps without paging.

- Deleted comment and removed comment (removed as a moderator)
- Deleted post and removed post
- Edited post and edited comment
- NSFW post, spoiler post, flaired post, stickied post, locked post
- Image post, gallery, video, link post, crosspost, poll
- Quarantined subreddit (public example; needs the opt-in)

Name each scenario `edge-<item>`, e.g. `edge-removed-comment`.

The comment items can share one post: `edge-edited` (an edited post with an edited comment), `edge-deleted-comment` and `edge-removed-comment` were all captured on the same test-subreddit post.

**Open deleted and removed comments from their own link** (the comment's permalink, or the app's URL scheme). On the post page, a deleted or removed comment with no replies isn't shown at all. Opened from its link, the app adds `focusedCommentContext: {commentId}` and `numParents: 3` to `PostInfoByIdComments`: the GraphQL form of Apollo's single-thread read, `/comments/<post>/_/<comment>.json?context=3`. Their replays (`edge-deleted-comment`, `edge-removed-comment`, defined in `tools/refresh/scenarios/edge-comment.json`) do the same.

What they showed:
- An edited post or comment has `editedAt` set; nothing else changes.
- A deleted comment is a separate `DeletedComment` type with only `id`, `isRemoved: false`, `removedByCategory: "DELETED"` and the collapse fields.
- A comment removed by a moderator stays a `Comment` with `isRemoved: true` and `removedByCategory: "MODERATOR"`; `authorInfo`, `content`, `authorFlair` and `commentStats` are `null`.
- The legacy single-thread read leaves such a comment out: with no replies, `/comments/<post>/_/<comment>.json?context=3` returns the post and an empty comment listing, while GraphQL returns the tombstone. The spec has to choose which one Houston renders.

### direct-<feature>

Direct operations: GraphQL calls that back one of the tweak's own features rather than a legacy endpoint. They have no `expected/` legacy reply; what Houston should return is defined in the feature's spec. Each one comes from the replay tool (`tools/refresh/refresh.py run direct-<feature>`), using a request already seen in a capture, so an iOS recording is only needed if the replay's reply looks different.

| Scenario | Operation | Targets | Covers |
|---|---|---|---|
| `direct-highlights` | `GetCommunityHighlights` | `highlights_subreddit` (several highlights), `small_subreddit` (one) | Community Highlights. The first replay had 4 highlights, 2 also stickied in the feed and 2 not, labelled `ANNOUNCEMENT` and `MEGATHREAD`, plus the small subreddit's single unlabelled sticky. Not yet seen: `expiresAt`, an event post (`postEventInfo`) or a Devvit post |

### writes

Later, after the read scenarios. In the private test subreddit only, on the alt.

- Upvote, downvote, remove vote
- Save and unsave a post and a comment
- Reply to a post and to a comment; edit the reply; delete it
- Submit a text post; delete it
- Vote in a poll

Name each scenario `write-<action>`. These answer whether writes accept the desktop-web token.

Captured: `write-vote`, `write-save`, `write-comment`, `write-submit` and `write-poll`, `ios-2026.46.0-2026-11-24`, all on one test-subreddit post (the poll post) and one of its comments. What they showed:
- Each write is its own mutation with an `input` object, and replies with `ok` and `errors` (plus `fieldErrors` for creates):
  - votes: `UpdatePostVoteState` with `postId`, `voteState` (`UP`, `DOWN`, `NONE`);
  - saves: `UpdatePostSaveState` with `postId`, `saveState` (`SAVED`, `NONE`), and `UpdateCommentSaveState` with `commentId`;
  - comments: `CreateComment` with `postId` (top level) or `parentId` (a reply), `UpdateComment` with `commentId`, and `DeleteComment` with `pk` (not `input`);
  - posts: `CreateSubredditPost` with `subredditName`, `title`, `discussionType: COMMENT`, `isNsfw`, `isSpoiler`, `isSendReplies`, `isCommercialCommunication` and a `correlationId` UUID; `DeletePost` with `pk`;
  - polls: `PollVote` with `postId`, `optionId` (reply root `updatePostPollVoteState`, with the poll's counts and `selectedOptionId`).
- **Comment and post bodies are sent as `content.richText`**, a rich-text JSON document, not markdown. Apollo sends markdown (`text`), so Houston needs a markdown-to-richtext conversion (decided: a converter; see `spec/richtext.md` and `spec/endpoints/comment.md`).
- `CreateComment` and `CreateSubredditPost` return the new comment or post in full (`commentInfo`, `post`), enough to render Apollo's legacy reply without another read.
- **Apollo's submit failed on the alt:** its `/api/submit` on www (cookie and modhash) returned `{"json": {"errors": [["BAD_CAPTCHA", …, "captcha"]]}}`, while the app's `CreateSubredditPost` succeeded. The user's main account (the one with no rate-limit headers) submits fine from Apollo, so the captcha depends on the account (likely age, karma or standing), not on the route alone. Apollo's other writes all worked on www (cookie and `X-Modhash`); their `expected/api-<endpoint>.json` files are Apollo's replies. Vote, save, unsave and del reply `{}`; comment and editusertext reply with old-reddit HTML in `json.data.things[].data` (`content`, `contentHTML`, plus `contentText`, `id`, `parent`, `link`). Their rate-limit headers count against a 600 budget (the website's), not the 100 of cookie `.json` reads.
- **The desktop-web token can write.** The replays (`tools/refresh/scenarios/write-*.json`, run 5 s apart on the alt) got `ok: true` for every vote, save, unsave, comment, edit, delete, submit and post delete, with the same reply shapes as the app. The submit went through on the alt, the account whose cookie `/api/submit` gets `BAD_CAPTCHA`. The poll vote replied `ok: false` with `Can't vote twice on a poll` (an `OperationError`; the alt had already voted), a business error rather than an auth one.
- **Markdown mode doesn't send markdown.** `write-markdown` (same date) is a comment and a text post written in the app's markdown editor: both still send `content.richText`, so the app converts on the device. The documents use `par`, `text` (with `f` format runs `[[flag, start, length]]`: 1 bold, 2 italic, 8 strike), `link` (`u`), `blockquote`, `list` (`o: false`) with `li`, `spoilertext` and `br`. The app's converter doesn't know code: inline code and a fenced block stayed literal text, and the server's `markdown` in the reply escapes the backticks (`` \` ``). The reply's `content.markdown` is the server's rendering of the rich text, so it shows the mapping in the other direction.
- **`markdown-sample`** (replay only, no app capture) reads back a post and a comment in the test subreddit that hold a markdown sample covering every syntax Reddit supports, written through Apollo's legacy route. The GraphQL `richtext` is the server's own conversion, so it's the reference for Houston's converter (post and comment came out identical):
  - blocks: `par`; `h` with level `l` (1–6; its children are `raw`, unformatted); `blockquote` (nests); `list` with `o` (ordered or not) and `li` items holding blocks (nests); `code` whose children are one `raw` per line (fenced and indented alike, indentation kept); `table` with header cells `h` (alignment `a`: `L`, `C`, `R`) and rows in `c`; `hr`.
  - inline: `text` with format runs `f: [[flags, start, length]]`, where flags are a bitmask (1 bold, 2 italic, 3 both, 8 strike, 32 superscript, 64 inline code); `link` (`t`, `u`; bare URLs become links, relative URLs stay relative); `spoilertext` (holds inline content); `r/` and `u/` mentions (`t` the name, `l: false`); `br` for both hard-break styles.
  - Escapes are resolved and HTML entities decoded (`&nbsp;` becomes U+00A0). An ordered list has no start number: a list that started at 5 merged into the previous ordered list.
  - Apollo's legacy read has `body` (markdown) and `body_html`.
