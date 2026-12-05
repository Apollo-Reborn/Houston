# `/r/popular/hot.json`

r/popular. A feed of its own in GraphQL, not a subreddit feed.

## Calls

`PopularFeedSdui` with `sort: BEST` (what the app sends for its Popular tab), an empty `filterPosts`, `after` on later pages (no `distance`: [`subreddit-listing.md`](subreddit-listing.md) "Calls"); copy the rest from `popular-feed/replay-desktop-web/01-PopularFeedSdui.request.json`, except the navigation session, which is the walk's own ([`subreddit-listing.md`](subreddit-listing.md) "The navigation session"). Reply root `popularV3.elements`. Then `FeedPostDetailsByIds`.

Paging and post selection: the feed page algorithm in [`subreddit-listing.md`](subreddit-listing.md).

Legacy `hot` maps to the app's `BEST`. Other sorts of r/popular (`new`, `top`, `rising`) and a region filter (`geo_filter`) haven't been captured: decline them.

## Reply

A `Listing` of `t3`, as in [`subreddit-listing.md`](subreddit-listing.md).

## Fixtures

| Fixture | Covers |
|---|---|
| `popular-feed/ios-2026.46.0-2026-11-24` | Two pages (7 posts + 2 ads, then 25 + 4) |
| `popular-feed/replay-desktop-web` | Two pages (7 + 2 ads, then 25 + 5); `expected/r-popular-hot.json` and `r-popular-hot-2.json` |

## Test notes

Popular is ranked and moves quickly; compare overlap and shared posts' fields, not order.
