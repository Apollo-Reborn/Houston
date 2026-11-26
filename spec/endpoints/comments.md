# `/comments/<post>.json`

A post and its comment tree. The same endpoint with a comment ID, `/comments/<post>/_/<comment>.json?context=3`, is the single-thread read ("continue this thread", or a link to one comment).

Comments are where GraphQL saves the least: a desktop-web token gets only 25 comments on the first page, so a full first page takes two calls where legacy takes one. Decision: comments keep `.json` as their first route for as long as it works (README "Default route"); this spec is for the GraphQL route behind it, and for when `.json` stops working.

## Request

`GET /comments/<post>.json?sort=<sort>&limit=<n>&raw_json=1`. Decisions: no `sort` → `CONFIDENCE`; `limit` is ignored, since page sizes are free in comment trees too (the first page holds what the two calls return, about 214 comments with the web token). (the replay sent Apollo's `api_type=json&limit=100&raw_json=1&sort=best`, `post-detail/replay-desktop-web/meta.json`). With a comment: `/comments/<post>/_/<comment>.json?context=3`.

## Calls

1. `PostInfoById` (`id: t3_<post>`) for the post, unless it's in the store. If `postInfoById` is null (the post is gone; not captured), decline. The app sends it alongside the comment call; it's independent.
2. `PostInfoByIdComments` with `id: t3_<post>`, `count: 200`, `maxDepth: 10`, `isTruncatedFetch: false`, `sort` from the table below. Copy the other variables from `post-detail/replay-desktop-web/03-PostInfoByIdComments.request.json`. Leave out the app's truncated preview fetch (`isTruncatedFetch: true`, `truncate: 8`): it isn't needed.
3. **One automatic top-level load-more**: if the reply ends with a `MoreComments` entry at depth 0 with `count > 0`, call `PostInfoByIdComments` again with `after` = that entry's `more.cursor` and the same `sort`, and splice its comments in place of the stub (see [`morechildren.md`](morechildren.md) for depth and parents). With the web token the first call returned 25 comments and this one 189 (`post-detail/replay-desktop-web`, calls 03 and 06). Don't follow any further stubs automatically. The load-more reply usually ends with its own depth-0 stub (`post-detail/replay-desktop-web/06` does); it becomes the thread's trailing top-level stub, which Apollo loads through `morechildren` when the user reaches the bottom. If this call fails ([`transport.md`](../transport.md)), reply with the first page alone and keep the stub, which Apollo can load later through `morechildren`.

For a single thread, step 2 adds `focusedCommentContext: {commentId: "t1_<comment>"}` and `numParents: <context>` (decision: `numParents` = the request's `context`, default 3 when it's absent; 3 is the only value captured, in `edge-deleted-comment/*` and `edge-removed-comment/*`), and step 3 is skipped.

| Legacy `sort` | GraphQL `sort` | Seen |
|---|---|---|
| `confidence`, `best` | `CONFIDENCE` | On paging and focused calls. A first-page call **with** `sort` hasn't been captured: the app's first-page calls send none and got `appliedSort: CONFIDENCE`. Decision: Houston sends it anyway; if a replay shows the server refusing it there, leave it out for `CONFIDENCE` |
| `top` | `TOP` | Not captured |
| `new` | `NEW` | Not captured |
| `controversial` | `CONTROVERSIAL` | Not captured |
| `old` | `OLD` | Not captured |
| `qa` | `QA` | Not captured |
| `live`, `random` | — | Decline; fall back to `.json` |

Until the uncaptured sorts are confirmed with a replay, Houston declines them.

## Reply

A JSON array of two listings:

1. The post: `{"kind": "Listing", "data": {"children": [{"kind": "t3", "data": …}], "after": null, "before": null}}`, rendered per [`things.md`](../things.md) "Post".
2. The comments: `{"kind": "Listing", "data": {"children": [top-level t1s and more stubs], "after": null, "before": null}}`.

### Building the tree

`commentForest.trees` is a flat, depth-first list. Each entry has `depth`, `parentId` (null at depth 0 on a first page), `childCount`, and either a `node` (a comment) or a `more` (`count`, `cursor`).

- Walk the list keeping a stack of open comments by depth. An entry at depth `d` is a child of the last entry at depth `d - 1`; at depth 0 its parent is the post. Check it against `parentId` where present.
- A `node` becomes a `t1` per [`things.md`](../things.md) "Comment", with `parent_id` and `depth` from the walk.
- Depth limit: comments at depth 10 or more aren't rendered, and stubs at depth 10 or more become deep-thread stubs ([`things.md`](../things.md) "`more` stub", "Deep-thread stubs"). First pages are requested with `maxDepth: 10` and their deepest comment is at 9, so this matters mostly for `morechildren`.
- A `more` becomes a `more` stub per [`things.md`](../things.md) "`more` stub", placed after its siblings, exactly where it sits in the list. Store its cursor under the stub's synthetic key (see [`morechildren.md`](morechildren.md)).
- `replies` of a comment with no children is `""` (an empty string, as legacy), otherwise a `Listing` of its children in list order.
- Deleted and removed comments: README "Deleted and removed content". A tombstone with `childCount == 0` and no stub under it is dropped, unless it's the focused comment of a single-thread read. The server already leaves these out of a normal thread read, so this rarely fires.

Legacy's stub order matches: in `post-detail/*/expected/comments-0000004.json` the stubs are a reply chain's last child and the top-level remainder is the last top-level item (`count: 69` there, against 210 in the web token's first page, `post-detail/replay-desktop-web/03-PostInfoByIdComments.response.json`, and 59 in the app's full first page, `post-detail/ios-2026.46.0-2026-11-24/03`, because the first pages hold different numbers of comments).

### Single thread

With `focusedCommentContext`, GraphQL doesn't return only the focused thread. In `edge-deleted-comment/replay-desktop-web` and `edge-removed-comment/replay-desktop-web` (the focused comment is top-level, with no replies) the reply held the focused comment **and two other top-level comments**, all at depth 0 with `parentId: null`. Legacy's `context=3` read returns only the focused comment's ancestors (up to `context` of them), the focused comment and its subtree. So the renderer:

- keeps the focused comment (matched by ID) and its subtree. **Decline** when the focused comment isn't in `trees` (`code: "not-found"`), or when it's a reply (its entry has a non-null `parentId`; `code: "unsupported"`);

  **Decision: focused reads of a reply stay on `.json` until one is captured.** How GraphQL returns a focused reply and its ancestors (with `numParents` > 0) hasn't been captured, so Houston doesn't guess. This covers two of Apollo's paths: a link to a reply, and "Continue thread…", which always opens a depth-9 comment's thread ([`apollo-notes.md`](../apollo-notes.md) "Comment trees"). Both work today through `.json`. The capture is listed in `fixtures/SCENARIOS.md` ("Still to capture") as a prerequisite before this part and the inbox are built;
- drops every other entry;
- then applies the tombstone rule, except to the focused comment itself: a reply-less deleted or removed focused comment is **kept**, rendered as the `[deleted]` or `[removed]` placeholder. Legacy returned an empty comment listing here (`expected/comments-0000004-_-0000000000006.json` in both scenarios); Houston departs from it on purpose (README "Deleted and removed content"), so tests for these two fixtures expect the post plus a listing holding the one placeholder comment, not the legacy file's empty listing.

## Fixtures

| Fixture | Covers |
|---|---|
| `post-detail/ios-2026.46.0-2026-11-24` | The app's token: truncated and full first page (200 comments), paging calls, a reply chain; `expected/comments-0000004.json`, two `morechildren` replies |
| `post-detail/replay-desktop-web` | The web token: first page of 25 (call 03), a reply-chain load-more (05), the top-level load-more (06); the same `expected/` files fetched by the replay |
| `edge-*/*` | One post of each kind with its comments; `expected/comments-0000004.json` |
| `edge-edited` | Edited post and comment (`editedAt`) |
| `edge-deleted-comment`, `edge-removed-comment` | Focused reads of tombstones; `expected/comments-0000004-_-0000000000006.json` (replay only) |
| `edge-stickied/replay-desktop-web` | A stickied post; replay only (no iOS capture) |

Two scenarios name their expected file with a 6-digit post ID (`edge-video/*/expected/comments-000004.json`, `edge-stickied/*`), because IDs are numbered per import; test globs should match `comments-*.json`.

## Test notes

- The first page won't match legacy item for item: legacy's first page holds more comments and its stubs sit in different places. Test the tree rules on the GraphQL side (parents, depths, stub placement, tombstones) and compare comment fields per ID with `expected/` for the comments both contain.
- The truncated preview calls in the iOS captures aren't inputs for Houston; skip them in tests.
