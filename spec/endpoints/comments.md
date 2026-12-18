# `/comments/<post>.json`

A post and its comment tree. The same endpoint with a comment ID, `/comments/<post>/_/<comment>.json?context=3`, is the single-thread read: a link to one comment, or Apollo's "Continue thread…".

**Operation: Android's `PostComments`** (template `catalog/android-2026.46.0/PostComments.request.json`; it takes the persisted hash and variables only). It replaced iOS's `PostInfoByIdComments` for thread reads. With the desktop-web token, iOS's first page held only 25 comments (`post-detail/replay-desktop-web/03`), while `PostComments` with `count` unset returned a 270-comment thread whole (`android-comments-shape/replay-android-web/01`: 268 comments, 2 stubs, `hasNextPage: false`). Decision: `.json` is no longer the first route for comments once these rules pass their fixtures (README "Default route"); `.json` stays the fallback.

## Request

`GET /comments/<post>.json?sort=<sort>&limit=<n>&raw_json=1`. Apollo sent `api_type=json&limit=100&raw_json=1&sort=best` (`post-detail/ios-2026.46.0-2026-11-24/meta.json`). With a comment: `/comments/<post>/_/<comment>.json?context=<n>`.

## Calls

1. **`PostInfoById`** (`id: t3_<post>`) for the post, unless it's in the store. The post node inside a comments reply is partial (`id`, `title`, `commentCount`, `isLocked`, `isNsfw`, `subreddit`; `android-comments-shape/replay-android-web/01`), so it can't stand in. If `postInfoById` is null (the post is gone; not captured), decline with `code: "not-found"`.
2. **`PostComments`** with:
   - `id: t3_<post>` and `sortType` from the table below;
   - `count`: Apollo's `limit`, capped at 200, or **unset** when `limit` is above 200 or absent. Decision, for reply size. Observed on the long thread (270 comments): `count: 100` gave 100 comments and 12 stubs, the last a top-level stub of 122, `hasNextPage: true`, 278 KB (`count-check-android/replay-android-web/01`); `count: 200` gave 200 and 5 stubs (`android-comments-shape/replay-android-web/02`); `count: 300` gave 200 and 5 stubs, so the server caps it at 200 (`count-check-android/replay-android-web/02`). Unset returns about 900 comments on a big thread (`deep-thread-android/replay-android-web`: 929 comments, 2.2 MB);
   - no `maxDepth` and no `truncate`. Observed: `maxDepth` unset gave the same reply as `maxDepth: 10`, comments down to depth 9 and stubs at 10 (`android-comments-shape/replay-android-web/04` and `05`); `truncate: 8` gave an 8-comment preview (`07`, `08`);
   - `includePremiumAvatarTreatment: false` and `includeConsistencyToken: false` (required by the signature), and `includeCommentsHtmlField: false`. Decision: Houston renders `body_html` as null.

Decision: `PostComments` is always fetched, never answered from the store (README "Store and cache"), so a pull to refresh always shows new comments. The two calls are independent and go out together in round 1; a `PostInfoById` already covered by the store is left out.

Observed against legacy `limit=100` on the same thread (`count-check-android/replay-android-web`, `expected/comments-0000004.json`): legacy held 96 comments, 62 of them top-level; `count: 100` held 100, 44 top-level, with the same first 10 top-level comments in the same order, and 72 of legacy's 96. So the same `limit` gives a page shaped differently from legacy's (fewer top-level comments, more replies); the rest comes through `morechildren`. Tests compare the comments both hold, not the page.

There's no automatic load-more: the first call holds the page. A thread with more comments than fit ends with a trailing depth-0 stub, which Apollo loads through `morechildren` when the user reaches the bottom ([`morechildren.md`](morechildren.md)).

| Legacy `sort` | `sortType` | Seen |
|---|---|---|
| `best`, `confidence` (and no `sort`) | `CONFIDENCE` | Observed (`comment-sorts-android/replay-android-web`) |
| `top` | `TOP` | Observed |
| `new` | `NEW` | Observed |
| `controversial` | `CONTROVERSIAL` | Observed |
| `old` | `OLD` | Observed |
| `qa` | `QA` | Observed |
| `live`, `random` | — | Not sent: no legacy counterpart Apollo uses, and a refused enum value fails the whole call. Decline |

Observed in `comment-sorts-android/replay-android-web`: for every sort in the table, the first 10 top-level comments equal legacy's, and every comment both replies hold (91 to 99) is in the same depth-first order.

## Reply

A JSON array of two listings:

1. The post: `{"kind": "Listing", "data": {"children": [{"kind": "t3", "data": …}], "after": null, "before": null}}`, rendered per [`things.md`](../things.md) "Post".
2. The comments: `{"kind": "Listing", "data": {"children": [top-level t1s and more stubs], "after": null, "before": null}}`.

### Building the tree

`postInfoById.commentForest.trees` is a flat, depth-first list, the same shape as iOS's (`android-comments-shape`): each entry has `depth`, `parentId` (null at depth 0), `childCount`, and either a `node` (a comment) or a `more` (`count`, `cursor`, `isTooDeepForCount`). `pageInfo` has `commentCount` and `hasNextPage` but no `endCursor`.

- **Parents and depths:** `parent_id` is the entry's `parentId`, or the post when it's null. `depth` is derived from the parent chain: 0 under the post, otherwise the parent's depth + 1 ([`morechildren.md`](morechildren.md) "Reply"). On first pages the reply's own `depth` agrees in every fixture; keep it as a cross-check only.
- A `node` becomes a `t1` per [`things.md`](../things.md) "Comment". A `DeletedComment` has no `id` of its own: recover it from its first child ([`things.md`](../things.md) "`DeletedComment`").
- **Depth limit:** comments at depth 10 or more aren't rendered, and stubs at depth 10 or more become deep-thread stubs ([`things.md`](../things.md) "Deep-thread stubs").
- A `more` becomes a `more` stub per [`things.md`](../things.md) "`more` stub", placed after its siblings, exactly where it sits in the list. Store its cursor under the stub's synthetic key ([`morechildren.md`](morechildren.md)).
- `replies` of a comment with no children is `""` (an empty string, as legacy), otherwise a `Listing` of its children in list order.
- **Tombstones:** README "Deleted and removed content". Observed: the server already leaves reply-less tombstones out of thread reads; every `DeletedComment` returned had replies. All of them are on one 2,745-comment thread: 41 tombstones, the same 41 in each of the four fixtures that read it (`android-comments-shape/04`–`06`, `deep-thread-android`, `big-thread-android`, `edge-android/10`). The smaller threads have none.

Observed against legacy on every shared comment: the same parents, the same derived depths and the same comment fields:
- `post-detail-android`: 96 comments (legacy 96 of Android's 268);
- `deep-thread-android`: 99 (of 929);
- `edge-android`: 137 on the edge posts that have comments: 129 live, 6 `DeletedComment` and 2 removed `Comment` (`10`: 99, all 8 tombstones among them; `12`: 32; `13`: 1; `14`: 5).

Legacy's 8 visible tombstones on the deep thread are all among Android's.

### Single thread

`/comments/<post>/_/<comment>.json?context=<n>`. **Decision: lifted the earlier "focused reads of a reply stay on `.json`".** Android's focused read is captured and working for a top-level comment, a depth-2 reply and a depth-9 reply (`count-check-android/replay-android-web/05`, `03`, `focused-followup-android/replay-android-web/01`), and for a reply-less deleted top-level comment (`count-check-android/06`, `tombstone-flag-android/02`).

**Calls:**
1. `PostInfoById` as above.
2. `PostComments` with `focusedCommentContext: {commentId: "t1_<comment>"}`, **`count: 200` and `maxDepth: 10`**, and `sortType` as above. Observed: with neither, or with `count` alone, the forest fails with `DEPENDENCY_FAILURE` (`focused-android`, `focused-diag-count`); with both it works (`focused-diag-maxdepth`). `numParents` makes no difference: 3, 8 and 0 gave identical replies (`focused-followup-android/replay-android-web`, calls 01–03). Send `numParents: 3`, as the app does. Decision. Don't send `includeCommentTombstone`: Decision. Observed: on a live focus it only adds `tombstone: null` to every `Comment` (`tombstone-flag-android/01` against `count-check-android/03`, same entries), and the deleted focus came back the same with and without it (`count-check-android/06`, `tombstone-flag-android/02`), still with no `id`.
3. Only when the focused comment has a reply stub: one load-more on it (rendering step 4).

Calls 1 and 2 go out together in round 1; call 3 needs call 2's stub, so it's round 2. Decision.

**What comes back** (observed):
- the focused comment's chain first: every ancestor from depth 0, at absolute depths (`focused-followup-android/01`, depth 9; `count-check-android/03`, depth 2). A top-level focus is simply first (`count-check-android/05`);
- then the focused comment;
- then a stub for its replies when it has any (`count` = their number; in all three live cases), then stubs for the chain's other branches (none for the top-level focus);
- then the rest of the thread.

**Rendering, to match legacy's `context=<n>`.** The crop is defined by the parent chain, not by position. Map every entry to its parent: a comment by its `id`, a `DeletedComment` by its recovered ID ([`things.md`](../things.md) "`DeletedComment`"), a stub has none of its own.
1. **Find the focus:** the entry whose ID is the requested comment. A `DeletedComment` whose ID can't be recovered (it has no replies) is the focus when it is entry 0, at depth 0, and no entry (by `id` or recovered ID) is the requested comment. Observed: a reply-less deleted top-level comment came back that way, first and without `id`, while a plain thread read of the same post leaves it out (`count-check-android/06`, `edge-android/replay-android-web/14`). A reply-less tombstone deeper down hasn't been captured: decline (below).
2. **Keep** the focus's `n` nearest ancestors (walking `parentId` up from the focus), the focus, and every entry whose parent chain reaches the focus (its replies and their stubs). `n` is the request's `context`; decision: 3 when absent, and a `context` that isn't a whole number from 0 to 8 declines `unsupported`, so the `.json` route answers (8 is the most legacy is documented to take and the largest captured, `focused-android`; what legacy does above it isn't captured, so Houston doesn't guess). Drop everything else: side-branch stubs, other comments in the chain block, and the rest of the thread. Observed: legacy's `context=3` shows 3 ancestors and `context=8` shows 8, and none of the dropped entries (`focused-followup-android/replay-android-web/expected/`).
3. **Renumber** depths so the top kept ancestor is at depth 0; with fewer than `n` ancestors the root stays at 0. That ancestor keeps its real `parent_id`, which points at an ancestor that isn't shown, as legacy's does.
4. **Reply stub.** Only when the focus has a reply stub (a `more` whose `parentId` is the focus): replace it with the replies themselves, using one `PostComments` call with `after` = that stub's cursor, `count: 200`, `maxDepth: 10`. Place the replies by their `parentId` (load-more depths restart at 0, "Building the tree") and renumber them with the rest. Observed in both cases captured:
   - depth-9 focus: one reply, the one legacy shows inline (`focused-followup-android/replay-android-web/04`);
   - depth-2 focus: a stub of 2 gave the reply and its own reply, at load-more depths 0 and 1, no stubs; their `createdAt` equals legacy's `created_utc` for the two comments `context=3` shows at depths 3 and 4 (`count-check-android/replay-android-web/04` against `focused-diag-maxdepth/replay-android-web/expected/`).

   A focus with no reply stub (no replies, or a reply-less tombstone) skips this step; a top-level focus's stub is the same form (`::1:d1:` in `count-check-android/05`) but its load-more wasn't replayed. Replies that come inline under the focus aren't captured; they're kept by step 2 as they are. If the load-more fails, keep the stub (a safe partial reply, [`transport.md`](../transport.md) "Replies and failures").
5. **Depth limit:** apply it to the renumbered depths ([`things.md`](../things.md) "Deep-thread stubs"). Legacy shows comments down to renumbered depth 9 in a single-thread read.
6. **Stub keys:** stubs kept inside the focused subtree get `morechildren` keys as usual ([`morechildren.md`](morechildren.md)), and the key stores the **renumbered** depth. Decision: a later `morechildren` on that stub then applies the depth limit at legacy's renumbered 9, not at absolute 10.

**Declines:**
- `code: "not-found"` when no entry is the focus (step 1).
- A focused tombstone that isn't entry 0 and has no replies: its ID can't be recovered, so it can't be matched. Not captured; until it is, decline `not-found` so `.json` answers.
- A focused `DeletedComment` *with* replies is matched by the ID-recovery rule (its next entry, a reply or the reply stub, has its ID as `parentId`), so it doesn't decline.

**Cost:** two calls per single-thread read when the focus has replies, one when it has none. The first reply is about the size of a 200-comment page: `focused-followup-android/replay-android-web/01` is 199 entries, `count-check-android/03` 197 (512 KB).

**Open question:** what `context` Apollo sends when it opens "Continue thread…" isn't captured ([`apollo-notes.md`](../apollo-notes.md) "Not checked"). The default of 3 applies when there is none.

## Fixtures

| Fixture | Covers |
|---|---|
| `android-comments-shape/replay-android-web` | Reply shape; `count` unset and 200; `maxDepth` unset/10/3; `truncate: 8`; a reply-chain load-more |
| `comment-sorts-android/replay-android-web` | The six sorts, each with legacy `?sort=` |
| `post-detail-android/replay-android-web` | The long thread with legacy's thread and both legacy `morechildren`. Only one GraphQL load-more (`02`, the reply chain): the first page held the whole thread, so legacy's top-level `api-morechildren-2.json` has no GraphQL counterpart |
| `count-check-android/replay-android-web` | The long thread at `count` 100 and 300 with legacy `limit=100`; a depth-2 focus and its reply-stub load-more; a top-level focus with legacy `context=3`; a reply-less deleted focus with `includeCommentTombstone` |
| `tombstone-flag-android/replay-android-web` | The depth-2 focus with `includeCommentTombstone`, and the deleted focus without it |
| `deep-thread-android/replay-android-web` | A 2,745-comment thread with chains past depth 10, a depth-5 chain load-more, legacy's thread |
| `edge-android/replay-android-web` | The 14 edge posts, each with legacy's thread |
| `focused-android`, `focused-diag-count`, `focused-diag-maxdepth`, `focused-followup-android` (all `replay-android-web`) | Focused reads: the failing forms, the working one, `numParents`, the reply-stub load-more, legacy `context=3` and `context=8` |
| `focused-count-android`, `focused-count-ios` (`replay-android-web`, `replay-desktop-web`) | Focused reads at `count` 1 and 5: Android ignores the small `count` (the same 17 entries), iOS gives 5 entries (the inbox lookup, [`message-inbox.md`](message-inbox.md)) |
| `post-detail/*`, `edge-*/*` | The earlier iOS captures and replays, kept as the iOS reference and for legacy `expected/` files |

Two scenarios name their expected file with a 6-digit post ID (`edge-video/*/expected/comments-000004.json`, `edge-stickied/*`), because IDs are numbered per import; test globs should match `comments-*.json`.

## Test notes

- Compare comment fields per ID with `expected/` for the comments both contain; Android's first page usually holds many more comments than legacy's.
- **The post half.** No `replay-android-web` folder fetches the post: each holds only `PostComments` calls, and IDs are numbered per import, so another scenario's `PostInfoById` can't stand in. Decision: end-to-end `/comments` tests feed the post from the store (a stored post built from the `expected/` file's post listing), and the post's fields are tested by api-info's post tests ([`api-info.md`](api-info.md)). A `PostInfoById` step in the Android replays would close this; not added (no replay was run for it).
- **Sibling order:** allow swaps between siblings whose Best scores are nearly equal. Observed in `edge-android` on two small threads, and the iOS operation shows the same swaps against legacy on `edge-crosspost` and `edge-edited`, so it's the server's tie-breaking. On a busy thread more siblings swap as votes move between the GraphQL and legacy calls (`deep-thread-android`: 3 of 55 sibling groups).
- Scores move between calls; compare them loosely.
- **Open question:** parse time for large replies on a device. A big thread's unset-`count` page is 2.2 MB (`deep-thread-android`); Apollo's usual `limit=100` read is 278 KB at `count: 100` on a 270-comment thread (`count-check-android/01`), but this needs measuring on an iPhone.
