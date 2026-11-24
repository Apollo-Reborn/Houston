# `/r/<sub>/<sort>.json`

A subreddit's posts. This file also defines the **feed page algorithm** that [`front-page.md`](front-page.md), [`popular.md`](popular.md) and [`user-submitted.md`](user-submitted.md) reuse.

## Request

`GET /r/<sub>/<sort>.json?limit=<n>&after=<fullname>&t=<range>&raw_json=1`. `limit` varies: Apollo asked for 12 on one first page and 25 on the next (`subreddit-feed/ios-2026.46.0-2026-11-24/meta.json`), 25 elsewhere. `/r/<sub>.json` without a sort is Apollo's default sort for that subreddit.

| Legacy | `SubredditFeedSdui` | Seen |
|---|---|---|
| `best` (and no sort) | `sort: BEST` | Yes (`subreddit-feed`) |
| `hot` | `sort: HOT` | Yes |
| `new` | `sort: NEW` | Yes |
| `top?t=week` | `sort: TOP`, `time: WEEK` | Yes |
| `top?t=hour/day/month/year/all` | `time: HOUR`, `DAY`, `MONTH`, `YEAR`, `ALL` | `ALL` seen; the others follow the pattern, unconfirmed |
| `rising`, `controversial` | not captured | Decline until a replay confirms the enum value |

Other sorts send `time: ALL`, as the replays did. Multireddits (`/r/a+b/…`) and `/r/all` aren't covered: decline.

## Calls

`SubredditFeedSdui` with `subredditName`, `sort`, `time`, an empty `filterPosts`, and on later pages `after` plus `distance: 3`. Copy the remaining variables from `subreddit-feed-sorts/replay-desktop-web/03-SubredditFeedSdui.request.json`. Then `FeedPostDetailsByIds` for the page's post IDs not already in the store.

## Feed page algorithm

Feed calls return pages of their own size: about 8–9 posts on a first call and 29–30 on a call with `after` (every feed fixture). A legacy page is Apollo's `limit` (usually 25). For a legacy request:

1. **Leftovers first.** If the store holds posts fetched for this feed (same endpoint, sort, range and account) after the requested `after`, start with those.
2. **Feed calls** until there are `limit` posts or `pageInfo.hasNextPage` is false. The first call has no `after` when Apollo sent none; otherwise `after` = the base64 of the last post Houston has (the leftovers' last post, or Apollo's `after` fullname). Following calls use the previous reply's `pageInfo.endCursor`. Feed cursors have round-tripped in every replay; a cursor made from a fullname that wasn't a page end hasn't been tested, so prefer stored leftovers, and when Houston must build one, check the reply doesn't repeat posts already returned.
3. **Pick the posts.** From `elements.edges[].node`, keep units whose `groupId` is a plain post fullname (`t3_` followed by base-36 only). Drop ad units (`t3_<id>-<uuid>`; note that ordinary post units also carry an `adPayload` object, so don't use it to detect ads), `CellGroup` sort headers, community recommendations (`CarouselCommunityRecommendationsFeedUnit`), carousels and previews. A crosspost unit's own `groupId` is the crosspost; its `cells[].innerPost` is the parent, which comes in the post's `crosspostRoot` anyway. Drop duplicates of posts already returned on an earlier page of the same walk.
4. **Post details.** One `FeedPostDetailsByIds` for the picked IDs that aren't in the store (the app covered 29 posts in one call), plain IDs only. Render each per [`things.md`](../things.md) "Post", in feed order.
5. **Page out.** Return the first `limit` posts. Store the rest as leftovers, keyed by the last returned post. `after` = the last returned post's fullname, or `null` when there are no leftovers and `hasNextPage` is false.
6. **Never an empty page with more to come.** Apollo ends the feed on an empty page even if `after` is set (README "What Apollo reads"). If a feed call yields no posts (only ads or units) and `hasNextPage` is true, make another call; stop after 3 empty calls and return `after: null`.

Cost: a 25-post first page is 2 feed calls + 1 details call; later pages are usually 1 + 1, since a 30-post call covers a page and leaves 5.

## Reply

```json
{"kind": "Listing", "data": {"after": "t3_…", "before": null, "dist": <n>, "modhash": "", "geo_filter": "", "children": [{"kind": "t3", "data": {…}}, …]}}
```

`before` is always `null` (Apollo doesn't page backwards here).

## Fixtures

| Fixture | Covers |
|---|---|
| `subreddit-feed/ios-2026.46.0-2026-11-24` | Small subreddit, `BEST`, two pages (the second has `hasNextPage: false`); `expected/r-testsubreddit-best.json` (Apollo's `limit=12` first page) and `-best-2.json` (the next, `limit=25`) |
| `subreddit-feed/replay-desktop-web` | The same with the web token; `expected/r-testsubreddit-best.json` with `limit=25` |
| `subreddit-feed-sorts/ios-2026.46.0-2026-11-24` | Busy subreddit: `BEST`, `HOT` (two pages), `NEW`, `TOP` with `ALL` and `WEEK`; ad units |
| `subreddit-feed-sorts/replay-desktop-web` | `HOT` two pages, `NEW`, `TOP` week, with `expected/r-oddlysatisfying-hot.json`, `-hot-2.json`, `-new.json`, `-top.json` |

## Test notes

- Hot, Best and Top are ranked server-side and can differ between the GraphQL and legacy calls taken seconds apart; compare the overlap of IDs and the fields of shared posts, not the order. New should match in order.
- Check the algorithm on the fixtures' call sequence: page 1 from calls 1+2 (8 + 29 posts) gives 25 posts and 12 leftovers; page 2 starts with the leftovers.
