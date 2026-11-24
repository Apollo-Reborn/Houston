# `/api/info.json`

Posts by fullname. Phase 3's first endpoint: one GraphQL call, a plain listing, and its legacy route is often blocked (it gets the www block page and only works on oauth.reddit.com).

## Request

`GET /api/info.json?id=t3_a,t3_b,…` (Apollo also sends `raw_json=1`). Every captured request asked for posts only. A request containing other kinds (`t1_`, `t5_`) isn't covered by this spec: Houston declines it and the tweak falls back to `.json`.

## Calls

1. Drop IDs already in the store (fresh for 30 s, see README "Store and cache").
2. One `FeedPostDetailsByIds` with `ids` = the remaining fullnames, in request order. The app batched up to 11 in one call (`api-info/ios-2026.46.0-2026-11-24`, call 03); legacy accepts 100, so split larger requests into batches of 25.
3. Only plain `t3_` IDs may go in: an ad unit's `t3_<id>-<uuid>` makes the whole batch fail (api-notes "Feeds"). Apollo never sends those to `/api/info.json`, so a malformed ID means decline, not filter.

`PostInfoById` returns the same post node one at a time and may stand in for a batch of one; the app used it per post when opening each (`api-info/*` calls 04–12, `api-info-deleted-removed-video/*`). It is also how a deleted post comes back (`DeletedSubredditPost`); whether `FeedPostDetailsByIds` returns deleted posts or leaves them out hasn't been captured, so when a requested ID is missing from a batch reply, fetch it with `PostInfoById` before deciding it's gone.

Request variables: copy the captured request (`api-info/ios-2026.46.0-2026-11-24/01-FeedPostDetailsByIds.request.json`) and change only `ids`.

## Reply

```json
{"kind": "Listing", "data": {"after": null, "before": null, "dist": <n>, "modhash": "", "geo_filter": "", "children": [{"kind": "t3", "data": {…}}, …]}}
```

- One child per requested ID that exists, **in request order** (legacy keeps it: `api-info/ios-2026.46.0-2026-11-24` asked in a different order from the GraphQL calls and `expected/api-info.json` follows the request).
- IDs that don't resolve are left out, not returned as errors.
- Each child is a post rendered per [`things.md`](../things.md) "Post". Deleted and removed posts render per README "Deleted and removed content".
- `after` and `before` are always `null`.

## Fixtures

| Fixture | What it covers |
|---|---|
| `api-info/ios-2026.46.0-2026-11-24` | Three `FeedPostDetailsByIds` batches (5, 1 and 11 posts) and eight `PostInfoById`; `expected/api-info.json` is Apollo's request for 9 of them in its own order |
| `api-info/replay-desktop-web` | The same with the desktop-web token: one batch of 10 plus `PostInfoById` for each; `expected/api-info.json` for all 10 |
| `api-info-deleted-removed-video/*` | A deleted post (`DeletedSubredditPost`), a removed post and a video post, one `PostInfoById` each, with `expected/api-info.json` |

The 10 posts in `api-info` cover self, image, link, gallery, NSFW and flaired posts from the test subreddit; the `edge-*` scenarios add the rest of the post kinds (their post is the first listing of `expected/comments-*.json`).

## Test notes

- Compare only the fields in [`things.md`](../things.md) "Post". Scores, comment counts and upvote ratios move between the GraphQL call and the legacy call; compare them loosely.
- `url` differs for a few posts (tracking parameters, gallery URLs); compare as "both present".
