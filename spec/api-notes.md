# Reddit GraphQL API notes

How Reddit's GraphQL API behaved in the captures and replays under `fixtures/`, and what that means for translating Apollo's legacy requests. Per-scenario detail (variables, reply roots, the steps behind each capture) is in [`fixtures/SCENARIOS.md`](../fixtures/SCENARIOS.md); the rich-text format used by comment and post bodies is in [`richtext.md`](richtext.md).

Sources: the Reddit iOS app 2026.46.0, captured 2026-11-23 and 2026-11-24, and replays of the same requests with a desktop-web token (`tools/refresh/`), all on one rate-limited account without an API key. Everything here can change without notice; re-run the replays before relying on a detail.

## Endpoints and operations

| Legacy endpoint | GraphQL | Fit |
|---|---|---|
| `/api/info.json` | `FeedPostDetailsByIds` (batch) or `PostInfoById` | Direct |
| `/comments/<post>.json` | `PostInfoById` + Android `PostComments` | Direct (see "Comments" and "Clients") |
| `/comments/<post>/_/<comment>.json?context=3` | Android `PostComments` with `focusedCommentContext: {commentId}`, `count: 200`, `maxDepth: 10`, plus one load-more | Direct, after cropping to `context` ancestors (see "Comments") |
| `/api/morechildren.json` | Android `PostComments` with `after` set to a `MoreComments` cursor, plus `sortType` | Direct; the legacy `more` stub has to stand for the cursor |
| `/r/<sub>/<sort>.json` | `SubredditFeedSdui` → `FeedPostDetailsByIds` | Direct |
| `/r/<sub>/about.json` | `SubredditsForNames` | Direct |
| `/best.json` (front page) | `FollowingFeed` → `FeedPostDetailsByIds` | Closest match, not identical (see "Feeds") |
| `/r/popular/hot.json` | `PopularFeedSdui` | Direct |
| `/subreddits/mine/subscriber.json`, `moderator.json` | `CommunityDrawerItemsV2` (one call, `pageSize: 1000`) | Direct; same subreddits, different order |
| `/user/<name>/about.json` | `GetRedditorByNameApollo` | Direct |
| `/user/<name>/submitted.json`, `comments.json` | `ProfileFeedSdui`, `UserComments` | Direct |
| `/user/<name>/overview.json` | none: merge the two above by `createdAt` | The merge reproduced the legacy first page exactly; needs both cursors behind one `after` |
| `/api/v1/user/<name>/trophies` | `UserTrophies` | The legacy read returns 403 to cookie requests on www and oauth.reddit.com |
| `/search.json` | Android `SearchPosts` → `FeedPostDetailsByIds` | Direct: exact page sizes, order close to legacy's (see "Search") |
| `/subreddits/search.json`, `/users/search.json` | iOS `SearchDynamic` | Works, with smaller pages (see "Search") |
| `/message/inbox.json`, `unread.json` | `GetInboxNotificationFeedV2`, a focused `PostInfoByIdComments` per item, `MarkNotificationAsRead` | Partial: each item needs a second lookup (see "Inbox") |
| `/message/messages.json`, `sent.json` | none | Chat runs on Matrix, not GraphQL (see "Inbox") |
| `/api/vote`, `save`, `unsave`, `comment`, `editusertext`, `del`, `submit` | one mutation each (see "Writes") | Direct; bodies need converting to rich text |

## Tokens and hosts

- **A desktop-web token works for every captured operation**, reads and writes, on both `gql-fed.reddit.com` and `cf.gql-fed.reddit.com`. Only the token is needed: no cookies, device IDs or session headers.
- **Some replies differ by token.** For the same request:
  - the first page of a comment thread had 25 comments with the desktop-web token, against 200 with the app's own token;
  - `PostDetailComponents` returned `SubredditPost` components with the web token and `CellGroup` with the app's. Legacy rendering doesn't need this operation;
  - a video post's `muxedMp4s.recommended` was null with the web token and set with the app's.
- **Minting a second token doesn't revoke the first.** Two tokens minted from the same session worked side by side.

## Rate limits

- **GraphQL has its own budget:** 750 calls per 10 minutes on a rate-limited account, separate from the 100 cookie `.json` requests.
- **One counter per account.** `x-ratelimit-used` went up by one per call across both GraphQL hosts and across two tokens minted from the same session. A new token doesn't bring a new budget, so a client should count every GraphQL call against one meter per account.
- **Both hosts send the headers** (`x-ratelimit-used`, `-remaining`, `-reset`) to a desktop-web token. Some accounts get no rate-limit headers at all, on any route, so a client must read the limit from each reply and cope with its absence.
- **The window is fixed:** `reset` counts down steadily rather than restarting with each call.
- **Legacy cookie writes** (vote, save, comment and so on, on www) reported a budget of 600, not the 100 of cookie `.json` reads.
- One legacy request can cost several GraphQL calls: a feed page is a feed call plus a details call, a search page of 25 results is about 4 calls.

## Feeds

- Feed variables: `sort` (`BEST`, `HOT`, `NEW`, `TOP`, …), a separate `time` for Top (`ALL`, `WEEK`, …), `subredditName` for a subreddit. Page 2 adds `after` (the previous reply's `pageInfo.endCursor`, a base64 fullname) (the app also sets `adContextInput.distance`, an ad setting; one replay sent a top-level `distance: 3`, which the app never does).
- `filterPosts` lists posts the client has already shown; an empty list works.
- **Ad units** look like posts by `groupId` (a plain `t3_…`), but their unit `id` decodes from base64 to `t3_<id>-<uuid>` and their first cell is an `AdMetadataCell` (every feed fixture). While capturing, a `FeedPostDetailsByIds` batch that contained an ID of the `t3_<id>-<uuid>` form was rejected (observed, not kept as a fixture), so only plain post IDs may go in.
- Feeds mix post cells with other units (carousels, community recommendations, previews) that have no legacy equivalent.
- **The app's For You tab (`HomeFeedSdui`) isn't the front page.** It's recommendation-driven: only about 1 in 60 posts came from a subscribed subreddit. **`FollowingFeed`** is subscriptions only and pages, so it's the closest match to `/best.json`. Its order isn't `best.json`'s, though (some posts are marked `subscribed_personalized_sort`), and it left out quiet subscriptions that `best.json` included.

## Comments

- **Both clients' comment operations return the same flat `trees` list,** each entry a comment or a `MoreComments` stub, with a `depth`, `parentId` and `childCount`. They are the iOS app's `PostInfoByIdComments` and the Android app's `PostComments` (`android-comments-shape`). A stub carries `count` and `cursor` (Android adds `isTooDeepForCount`):
  - `commenttree:<id>,::<depth>:ex:…` or `commenttree:<id>,::<depth>:d1:<parent>` for more replies in a chain, or more top-level comments at depth 0;
  - at depth 10, the legacy "continue this thread": `deep_comment:t1_<id>` on iOS, a `commenttree:…::10:d1:` cursor on Android.
- **Paging:** send the stub's cursor as `after`, with the sort. There's no `endCursor`; a thread's rest hangs off its trailing depth-0 stub. On a 2,745-comment thread each such load-more returned 99 to 139 comments (`big-thread-android`).
- **First pages with a desktop-web token:**
  - iOS: 25 comments, against 200 with the app's token.
  - Android with `count` unset: whole threads up to a few hundred comments, and about 900 on bigger ones. `count: 100` gave 100 comments, `200` gave 200 and `300` also gave 200, so an explicit `count` is honoured up to 200 and capped there (`count-check-android/01`–`02`, `android-comments-shape/02`). Focused reads are the exception: `count` 1 and 5 were ignored (`focused-count-android`).
- **Depths in a load-more** restart at 0 below the stub with the web token. With the app's token on iOS they were absolute. Deriving depths from `parentId` works for both.
- **Focused reads** (`focusedCommentContext`):
  - Android needs `count` and `maxDepth: 10` set, or the forest fails with `DEPENDENCY_FAILURE`. It ignores `numParents` and returns the focused comment's whole chain from the root, a stub for its replies, the chain's side branches and then the rest of the thread (`focused-followup-android`).
  - iOS honours a small `count` and returns just the chain near the comment, with depths relative to it at `count: 1` (`focused-count-ios`). With `numParents: 3` it returned 2 ancestors, so `numParents` isn't the number of ancestors you get back.
  - `includeCommentTombstone: true` only added `tombstone: null` to every live `Comment` and didn't change which entries came back (`tombstone-flag-android`).
- **Deleted and removed comments:**
  - a deleted comment is a separate `DeletedComment` type with `removedByCategory: "DELETED"`. iOS's has an `id` and no `createdAt`; Android's has `createdAt` and **no `id`**;
  - a comment removed by a moderator stays a `Comment` with `isRemoved: true`, `removedByCategory: "MODERATOR"`, and null author, content, flair and stats.

  A normal thread read leaves out a deleted or removed comment that has no replies: on the same post, `edge-edited`'s thread had only the live comments. Only a read focused on that comment (`focusedCommentContext`) returns the tombstone, where the legacy single-thread read returns an empty comment listing. On Android a reply-less deleted top-level focus came back first, still without `id` (`count-check-android/06`).
- **Order:** every Best/Top/New/Controversial/Old/Q&A first page matched legacy's order (`comment-sorts-android`), except swaps between siblings of nearly equal Best score, which both clients' operations show.
- Edited posts and comments have `editedAt` set; nothing else changes.

## Clients

- **Android operations work with the desktop-web token.** Reddit's Android app pins its certificates, so its calls can't be captured. Its operation names, persisted hashes and variable signatures were found statically in the 2026.46.0 app and written up as request templates (`catalog/android-2026.46.0/`). Sending the persisted hash works; sending query text was refused.
- **In use:** `PostComments` (comment threads, `morechildren`, single-thread reads). `SearchPosts` (post search). `PostsByIds` has a template but isn't used by the spec.
- **An explicit `count` on `PostComments` is capped at 200** (`300` returned 200, `count-check-android/02`). Unset returns more on a first page.
- **Hash lifetime:** older Android hashes kept working after the app stopped using them, for an unknown time; the `stale-hash` decline ([`transport.md`](transport.md)) covers one going away.

## Search

- Every tab is `SearchDynamic` with `query`. The tab and the sort are key/value lists, not named variables:
  - the tab is `searchComponentOptions` `pane` (`all`, `posts`, `communities`, `media`, `comments`, `people`);
  - the sort is `filters` `sort` (e.g. `NEW`).
- **Pages hold 7 posts**, against 25 per legacy page, and no page-size variable has been seen.
- The cursor (`pageInfo.endCursor`, sent back as the `after` entry in `searchComponentOptions`) is opaque base64 JSON, not a fullname, so a legacy `after=t3_…` can't be converted into one.
- Sorted New, results matched legacy search. Sorted by relevance, they barely overlapped (2 of 25). Community and people results came back in the legacy order.
- Results are `SearchPost` (sometimes `SearchPostWithContentPreview`), `SearchCommunity`, `SearchAuthor` and so on, with fewer fields than a legacy listing.
- **Android `SearchPosts`** (posts only) takes `query`, a required `productSurface` (`"search"` worked), `pageSize` (returned exactly), `afterCursor` and the same key/value `filters` (`sort`, `time_range`, `safe_search`, `nsfw`; the reply's `search.dynamic.modifiers` lists the values). Its reply is `search.general.posts` with `edges[].node` posts. The cursor is the base64 of the last result's index (`MjQ=` = `24`). Against legacy, every sort's first page matched closely and relevance page 1 was identical; a `subreddit_names` filter (what the iOS app sends inside a subreddit) matched `restrict_sr=1`, and so did `subreddit:<name>` in the query (`search-android-subreddit`, `search-android`).

## Inbox

- Notifications come from `GetInboxNotificationFeedV2`. Map `messageType` to the legacy `type` (`COMMENT_REPLY` → `comment_reply`, `POST_REPLY` → `post_reply`, `USERNAME_MENTION` → `username_mention`), and `readAt == null` to `new: true`. **The two read states are separate:** after `MarkNotificationAsRead` set `readAt`, legacy `inbox.json` still showed the item `new: true` (`inbox-open-reply/replay-desktop-web`). Other types, such as reminders, have no legacy equivalent.
- **A mention has no comment object.** Its post and comment IDs only appear in `deeplinkUrl` (`/r/<sub>/comments/<post>/<slug>/<comment>/`).
- **Each item needs a second lookup:** a legacy inbox item also needs `author`, the full `body`, `link_title`, `subreddit`, `parent_id`, `context` and `num_comments`, which the notification doesn't carry. The app's lookup is a focused `PostInfoByIdComments` (`callerContext: {referrer: INBOX}`, `inbox-open-reply`); with `count: 1` it's about 16 KB. No operation that fetches comments by ID in a batch has been captured.
- **Marking read** is `MarkNotificationAsRead` `{input: {notificationId}}`, which works with the desktop-web token. Opening the inbox also sends `UpdateInboxActivitySeenStateV2`, the "seen" state.
- **Chat isn't GraphQL.** Chats and messages go to `matrix.redditspace.com` over the standard Matrix client API, with the same kind of access token. The legacy message endpoints return empty lists for accounts that use chat.

## Writes

| Legacy | Mutation | Input |
|---|---|---|
| `/api/vote` | `UpdatePostVoteState` | `postId`, `voteState` (`UP`, `DOWN`, `NONE`) |
| `/api/save`, `unsave` | `UpdatePostSaveState`, `UpdateCommentSaveState` | `postId` or `commentId`, `saveState` (`SAVED`, `NONE`) |
| `/api/comment` | `CreateComment` | `postId` (top level) or `parentId` (a reply), `content.richText` |
| `/api/editusertext` | `UpdateComment` | `commentId`, `content.richText` |
| `/api/del` | `DeleteComment`, `DeletePost` | `pk` (not inside `input`) |
| `/api/submit` | `CreateSubredditPost` | `subredditName`, `title`, `content.richText`, `discussionType`, `isNsfw`, `isSpoiler`, `isSendReplies`, `isCommercialCommunication`, `correlationId` (a UUID) |
| poll vote | `PollVote` | `postId`, `optionId` |

- Replies carry `ok` and `errors` (an `OperationError` with a `message`), plus `fieldErrors` for creates. `CreateComment` and `CreateSubredditPost` return the new comment or post in full.
- **Bodies are rich text, not markdown.** The app sends `content.richText` even from its markdown editor, so it converts on the device. A client that starts from markdown needs its own converter; [`richtext.md`](richtext.md) describes the format.
- **Captcha:** some accounts get `BAD_CAPTCHA` from the legacy cookie `/api/submit`. `CreateSubredditPost` with a desktop-web token worked on such an account.
- **Legacy write replies:** vote, save, unsave and del reply `{}`. Comment and editusertext reply with `json.data.things[].data` holding old-reddit HTML (`content`, `contentHTML`) and `contentText`, `id`, `parent`, `link`.

## Legacy routes

- Several cookie `.json` reads get a 403 block page on www and only work on oauth.reddit.com: search, `morechildren`, `/api/info.json`.
- `/api/v1/user/<name>/trophies` returns 403 on both.
- Cookie writes on www work with an `X-Modhash` header.

## Subreddit icon sizes

- `styles.icon` is a signed `styles.redditmedia.com` URL whose size the query picks: 64 px from `SubredditsInfoByIds`, `SubredditsForNames`, the drawer and feeds (none takes a size variable), 256 px from `FetchStructuredStyleAndWidgets` with `subredditIconSize: {"width": 256}` (the iOS app's value; the website-token replay got the same) and in `SubredditFeedSdui`'s community recommendations. Other widths weren't tried.
- An unsigned `?width=256` gets 403; the URL with no query at all loads the original upload (2026-11-30, 26 public subreddits, `Accept: */*`). The originals were 40 to 2000 px wide: 16 of the 26 at 256 px or less, the rest 447 to 2000 px. Together they were 760 KB against 64 KB at 64 px, median 14 KB, largest 253 KB (821 px). Third-party guides give a 256 KB upload limit for community icons, which fits the largest seen; Reddit doesn't document one. The original is served with `cache-control: public, max-age=604800`.
- When a subreddit replaces its icon, the old URL stops loading in every form, signed ones included.
