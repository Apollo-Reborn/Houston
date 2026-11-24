# Mapping spec

How Houston answers each legacy endpoint Apollo calls with Reddit's GraphQL API: which operations to call, how their replies map onto the legacy JSON, and which rules every renderer shares. One file per endpoint is in [`endpoints/`](endpoints/); the field tables for the objects they share (posts, comments, subreddits, users, `more` stubs) are in [`things.md`](things.md).

Background on how the API behaves is in [`api-notes.md`](api-notes.md), the rich-text body format in [`richtext.md`](richtext.md), and the captures behind every claim in [`../fixtures/`](../fixtures/) (steps and findings in [`SCENARIOS.md`](../fixtures/SCENARIOS.md)). Fixture paths below are relative to `fixtures/` and name a scenario and source folder, e.g. `api-info/ios-2026.46.0-2026-11-24`.

## Endpoints

In the order phase 3 and 5 build them. "Default route" is what Houston should be until the endpoint passes its scenarios (see the plan's phase 8).

| Legacy endpoint | Spec | Operations |
|---|---|---|
| `/api/info.json` | [`api-info.md`](endpoints/api-info.md) | `FeedPostDetailsByIds` |
| `/comments/<post>.json` (and `/comments/<post>/_/<comment>.json`) | [`comments.md`](endpoints/comments.md) | `PostInfoById`, `PostInfoByIdComments` |
| `/api/morechildren.json` | [`morechildren.md`](endpoints/morechildren.md) | `PostInfoByIdComments` |
| `/r/<sub>/<sort>.json` | [`subreddit-listing.md`](endpoints/subreddit-listing.md) | `SubredditFeedSdui`, `FeedPostDetailsByIds` |
| `/r/<sub>/about.json` | [`subreddit-about.md`](endpoints/subreddit-about.md) | `SubredditsForNames` |
| `/best.json` (front page) | [`front-page.md`](endpoints/front-page.md) | `FollowingFeed`, `FeedPostDetailsByIds` |
| `/r/popular/hot.json` | [`popular.md`](endpoints/popular.md) | `PopularFeedSdui`, `FeedPostDetailsByIds` |
| `/subreddits/mine/subscriber.json`, `moderator.json` | [`subreddits-mine.md`](endpoints/subreddits-mine.md) | `CommunityDrawerItemsV2` (+ `SubredditsForNames`) |
| `/user/<name>/about.json` | [`user-about.md`](endpoints/user-about.md) | `GetRedditorByNameApollo` |
| `/user/<name>/submitted.json` | [`user-submitted.md`](endpoints/user-submitted.md) | `ProfileFeedSdui`, `FeedPostDetailsByIds` |
| `/user/<name>/comments.json` | [`user-comments.md`](endpoints/user-comments.md) | `UserComments` |
| `/user/<name>/overview.json` | [`user-overview.md`](endpoints/user-overview.md) | both of the above, merged |
| `/api/v1/user/<name>/trophies` | [`user-trophies.md`](endpoints/user-trophies.md) | `UserTrophies` |
| `/search.json` | [`search.md`](endpoints/search.md) | `SearchDynamic` (+ `FeedPostDetailsByIds`) |
| `/subreddits/search.json` | [`subreddits-search.md`](endpoints/subreddits-search.md) | `SearchDynamic` |
| `/users/search.json` | [`users-search.md`](endpoints/users-search.md) | `SearchDynamic` |
| `/message/inbox.json`, `unread.json` | [`message-inbox.md`](endpoints/message-inbox.md) | `GetInboxNotificationFeedV2` + a comment lookup |
| `/message/messages.json`, `sent.json` | [`message-messages.md`](endpoints/message-messages.md) | none (chat is Matrix) |
| `/api/vote` | [`vote.md`](endpoints/vote.md) | `UpdatePostVoteState` |
| `/api/save`, `/api/unsave` | [`save.md`](endpoints/save.md) | `UpdatePostSaveState`, `UpdateCommentSaveState` |
| `/api/comment` | [`comment.md`](endpoints/comment.md) | `CreateComment` |
| `/api/editusertext` | [`editusertext.md`](endpoints/editusertext.md) | `UpdateComment` |
| `/api/del` | [`del.md`](endpoints/del.md) | `DeleteComment`, `DeletePost` |
| `/api/submit` | [`submit.md`](endpoints/submit.md) | `CreateSubredditPost` |

## What Apollo reads

Apollo parses legacy JSON into model objects with a fixed list of key paths per model, and ignores everything else. Those lists are in [`things.md`](things.md). A renderer must fill every field on its list; fields not on it can be left out of Houston's output, even where legacy sends them (e.g. `pwls`, `treatment_tags`, `gildings`, `name` on posts and comments). The `expected/` files show the full legacy reply; renderer tests compare only the listed fields.

Rules that follow from how Apollo reads them:

- **Listings** must have `kind: "Listing"` and `data.children`, each child with `kind` and `data`. Unknown kinds are dropped. `data.after` and `data.before` drive paging; `dist`, `modhash` and `geo_filter` aren't read.
- **Page sizes are free.** Apollo never compares a page's size with `limit`, so a page may hold fewer or more items than asked for. **But an empty page ends a feed**, even with an `after`. A renderer must keep fetching until it has at least one item, or return `after: null`.
- **`after` is opaque.** Apollo stores the string and sends it back unchanged; it never builds one or sends `count`. A renderer may put any token in it (see "Cursors").
- **HTML fields are left out.** Apollo renders bodies from the markdown (`selftext`, `body`, `description`). The HTML (`selftext_html`, `body_html`, `description_html`, `submit_text_html`) is only a hint: when it's present and holds no formatting tags, Apollo skips its markdown parser and shows the markdown as plain text. Without it, Apollo always parses the markdown, which is always correct. So renderers send `null` for these fields rather than guessing HTML.
- **Fullnames** for posts and comments are built from `kind` and `id`; Apollo doesn't read their `name`. A `more` stub's `name` is read, though (see [`morechildren.md`](endpoints/morechildren.md)).

## Conventions

- **IDs.** GraphQL IDs are fullnames (`t3_…`, `t1_…`, `t5_…`, `t2_…`). Legacy `id` drops the prefix; `*_id` and `*_fullname` fields keep it.
- **Timestamps.** GraphQL sends ISO 8601 (`2026-11-24T04:47:09.150000+0000`); legacy sends epoch seconds as a float. `created_utc = seconds(createdAt)`. `created` (local time) isn't read.
- **`edited`** is `false` when `editedAt` is null, else the epoch seconds of `editedAt`. Apollo turns any true-ish number into a date.
- **Enums** become lowercase strings: `distinguishedAs: MODERATOR` → `distinguished: "moderator"`, `removedByCategory: MODERATOR` → `"moderator"`, `subreddit.type: PRIVATE` → `subreddit_type: "private"`, `suggestedCommentSort: NEW` → `suggested_sort: "new"`. `suggestedCommentSort: BLANK` → `null` (`edge-*` fixtures).
- **Votes.** `voteState` `UP` → `likes: true`, `DOWN` → `false`, `NONE` → `null`.
- **Score.** `ups = score`, `downs = 0`. Legacy and GraphQL scores differ by a few points (vote fuzzing and timing), so tests compare scores loosely.
- **Missing fields.** A field Apollo reads that GraphQL doesn't have gets the value a normal, non-moderator legacy reply has: `null` for moderation fields (`approved_by`, `banned_by`, `mod_note`, `num_reports`, …), `[]` for report lists, `false` for flags. [`things.md`](things.md) gives each default.
- **Authors.** `author = authorInfo.displayName`; a null `authorInfo` (deleted account, removed content) gives `author: "[deleted]"` and no `author_fullname`.

## Cursors

Legacy cursors are fullnames (`after=t3_…`); GraphQL cursors differ by operation. Houston keeps the GraphQL cursor and hands Apollo a token it can map back.

| Where | GraphQL cursor | What Apollo gets in `after` |
|---|---|---|
| Feeds (subreddit, front page, popular, profile posts) | `pageInfo.endCursor`, the base64 of the last post's fullname (`dDNf…` = `t3_…`) | The decoded fullname (`t3_…`), as legacy. Re-encode it on the next request; no store needed. |
| User comments | `pageInfo.endCursor`, base64 of a `t1_` fullname | The decoded fullname, as above. |
| Overview | two cursors (posts and comments) | A token for a stored pair (see [`user-overview.md`](endpoints/user-overview.md)). |
| Search | opaque base64 JSON | A token for the stored cursor plus any results fetched but not yet returned (see [`search.md`](endpoints/search.md)). |
| Inbox | `pageInfo.endCursor`, opaque | A token for the stored cursor. |
| Comment threads | `MoreComments.cursor`, per stub | The stub itself stands for the cursor (see [`morechildren.md`](endpoints/morechildren.md)). |

A **stored token** looks like a fullname so it survives anything that expects one: `t3_` (or `t1_` for comment listings) followed by `hz-` and a short key into the store, e.g. `t3_hz-1a2b`. Real IDs are base 36 and never contain `-`, so a token can't be mistaken for a post, and the key is per account. What a `.json` route does with such a token is untested, so when the tweak falls back to `.json` mid-list it should drop a `hz-` token (start from the first page) rather than send it. When a token is missing from the store (expired, app restarted), the renderer answers with an empty page and `after: null` rather than guessing; Apollo then shows the end of the list, and a pull to refresh starts over.

Feed cursors that decode to a fullname are kept as fullnames rather than tokens, so a legacy `after` Apollo saved before switching routes still works, and so does the reverse (`.json` fallback after a GraphQL page).

## Deleted and removed content

Decided for phase 3: **render what legacy renders**, with one exception (a focused tombstone, below).

- **Comments.** A `DeletedComment`, or a `Comment` with `isRemoved: true`, that has no replies is **left out** of `/comments/…` and `morechildren` listings, as legacy does. The server already does this for a normal thread read: `edge-edited` (the same post as `edge-deleted-comment` and `edge-removed-comment`) returns only the two live comments, with no tombstone. Houston still drops any reply-less tombstone it gets, as a safety net.
- **A focused tombstone is kept.** In the single-thread read (`/comments/<post>/_/<comment>.json`, Apollo's link to one comment), GraphQL returns the focused comment even when it's a reply-less tombstone. Legacy returns an empty comment listing there (`edge-deleted-comment/replay-desktop-web/expected/comments-0000004-_-0000000000006.json`, and the same file in `edge-removed-comment`). Houston deliberately departs from legacy here and renders the tombstone, so someone opening a link to a deleted or removed comment sees that it was deleted or removed, instead of a thread with nothing in it.
- **Tombstone placeholder.** A tombstone that's kept (it has replies, or it's the focused comment) renders as legacy's placeholder: `author: "[deleted]"`, `body: "[deleted]"` for `DELETED` and `"[removed]"` for `MODERATOR`, `removed_by_category` from GraphQL, `author_fullname` absent, so its replies keep a parent. "No replies" means no child in the reply and no `MoreComments` stub under it (`childCount == 0`).
- **Posts.** Deleted and removed posts still render (legacy shows them). A `DeletedSubredditPost` carries only `id`, `title`, `permalink`, `url`, `createdAt`, `editedAt`, `commentCount`, `isSelfPost`, `suggestedCommentSort` and `subreddit`; render it with `author: "[deleted]"`, no `author_fullname`, `selftext: "[deleted]"`, `removed_by_category: null` and `thumbnail: "default"` (`api-info-deleted-removed-video`). Legacy also kept the score and the viewer's vote, which GraphQL doesn't return for it: send `score: 0`, `likes: null`. A post removed by a moderator stays a `SubredditPost` with `removedByCategory: MODERATOR`; its author and body are present when the viewer wrote it, and legacy shows them (`edge-removed`). When they're null, use `"[deleted]"` and `"[removed]"`.
- In user listings (`user-comments`, `user-submitted`) GraphQL leaves deleted items out, and so does legacy.

The alternative, showing every tombstone, would make Apollo show rows the website doesn't, and Apollo already has its own UI for deleted comments that have replies.

## Store and cache

Houston keeps GraphQL replies split into entities (posts, comments, subreddits, users) and listing pages, per account, with short lifetimes (the plan's "Store"). Which operation's data may answer which endpoint:

| Data from | May answer | Lifetime | Why |
|---|---|---|---|
| `FeedPostDetailsByIds`, `PostInfoById` (posts) | `api-info`, the post half of `comments`, feed pages built from the same IDs | 30 s | `/api/info.json` is often called right after a feed loads, for posts already on screen |
| `SubredditFeedSdui`, `FollowingFeed`, `PopularFeedSdui`, `ProfileFeedSdui` pages | the next page of the same feed only (leftover posts after a 25-post page) | 2 min | Pages are fetched in feed calls of about 10; a legacy page of 25 leaves a remainder |
| `PostInfoByIdComments` (first page and load-more pages) | `comments` (same post, same sort), `morechildren` for stubs in the same tree | 5 min | Stubs point into the tree; cursors need the tree to be resolved |
| `CommunityDrawerItemsV2` | `subreddits/mine/subscriber.json` and `moderator.json`, every page of one walk | 60 s | Apollo walks pages of 100 one after another and fires the walk for every account on a timer; one drawer call answers the whole walk |
| `SubredditsForNames` | `subreddit-about`, subscription details | 10 min | Rarely changes |
| `GetRedditorByNameApollo` | `user-about` | 2 min | |
| `ProfileFeedSdui` + `UserComments` | `user-submitted`, `user-comments`, `user-overview` of the same user | 2 min | Overview is the merge of the other two |
| `SearchDynamic` pages | the next page of the same query, tab and sort | 2 min | Pages of 7: one legacy page spans several calls |
| `GetInboxNotificationFeedV2` (+ comment lookups) | `message/inbox.json` and `unread.json` | 30 s | Apollo fetches inbox and unread close together |

Writes update the store (the plan's phase 6): a vote or save changes the stored entity, a new comment is inserted into its stored tree, a deleted one is removed.

Concurrent identical requests are coalesced by the tweak, not Houston; Houston's planner returns the same steps for both, and the second finds the store filled.
