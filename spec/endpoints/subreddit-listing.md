# `/r/<sub>/<sort>.json`

A subreddit's posts. This file also defines the **feed page algorithm** that [`front-page.md`](front-page.md), [`popular.md`](popular.md) and [`user-submitted.md`](user-submitted.md) reuse.

## Request

`GET /r/<sub>/<sort>.json?limit=<n>&after=<fullname>&t=<range>&raw_json=1`. `limit` varies: Apollo asked for 12 on one first page and 25 on the next (`subreddit-feed/ios-2026.46.0-2026-11-24/meta.json`), 25 elsewhere. Every captured request named a sort. Decision: `/r/<sub>.json` without one maps to `BEST`, as the table says; it hasn't been captured.

| Legacy | `SubredditFeedSdui` | Seen |
|---|---|---|
| `best` (and no sort) | `sort: BEST` | Yes (`subreddit-feed`) |
| `hot` | `sort: HOT` | Yes |
| `new` | `sort: NEW` | Yes |
| `top?t=week` | `sort: TOP`, `time: WEEK` | Yes |
| `top?t=hour/day/month/year/all` | `time: HOUR`, `DAY`, `MONTH`, `YEAR`, `ALL` | `ALL` seen; the others follow the pattern, unconfirmed |
| `top` without `t` | `time: DAY` | Decision, not captured (Apollo sent `t` with every `top`) |
| `rising`, `controversial` | not captured | Decline until a replay confirms the enum value |

`time` per sort, as captured: none for `BEST` (`subreddit-feed/*`, `subreddit-feed-sorts/ios-…/04`), `ALL` for `HOT` and `NEW` (what the replays sent; the app sent `HOT` once without `time`, then again with `ALL`), the range for `TOP`. Multireddits (`/r/a+b/…`) and `/r/all` aren't covered: decline. Other parameters, as decisions: `before` (paging backwards) → decline; `count` and `show` → ignored (Apollo doesn't send `count`, [`apollo-notes.md`](../apollo-notes.md) "Listings and paging"); `limit` over 100 → treated as 100; no `limit` → 25.

## Calls

`SubredditFeedSdui` with `subredditName`, `sort`, `time`, an empty `filterPosts`, and on later pages `after`. Decision: no top-level `distance`. The app never sends one: the `distance` it sends on later pages is inside `adContextInput` (values 0 to 3, an ad setting), and only one replay request put `distance: 3` at the top level (`subreddit-feed-sorts/replay-desktop-web/05`); 11 of the 12 captured page-2 requests have none. Copy the remaining variables from `subreddit-feed-sorts/replay-desktop-web/03-SubredditFeedSdui.request.json`, except `feedContextInput.navigationSessionId` ("The navigation session" below). Then `FeedPostDetailsByIds` for the page's post IDs not already in the store.

**The navigation session.** `feedContextInput.navigationSessionId` in every feed fixture is `00000000-0000-4000-8000-000000000000`: the scrubber's placeholder, not a value to send. The app makes one up per visit to a feed, and the replay tool sends a new UUID with every feed call (`{uuid}` in `tools/refresh/scenarios/subreddit-feed.json`, in capitals).

The server keeps a `BEST` feed per `navigationSessionId` and answers a first-page call from it, whatever `subredditName` the call names. Seen in the tweak on 2026-12-05 (web token, every call carrying the placeholder): after one subreddit's `BEST` feed, `SubredditFeedSdui` with `sort: BEST` for two other subreddits returned the first subreddit's posts, at once and still two minutes later; only the ad units differed. Ten minutes after a subreddit's `BEST` feed, with no feed call in between, another subreddit's call returned its own posts. With calls in between it lasted longer: a call 9 minutes 37 seconds after the feed began still returned it, and so did one 48 seconds after that, 10 minutes 26 seconds in. So the server lets the feed go about ten minutes after the session's last feed call, and each call renews it. The same calls with a new `navigationSessionId` returned the subreddit asked for, and so did a second page asked with the session of its first. A new `feedSlotIndexData.feedCorrelationId` alone changed nothing. `HOT`, `NEW` and `TOP` returned the subreddit asked for even with the placeholder, and `PopularFeedSdui` wasn't affected by a subreddit's feed.

Decision: every walk has its own navigation session, for every feed that uses this algorithm (subreddit, popular, front page, a user's posts) and every sort:

- A request with no `after` starts the walk over, so it gets a new session: a random UUID in capitals, as the replay tool sends.
- Every feed call of that request carries it, and so do the walk's later pages: the store keeps it with the walk, for as long as the walk's returned IDs ("The walk's returned IDs" below).
- A request with `after` whose walk has no session stored (expired, app restarted, an `after` Houston didn't hand out) gets a new one, which is stored for the pages after it.
- The placeholder is never sent.

`sessionStartTime` and `feedCorrelationId` go out as captured.

Decision (not captured): a null `subredditV3` (an unknown, banned or private subreddit) declines with `code: "not-found"`; any top-level `errors` declines `failed` ([`transport.md`](../transport.md)). The same applies to the other feeds' roots (`homeV3`, `popularV3`, `profileFeed`).

## Feed page algorithm

Feed calls return pages of their own size: on a first call 6–7 posts plus about 2 ad units, on a call with `after` 25 posts plus 4–5 ads (every feed fixture; the small test subreddit had 6 and then its last 11). A legacy page is Apollo's `limit` (usually 25). For a legacy request:

1. **Leftovers first.** If the store holds posts fetched for this feed (same endpoint, sort, range and account) after the requested `after`, start with those.
2. **Feed calls** until there are `limit` posts or `pageInfo.hasNextPage` is false. The first call has no `after` when Apollo sent none; with leftovers, it continues from the cursor stored with them (step 5); otherwise `after` = the base64 of Apollo's `after` fullname. Following calls use the previous reply's `pageInfo.endCursor` **as the server sent it**. That cursor is usually the base64 of the reply's last post, but not always: in `subreddit-feed-sorts/replay-desktop-web/05-SubredditFeedSdui.response.json` it decodes to a `t3_` that's in no unit of the reply (1 of 29 feed replies). So Houston never rebuilds a cursor from the last post it saw. A cursor built from a fullname Apollo sent (no leftovers stored for it) hasn't been tested except where that fullname was an `endCursor`; check the reply doesn't repeat posts already returned (below).
3. **Pick the posts.** From `elements.edges[].node`:
   - **Drop ads.** An ad unit's `groupId` is a plain `t3_…` like a post's, so it can't be told apart by `groupId`. Its `id` (base64) decodes to `t3_<id>-<uuid>`, and its first cell is an `AdMetadataCell`. Drop a unit when either holds. In every feed fixture the two agree (66 ad units, `home-feed` included); a non-null `adPayload` also marks them, but isn't used as the test. Example: `following-feed/replay-desktop-web/01-FollowingFeed.response.json`, `edges[1]` and `edges[5]`, which are also absent from the following `02-FeedPostDetailsByIds` call's `ids`.
   - **Keep posts:** units whose `groupId` is a plain post fullname (`t3_` followed by base-36 only).
   - **Drop everything else:** sort headers (`groupId` `sortcell` in subreddit feeds, `sort_cell` in profile feeds), `ProfileVisibilityBannerUnit`, community recommendations (`CarouselCommunityRecommendationsFeedUnit`), carousels (`PostCarousel`) and previews (`PostPreviewComponent`). Decision: drop any unit type not named here too. A crosspost unit's own `groupId` is the crosspost; its `cells[].innerPost` is the parent, which comes in the post's `crosspostRoot` anyway. Drop duplicates of posts already returned on an earlier page of the same walk, using the walk's returned IDs (below).
4. **Post details.** One `FeedPostDetailsByIds` for the picked IDs that aren't in the store (the app covered 29 posts in one call), plain IDs only. Render each per [`things.md`](../things.md) "Post", in feed order. Decision: a picked post missing from the details reply (or `null` there) is left out, with no `PostInfoById` fallback (none captured; a feed post that vanished between the two calls is rare, and the page stays one round shorter).
5. **Page out.** Return the first `limit` posts. `after`:
   - with leftovers: the last returned post's fullname. Store the leftovers, together with the last feed call's `endCursor` (to continue after them), under the key (`account`, path, `sort`, `t`, that `after`);
   - without leftovers and `hasNextPage` true: the decoded `endCursor` of the last feed call (a fullname, which Apollo treats as opaque), so the next request re-encodes exactly the server's cursor;
   - otherwise `null`.

   `limit` isn't part of the key: a later page may ask for a different size.
6. **Budget.** Decision: at most 4 feed calls per legacy request (plus the details call); stop there and page out what there is.
7. **Never an empty page with more to come.** Apollo ends the feed on an empty page even if `after` is set ([`apollo-notes.md`](../apollo-notes.md) "Listings and paging"). If a feed call yields no posts (only ads or units) and `hasNextPage` is true, make another call; these extra calls count toward the budget of step 6 (decision); when the budget is spent with no post yet, return an empty page with `after: null`.

**The walk's returned IDs.** Decision: the store keeps, per walk, the IDs of the posts returned so far (README "Store and cache"). A walk is (`account`, path, `sort`, `t`); a request with no `after` starts it over and clears the list. The walk's navigation session ("Calls") is kept beside the list, renewed when the walk starts over. It is stored when a page goes out, with that page's IDs, so a request that declines before its page goes out leaves none. Each page adds its returned IDs. When the list is missing (expired, app restarted), nothing is dropped as a duplicate.

**An `after` Houston didn't hand out** (no leftovers stored under it, e.g. after a `.json` fallback page or an app restart): build the cursor from the fullname as in step 2. Drop the reply's posts that are in the walk's returned IDs; if every post of the reply is dropped that way, decline, so the `.json` route answers.

Cost: a 25-post first page is 2 feed calls + 1 details call (6 + 25 posts, 25 returned, 6 left over); later pages are usually 1 + 1, since a 25-post call plus the leftovers covers a page.

## Reply

```json
{"kind": "Listing", "data": {"after": "t3_…", "before": null, "dist": <n>, "modhash": "", "geo_filter": "", "children": [{"kind": "t3", "data": {…}}, …]}}
```

`before` is always `null` (Apollo doesn't page backwards here). Decision: `dist` = the number of children, `modhash: ""`, `geo_filter: ""`; Apollo reads none of them.

## Fixtures

| Fixture | Covers |
|---|---|
| `subreddit-feed/ios-2026.46.0-2026-11-24` | Small subreddit, `BEST`, two pages (the second has `hasNextPage: false`); `expected/r-testsubreddit-best.json` (Apollo's `limit=12` first page) and `-best-2.json` (the next, `limit=25`) |
| `subreddit-feed/replay-desktop-web` | The same with the web token; `expected/r-testsubreddit-best.json` with `limit=25` |
| `subreddit-feed-sorts/ios-2026.46.0-2026-11-24` | Busy subreddit: `BEST`, `HOT` (two pages), `NEW`, `TOP` with `ALL` and `WEEK`; ad units |
| `subreddit-feed-sorts/replay-desktop-web` | `HOT` two pages, `NEW`, `TOP` week, with `expected/r-oddlysatisfying-hot.json`, `-hot-2.json`, `-new.json`, `-top.json` |

## Test notes

- Hot, Best and Top are ranked server-side and can differ between the GraphQL and legacy calls taken seconds apart; compare the overlap of IDs and the fields of shared posts, not the order. New should match in order.
- Check the algorithm on the fixtures' call sequence: in `subreddit-feed-sorts/ios-2026.46.0-2026-11-24`, Hot page 1 from calls 09 and 12 (6 + 25 posts after dropping 2 + 4 ads) gives 25 posts and 6 leftovers; page 2 starts with the leftovers.
