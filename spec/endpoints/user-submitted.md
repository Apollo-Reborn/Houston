# `/user/<name>/submitted.json`

A user's posts.

## Calls

`ProfileFeedSdui` with `username`, `sort: NEW`, and `after` on later pages (copy the rest from `user/replay-desktop-web/02-ProfileFeedSdui.request.json`, except the navigation session, which is the walk's own: [`subreddit-listing.md`](subreddit-listing.md) "The navigation session"). Reply root `profileFeed.elements`, the same cell structure as the other feeds. Then `FeedPostDetailsByIds`.

Paging and post selection: the feed page algorithm in [`subreddit-listing.md`](subreddit-listing.md). Profile pages are about 25 posts per call (25 posts and a `sort_cell` header, then 25, in `user/replay-desktop-web`; no ads), so a legacy page is usually one feed call plus one details call.

| Legacy `sort` | GraphQL | Seen |
|---|---|---|
| `new` (Apollo's default) | `sort: NEW` | Yes |
| `hot`, `top`, `controversial` (with `t`) | not captured | Decline |

## Reply

A `Listing` of `t3` with `after` as the feed page algorithm gives it ([`subreddit-listing.md`](subreddit-listing.md) step 5).

## Fixtures

| Fixture | Covers |
|---|---|
| `user/ios-2026.46.0-2026-11-24`, `user/replay-desktop-web` | An active user, two pages; `expected/user-user_1-submitted.json` (replay, 25 posts) |
| `user-self/*` | The alt's own posts (one page, `hasNextPage: false`, `endCursor: ""`); `expected/user-houston_test_user-submitted.json` |

An empty `endCursor` with `hasNextPage: false` means the end: `after: null`.
