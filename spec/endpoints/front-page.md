# `/best.json` (front page)

The signed-in user's front page: posts from their subscriptions.

## Fit: close, not identical

Decided for the spec: **`FollowingFeed` backs the front page, and its differences are accepted and documented.** The default route stays `.json` for this endpoint (README "Default route"). Whether "close" is good enough to make Houston the first route is decided after it has run as an opt-in, not by this spec.

What differs from legacy (`following-feed/*`, `home-feed/*`):

- **Order.** `FollowingFeed` is personalised (some posts carry `recommendationContext.typeIdentifier: subscribed_personalized_sort`); `best.json` has its own ranking. The two first pages share posts but not their order.
- **Quiet subscriptions are missing.** In the replay, posts from two small subscribed subreddits that `best.json` included never appeared in `FollowingFeed`. Whether that's ranking or a recency cutoff is open; with only quiet subscriptions, `FollowingFeed` was empty.
- **Mixed units.** `PostPreviewComponent` and `CarouselCommunityRecommendationsFeedUnit` appear between posts; they're dropped. Observed: the two previews in `following-feed/replay-desktop-web/01` wrap posts legacy `best.json` doesn't hold.
- `HomeFeedSdui` (the app's For You tab) is **not** the front page: only about 1 in 60 of its posts came from a subscribed subreddit. Never use it here.

Apollo's other front-page sorts (`/hot.json`, `/new.json`, `/top.json` without a subreddit) map to `FollowingFeed`'s `sort` only if a capture shows it accepts them; the app only sent `BEST`. Decline them until then.

An empty first page with `hasNextPage: false` is a real answer (no active subscriptions) and renders as an empty listing with `after: null`; Apollo shows its empty state.

## Calls

`FollowingFeed` with `sort: BEST` and an empty `filterPosts`, `after` on later pages (no `distance`: [`subreddit-listing.md`](subreddit-listing.md) "Calls") (copy the rest from `following-feed/replay-desktop-web/01-FollowingFeed.request.json`, except the navigation session, which is the walk's own: [`subreddit-listing.md`](subreddit-listing.md) "The navigation session"), then `FeedPostDetailsByIds`. Reply root `homeV3.elements`.

Paging and post selection: the feed page algorithm in [`subreddit-listing.md`](subreddit-listing.md).

## Reply

A `Listing` of `t3`, as in [`subreddit-listing.md`](subreddit-listing.md).

## Fixtures

| Fixture | Covers |
|---|---|
| `following-feed/ios-2026.46.0-2026-11-24` | First page (7 posts and 2 ads) |
| `following-feed/replay-desktop-web` | Two pages (first: 5 posts, 2 ads and 2 `PostPreviewComponent`s; then 25 and 5); `expected/best.json` and `best-2.json`. Each preview wraps a real post that's in neither `02-FeedPostDetailsByIds` nor legacy `best.json`, which is the evidence for dropping previews |
| `home-feed/*` | For You, for comparison only; `expected/best.json` |

## Test notes

Compare as sets: the share of `best.json`'s posts that appear in the rendered page (recorded per run, not asserted), and full field equality for the posts both contain.
