# `/comments/<post>.json`

A post and its comment tree. The same endpoint with a comment ID, `/comments/<post>/_/<comment>.json?context=3`, is the single-thread read: a link to one comment, or Apollo's "Continue thread…".

**Operation: Android's `PostComments`** (template `catalog/android-2026.46.0/PostComments.request.json`; it takes the persisted hash and variables only). It replaced iOS's `PostInfoByIdComments` for thread reads. With the desktop-web token, iOS's first page held only 25 comments (`post-detail/replay-desktop-web/03`), while `PostComments` with `count` unset returned a 270-comment thread whole (`android-comments-shape/replay-android-web/01`: 268 comments, 2 stubs, `hasNextPage: false`). Decision: `.json` is no longer the first route for comments once these rules pass their fixtures (README "Default route"); `.json` stays the fallback.

## Request

`GET /comments/<post>.json?sort=<sort>&limit=<n>&raw_json=1`. Apollo sent `api_type=json&limit=100&raw_json=1&sort=best` (`post-detail/ios-2026.46.0-2026-11-24/meta.json`). With a comment: `/comments/<post>/_/<comment>.json?context=<n>`.

## Calls

1. **`PostInfoById`** (`id: t3_<post>`) for the post, unless it's in the store. The post node inside a comments reply is partial (`id`, `title`, `commentCount`, `isLocked`, `isNsfw`, `subreddit`; `android-comments-shape/replay-android-web/01`), so it can't stand in. If `postInfoById` is null (the post is gone; not captured), decline with `code: "not-found"`.
2. **`PostComments`** with:
   - `id: t3_<post>` and `sortType` from the table below;
   - `count`: Apollo's `limit`, capped at 200, or **unset** when `limit` is above 200 or absent. Decision, for reply size. Observed: an explicit `count` is honoured up to 200 and capped there (`android-comments-shape/replay-android-web/02`: 200 comments, 5 stubs, `hasNextPage: true`), and unset returns about 900 comments on a big thread (`deep-thread-android/replay-android-web`: 929 comments, 2.2 MB);
   - no `maxDepth` and no `truncate`. Observed: `maxDepth` unset gave the same reply as `maxDepth: 10`, comments down to depth 9 and stubs at 10 (`android-comments-shape/replay-android-web/04` and `05`); `truncate: 8` gave an 8-comment preview (`07`, `08`);
   - `includePremiumAvatarTreatment: false` and `includeConsistencyToken: false` (required by the signature), and `includeCommentsHtmlField: false`. Decision: Houston renders `body_html` as null.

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
- **Tombstones:** README "Deleted and removed content". Observed: the server already leaves reply-less tombstones out; every `DeletedComment` returned had replies (41 in `android-comments-shape`, 123 across the steps 5–7 replays).

Observed against legacy on every shared comment: the same parents, the same derived depths and the same comment fields:
- `post-detail-android`: 96 comments (legacy 96 of Android's 268);
- `deep-thread-android`: 99 (of 929);
- `edge-android`: 131, on the edge posts that have comments.

Legacy's 8 visible tombstones on the deep thread are all among Android's.

### Single thread

`/comments/<post>/_/<comment>.json?context=<n>`. **Decision: lifted the earlier "focused reads of a reply stay on `.json`".** Android's focused read is now captured, for a top-level comment, a depth-2 reply and a depth-9 reply.

**Calls:**
1. `PostInfoById` as above.
2. `PostComments` with `focusedCommentContext: {commentId: "t1_<comment>"}`, **`count: 200` and `maxDepth: 10`**, and `sortType` as above. Observed: with neither, or with `count` alone, the forest fails with `DEPENDENCY_FAILURE` (`focused-android`, `focused-diag-count`); with both it works (`focused-diag-maxdepth`). `numParents` makes no difference: 3, 8 and 0 gave identical replies (`focused-followup-android/replay-android-web`, calls 01–03). Send `numParents: 3`, as the app does. Decision.
3. One load-more on the focused comment's reply stub (step 3 below).

**What comes back** (observed in `focused-followup-android`, depth-9 reply):
- the focused comment's whole chain first: every ancestor from depth 0, at absolute depths;
- then the focused comment;
- then a stub for its replies (`count` = their number), then stubs for the chain's other branches;
- then the rest of the thread.

**Rendering, to match legacy's `context=<n>`** (legacy's replies in `focused-followup-android/replay-android-web/expected/`):
1. Keep the entries from the start up to, not including, the next depth-0 entry after the chain.
2. From the chain, keep the focused comment and its last `n` ancestors. `n` is the request's `context`; decision: 3 when absent. Legacy's `context=3` shows 3 ancestors and `context=8` shows 8.
3. Renumber depths so the first ancestor kept is at depth 0. That ancestor keeps its real `parent_id`, which points at an ancestor that isn't shown, as legacy's does.
4. Replace the focused comment's reply stub with the replies themselves: one `PostComments` call with `after` = that stub's cursor, `count: 200`, `maxDepth: 10`. Observed: it returned exactly the reply legacy shows inline (`focused-followup-android/replay-android-web/04`), at depth 0 below the stub; place it with the parent-chain rule and the renumbering. If this call fails, keep the stub (a safe partial reply, [`transport.md`](../transport.md) "Replies and failures").
5. Drop the side-branch stubs and everything after the chain block. Legacy shows none of them.
6. Depth limit: apply it to the renumbered depths ([`things.md`](../things.md) "Deep-thread stubs"). Legacy shows comments down to renumbered depth 9 in a single-thread read.

**Declines:**
- `code: "not-found"` when the focused comment isn't in `trees`.
- A focused comment that is itself a reply-less tombstone hasn't been captured on Android, and an Android `DeletedComment` has no `id` to match. Until it's captured, a focused read that finds no matching ID declines (`not-found`), so `.json` answers.
- The earlier rule that a kept focused tombstone renders as a placeholder (README "Deleted and removed content") applies when one is found.

**Cost:** two calls per single-thread read. The first reply is about the size of a 200-comment page: `focused-followup-android/replay-android-web/01` is 199 entries.

**Open question:** what `context` Apollo sends when it opens "Continue thread…" isn't captured ([`apollo-notes.md`](../apollo-notes.md) "Not checked"). The default of 3 applies when there is none.

## Fixtures

| Fixture | Covers |
|---|---|
| `android-comments-shape/replay-android-web` | Reply shape; `count` unset and 200; `maxDepth` unset/10/3; `truncate: 8`; a reply-chain load-more |
| `comment-sorts-android/replay-android-web` | The six sorts, each with legacy `?sort=` |
| `post-detail-android/replay-android-web` | The long thread, with legacy's thread and its two `morechildren` |
| `deep-thread-android/replay-android-web` | A 2,745-comment thread with chains past depth 10, a depth-5 chain load-more, legacy's thread |
| `edge-android/replay-android-web` | The 14 edge posts, each with legacy's thread |
| `focused-android`, `focused-diag-count`, `focused-diag-maxdepth`, `focused-followup-android` (all `replay-android-web`) | Focused reads: the failing forms, the working one, `numParents`, the reply-stub load-more, legacy `context=3` and `context=8` |
| `post-detail/*`, `edge-*/*` | The earlier iOS captures and replays, kept as the iOS reference and for legacy `expected/` files |

Two scenarios name their expected file with a 6-digit post ID (`edge-video/*/expected/comments-000004.json`, `edge-stickied/*`), because IDs are numbered per import; test globs should match `comments-*.json`.

## Test notes

- Compare comment fields per ID with `expected/` for the comments both contain; Android's first page usually holds many more comments than legacy's.
- **Sibling order:** allow swaps between siblings whose Best scores are nearly equal. Observed in `edge-android` on two small threads, and the iOS operation shows the same swaps against legacy on `edge-crosspost` and `edge-edited`, so it's the server's tie-breaking. On a busy thread more siblings swap as votes move between the GraphQL and legacy calls (`deep-thread-android`: 3 of 55 sibling groups).
- Scores move between calls; compare them loosely.
- **Open question:** parse time for large replies on a device. A big thread's unset-`count` page is 2.2 MB (`deep-thread-android`); the capped `count` keeps Apollo's usual `limit=100` read much smaller, but this needs measuring on an iPhone.
