# Reddit GraphQL API notes

How Reddit's GraphQL API behaved in the captures and replays under `fixtures/`, and what that means for translating Apollo's legacy requests. Per-scenario detail (variables, reply roots, the steps behind each capture) is in [`fixtures/SCENARIOS.md`](../fixtures/SCENARIOS.md); the rich-text format used by comment and post bodies is in [`richtext.md`](richtext.md).

Sources: the Reddit iOS app 2026.46.0, captured 2026-11-23 and 2026-11-24, and replays of the same requests with a desktop-web token (`tools/refresh/`), all on one rate-limited account without an API key. Everything here can change without notice; re-run the replays before relying on a detail.

## Endpoints and operations

| Legacy endpoint | GraphQL | Fit |
|---|---|---|
| `/api/info.json` | `FeedPostDetailsByIds` (batch) or `PostInfoById` | Direct |
| `/comments/<post>.json` | `PostInfoById` + `PostInfoByIdComments` | Direct; the first page is smaller (see "Comments") |
| `/comments/<post>/_/<comment>.json?context=3` | `PostInfoByIdComments` with `focusedCommentContext: {commentId}`, `numParents: 3` | Partial: only top-level focused comments are captured; how a focused *reply* and its ancestors come back isn't |
| `/api/morechildren.json` | `PostInfoByIdComments` with `after` set to a `MoreComments` cursor, plus `sort` | Direct; the legacy `more` stub has to stand for the cursor |
| `/r/<sub>/<sort>.json` | `SubredditFeedSdui` → `FeedPostDetailsByIds` | Direct |
| `/r/<sub>/about.json` | `SubredditsForNames` | Direct |
| `/best.json` (front page) | `FollowingFeed` → `FeedPostDetailsByIds` | Closest match, not identical (see "Feeds") |
| `/r/popular/hot.json` | `PopularFeedSdui` | Direct |
| `/subreddits/mine/subscriber.json`, `moderator.json` | `CommunityDrawerItemsV2` (one call, `pageSize: 1000`) | Direct; same subreddits, different order |
| `/user/<name>/about.json` | `GetRedditorByNameApollo` | Direct |
| `/user/<name>/submitted.json`, `comments.json` | `ProfileFeedSdui`, `UserComments` | Direct |
| `/user/<name>/overview.json` | none: merge the two above by `createdAt` | The merge reproduced the legacy first page exactly; needs both cursors behind one `after` |
| `/api/v1/user/<name>/trophies` | `UserTrophies` | The legacy read returns 403 to cookie requests on www and oauth.reddit.com |
| `/search.json`, `/subreddits/search.json`, `/users/search.json` | `SearchDynamic` | Works, with smaller pages and a different relevance order (see "Search") |
| `/message/inbox.json`, `unread.json` | `GetInboxNotificationFeedV2` | Partial: each item needs a second lookup (see "Inbox") |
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

- `PostInfoByIdComments` returns a flat list of `trees`, each a comment or a `MoreComments` stub, with a `depth`. A stub carries `count` and `cursor`:
  - `commenttree:<id>,::<depth>:ex:…` or `commenttree:<id>,::<depth>:d1:<parent>` for more replies in a chain, or more top-level comments at depth 0;
  - `deep_comment:t1_<id>` at depth 10, the legacy "continue this thread".
- **Paging:** send the stub's cursor as `after`, with `sort` (`CONFIDENCE` is Best). The app's first-page calls send no `sort`.
- **First pages are small with a desktop-web token:** 25 comments, against 200 with the app's token; a load-more page then returned 189. Rendering a full legacy first page takes one extra top-level load-more.
- **Deleted and removed comments:**
  - a deleted comment is a separate `DeletedComment` type with `isRemoved: false` and `removedByCategory: "DELETED"`;
  - a comment removed by a moderator stays a `Comment` with `isRemoved: true`, `removedByCategory: "MODERATOR"`, and null author, content, flair and stats.

  A normal thread read leaves out a deleted or removed comment that has no replies: on the same post, `edge-edited`'s thread had only the live comments. Only a read focused on that comment (`focusedCommentContext`) returns the tombstone, where the legacy single-thread read returns an empty comment listing.
- Edited posts and comments have `editedAt` set; nothing else changes.

## Search

- Every tab is `SearchDynamic` with `query`. The tab and the sort are key/value lists, not named variables:
  - the tab is `searchComponentOptions` `pane` (`all`, `posts`, `communities`, `media`, `comments`, `people`);
  - the sort is `filters` `sort` (e.g. `NEW`).
- **Pages hold 7 posts**, against 25 per legacy page, and no page-size variable has been seen.
- The cursor (`pageInfo.endCursor`, sent back as the `after` entry in `searchComponentOptions`) is opaque base64 JSON, not a fullname, so a legacy `after=t3_…` can't be converted into one.
- Sorted New, results matched legacy search. Sorted by relevance, they barely overlapped (2 of 25). Community and people results came back in the legacy order.
- Results are `SearchPost` (sometimes `SearchPostWithContentPreview`), `SearchCommunity`, `SearchAuthor` and so on, with fewer fields than a legacy listing.

## Inbox

- Notifications come from `GetInboxNotificationFeedV2`. Map `messageType` to the legacy `type` (`COMMENT_REPLY` → `comment_reply`, `POST_REPLY` → `post_reply`, `USERNAME_MENTION` → `username_mention`), and `readAt == null` to `new: true`. Other types, such as reminders, have no legacy equivalent.
- **A mention has no comment object.** Its post and comment IDs only appear in `deeplinkUrl` (`/r/<sub>/comments/<post>/<slug>/<comment>/`).
- **Each item needs a second lookup:** a legacy inbox item also needs `author`, the full `body`, `link_title`, `subreddit`, `parent_id`, `context` and `num_comments`, which the notification doesn't carry. No operation that fetches comments by ID in a batch has been captured yet.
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
