# `/api/morechildren.json`

Loads the comments behind one `more` stub: a "load more comments" row, or the trailing top-level stub when Apollo reaches the bottom of a thread.

## How Apollo calls it

Apollo sends **one stub per request**, exactly as it parsed it ([`apollo-notes.md`](../apollo-notes.md) "Comment trees"): `POST /api/morechildren.json` with a form body (`post-detail/ios-2026.46.0-2026-11-24/meta.json`, both calls):

| Field | Value |
|---|---|
| `link_id` | the post's fullname |
| `id` | the stub's `name` |
| `children` | the stub's `children`, joined with `,` |
| `sort` | the thread's sort in legacy's words (`best` in the captures) |
| `limit_children` | `0` |
| `api_type` | `json` |
| `raw_json` | `1` |

Decision: Houston uses the sort stored with the stub, not the form's `sort`. They should agree (Apollo sends the sort of the thread the stub came from); if they don't, the stored one is what the cursor was made with.

It never splits or merges the stubs it sends, and only requests a stub with `count > 0`. A deep-thread stub (`count: 0`) never reaches this endpoint: Apollo opens the parent comment's thread instead (a `/comments/<post>/_/<comment>.json` read).

So the synthetic stub Houston rendered comes back unchanged, and its `name` is the key to the stored cursor.

## The stub's key

When [`comments.md`](comments.md) (or a previous `morechildren` reply) renders a `MoreComments` entry, it stores `{post, cursor, sort, parent fullname, depth}` under a new key (`depth` is the stub's rendered depth: the renumbered one for a stub in a single-thread read, [`comments.md`](comments.md) "Single thread" step 6) and renders the stub with `name: "t1_hz-<key>"`, `id: "hz-<key>"`, `children: ["hz-<key>"]` (see [`things.md`](../things.md) "`more` stub"). `-` never occurs in a real ID, so a request whose `id` or `children` hold `hz-` is Houston's; anything else is a real legacy stub (from a `.json` page) and goes to the `.json` route.

The key is per account and stands on its own: no stored tree is needed to resolve it (decision: it lives 30 min from its creation or last use, README "Store and cache"). Stubs from a `morechildren` reply get new keys the same way; they aren't merged into any stored tree, because no read is answered from one. A thread read again mints new keys, and the old ones stay valid until they expire, since Apollo may still show the old stubs. A key stays valid after it has been used: Apollo may send the same stub again after a failed load. Decision. Decision: when the form's `link_id` isn't the stored stub's `post`, decline `unsupported`. A missing key (expired, or the app restarted) can't be recovered: Houston declines and the tweak falls back to `.json`, which fails for a synthetic ID; the tweak then shows its usual load error and a pull to refresh rebuilds the thread.

## Calls

**Android `PostComments`** (template `catalog/android-2026.46.0/PostComments.request.json`), as for the thread ([`comments.md`](comments.md)):
- `id`: the post;
- `after`: the stored cursor;
- `sortType`: the stored sort;
- `count`: **unset**. Decision: `/api/morechildren` carries no `limit` (its form fields are above) and the key doesn't store the thread's, so there's nothing to cap it by. Observed with `count` unset in every load-more fixture: a reply chain came back whole (`android-comments-shape/03`, `post-detail-android/02`, `deep-thread-android/02`), and a top-level page held 99–139 comments (`big-thread-android/02`–`05`). The one exception is the single-thread step-4 load-more, which sends `count: 200` like its focused read ([`comments.md`](comments.md) "Single thread");
- the required booleans, and `includeCommentsHtmlField: false`.

One call per request.

Both cursor kinds go the same way: `commenttree:<id>,::<depth>:ex:…` (the rest of a sibling list) and `commenttree:<id>,::<depth>:d1:<parent>` (one reply chain).

- **Reply-chain stubs** (observed): a load-more of a depth-1 stub returned its comment at depth 0 below the stub, with the right `parentId` (`android-comments-shape/replay-android-web/03`, `post-detail-android/replay-android-web`). A depth-5 stub on the deep thread behaved the same (`deep-thread-android/replay-android-web`).
- **The trailing top-level stub** (`::0:ex:`) is how a big thread pages; `pageInfo` has no `endCursor`. Observed on a 2,745-comment thread (`big-thread-android/replay-android-web`, `count` unset):
  - the first page held 929 comments (2.2 MB), with a top-level stub of `count` 1,207;
  - each load-more on the previous page's top-level stub returned 139, 124, 111 and 99 comments (334 KB down to 237 KB), almost all top-level, with no repeats;
  - the stub shrank to 667 after five calls, so at about 100–110 a page the whole thread would take about 11–12 calls.

  Each reply ends with a new top-level stub, which becomes the thread's new trailing stub.

## Reply

Legacy's reply is a flat list, not a tree:

```json
{"json": {"errors": [], "data": {"things": [{"kind": "t1", "data": {…}}, …, {"kind": "more", "data": {…}}]}}}
```

- Every comment is a separate `t1` with an **absolute** `depth`, its `parent_id`, and `replies: ""`; Apollo places each one under its `parent_id`. In `post-detail/*/expected/api-morechildren-2.json` the top-level load-more returned 67 comments at depths 0 to 5, all with `replies: ""`.
- New stubs inside the reply go in the list after their siblings, with fresh keys.

GraphQL's load-more reply is again a flat `trees` list, and every entry carries its `parentId` (null only for entries directly under the post). **Its `depth` values can't be trusted to mean the same thing in every reply.** Android's `PostComments` restarts at 0 below the stub (observed, above). The iOS operation, which this spec used before, showed both conventions for the same reply-chain load-more (a stub at depth 1 under a depth-0 comment):

- with the app's token, `post-detail/ios-2026.46.0-2026-11-24/05-PostInfoByIdComments.response.json` returns **absolute** depths 1–4, equal to legacy's `expected/api-morechildren.json`;
- with the web token, `post-detail/replay-desktop-web/05-PostInfoByIdComments.response.json` returns depths 0–3, **restarting at 0** below the stub.

The `parentId`s are right in both. So the renderer derives depth from parents and ignores the reply's `depth`:

- `parent_id` = the entry's `parentId`; when it's null, the post (the stored stub's parent for a top-level stub).
- `depth` = 0 when the parent is the post; otherwise the parent's depth + 1, where the parent is either an earlier entry of this reply or the stored stub's parent (whose depth is the stored stub depth − 1). An entry whose parent is neither: decline, `code: "failed"`.
- Then apply the depth limit: comments at depth 10 or more collapse into one deep-thread stub under their depth-9 ancestor, and a stub at 10 or more is a deep-thread stub ([`things.md`](../things.md) "Deep-thread stubs"). `post-detail/replay-desktop-web/06` (the top-level load-more, where both readings agree) has a `commenttree:…::10:d1:…` stub at depth 10 that becomes one.
- Legacy sends `depth` on each `t1` in the reply; Houston copies the derived value for fidelity. Apollo itself places the comments by `parent_id` ([`apollo-notes.md`](../apollo-notes.md) "Comment trees").

The same rule works for first pages ([`comments.md`](comments.md)), where `depth` and the parent chain agree in every fixture; the renderer may use it there too and keep `depth` as a cross-check.

Tombstones follow README "Deleted and removed content": a reply-less one is left out. A `DeletedComment` has no `id`; recover it from its first child ([`things.md`](../things.md) "`DeletedComment`"). Observed: no reply-less tombstone came back in any Android load-more (`big-thread-android`).

If a stub's cursor returns nothing (the comments were deleted meanwhile), reply with an empty `things` list; Apollo removes the row.

## Fixtures

| Fixture | Covers |
|---|---|
| `post-detail/ios-2026.46.0-2026-11-24` | The app's paging calls (`after` set, `sort: CONFIDENCE`); `expected/api-morechildren.json` (a reply chain, 7 comments) and `api-morechildren-2.json` (the top-level remainder, 67 comments) |
| `post-detail/replay-desktop-web` | Web token, iOS operation: a reply-chain load-more (call 05, 7 comments) and the top-level load-more (call 06, 189 comments) |
| `post-detail-android/replay-android-web`, `deep-thread-android/replay-android-web` | Android: reply-chain load-mores at depth 1 and 5, with legacy's `morechildren` replies (`expected/api-morechildren*.json`) |
| `big-thread-android/replay-android-web` | Android: five pages of a 2,745-comment thread through its trailing top-level stub |

## Test notes

Legacy's stubs and GraphQL's aren't the same stubs (legacy's first page is larger), so the replies cover different comments. Test the depth and parent rules on the GraphQL side and compare fields per comment ID where both replies have the comment.
