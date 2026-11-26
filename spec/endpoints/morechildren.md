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

When [`comments.md`](comments.md) (or a previous `morechildren` reply) renders a `MoreComments` entry, it stores `{post, cursor, sort, parent fullname, depth}` under a new key and renders the stub with `name: "t1_hz-<key>"`, `id: "hz-<key>"`, `children: ["hz-<key>"]` (see [`things.md`](../things.md) "`more` stub"). `-` never occurs in a real ID, so a request whose `id` or `children` hold `hz-` is Houston's; anything else is a real legacy stub (from a `.json` page) and goes to the `.json` route.

The key is per account and lives as long as the thread's tree in the store (5 min, refreshed on use). A missing key (expired, or the app restarted) can't be recovered: Houston declines and the tweak falls back to `.json`, which fails for a synthetic ID; the tweak then shows its usual load error and a pull to refresh rebuilds the thread. Keys should outlive the time a user plausibly spends in one thread, so refresh the lifetime whenever the thread or any of its stubs is read.

## Calls

`PostInfoByIdComments` with `id` = the post, `after` = the stored cursor, `sort` = the stored sort (`CONFIDENCE` for Best; see [`comments.md`](comments.md) for the others), `count: 200`, `maxDepth: 10`, `isTruncatedFetch: false`. One call per request; the web token's first-page limit doesn't apply here (a load-more returned 189 comments, `post-detail/replay-desktop-web` call 06).

Both cursor kinds go the same way: `commenttree:<id>,::<depth>:ex:…` (the rest of a sibling list) and `commenttree:<id>,::<depth>:d1:<parent>` (one reply chain). Seen requests: `post-detail/*` calls with `after` (two in each capture).

## Reply

Legacy's reply is a flat list, not a tree:

```json
{"json": {"errors": [], "data": {"things": [{"kind": "t1", "data": {…}}, …, {"kind": "more", "data": {…}}]}}}
```

- Every comment is a separate `t1` with an **absolute** `depth`, its `parent_id`, and `replies: ""`; Apollo places each one under its `parent_id`. In `post-detail/*/expected/api-morechildren-2.json` the top-level load-more returned 67 comments at depths 0 to 5, all with `replies: ""`.
- New stubs inside the reply go in the list after their siblings, with fresh keys.

GraphQL's load-more reply is again a flat `trees` list, and every entry carries its `parentId` (null only for entries directly under the post). **Its `depth` values can't be trusted to mean the same thing in every reply.** For the same reply-chain load-more (a stub at depth 1 under a depth-0 comment):

- with the app's token, `post-detail/ios-2026.46.0-2026-11-24/05-PostInfoByIdComments.response.json` returns **absolute** depths 1–4, equal to legacy's `expected/api-morechildren.json`;
- with the web token, `post-detail/replay-desktop-web/05-PostInfoByIdComments.response.json` returns depths 0–3, **restarting at 0** below the stub.

The `parentId`s are right in both. So the renderer derives depth from parents and ignores the reply's `depth`:

- `parent_id` = the entry's `parentId`; when it's null, the post (the stored stub's parent for a top-level stub).
- `depth` = 0 when the parent is the post; otherwise the parent's depth + 1, where the parent is either an earlier entry of this reply or the stored stub's parent (whose depth is the stored stub depth − 1). An entry whose parent is neither: decline, `code: "failed"`.
- Then apply the depth limit: comments at depth 10 or more collapse into one deep-thread stub under their depth-9 ancestor, and a stub at 10 or more is a deep-thread stub ([`things.md`](../things.md) "Deep-thread stubs"). `post-detail/replay-desktop-web/06` (the top-level load-more, where both readings agree) has a `commenttree:…::10:d1:…` stub at depth 10 that becomes one.
- Legacy sends `depth` on each `t1` in the reply; Houston copies the derived value for fidelity. Apollo itself places the comments by `parent_id` ([`apollo-notes.md`](../apollo-notes.md) "Comment trees").

The same rule works for first pages ([`comments.md`](comments.md)), where `depth` and the parent chain agree in every fixture; the renderer may use it there too and keep `depth` as a cross-check.

Tombstones follow README "Deleted and removed content": a reply-less one is left out. Whether the server already leaves them out of load-more pages, as it does for a thread's first read, hasn't been captured.

If a stub's cursor returns nothing (the comments were deleted meanwhile), reply with an empty `things` list; Apollo removes the row.

## Fixtures

| Fixture | Covers |
|---|---|
| `post-detail/ios-2026.46.0-2026-11-24` | The app's paging calls (`after` set, `sort: CONFIDENCE`); `expected/api-morechildren.json` (a reply chain, 7 comments) and `api-morechildren-2.json` (the top-level remainder, 67 comments) |
| `post-detail/replay-desktop-web` | Web token: a reply-chain load-more (call 05, 7 comments) and the top-level load-more (call 06, 189 comments) |

## Test notes

Legacy's stubs and GraphQL's aren't the same stubs (legacy's first page is larger), so the replies cover different comments. Test the depth and parent rules on the GraphQL side and compare fields per comment ID where both replies have the comment.
