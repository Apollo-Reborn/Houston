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

`time` per sort, as captured: none for `BEST` (`subreddit-feed/*`, `subreddit-feed-sorts/ios-…/04`), `ALL` for `HOT` and `NEW` (what the replays sent; the app sent `HOT` once without `time`, then again with `ALL`), the range for `TOP`. Multireddits (`/r/a+b/…`) and `/r/all` aren't covered: decline. Other parameters, as decisions: `before` (paging backwards) → decline; `count` and `show` → ignored (Apollo doesn't send `count`, [`apollo-notes.md`](../apollo-notes.md) "Listings and paging"); `limit` over 100 → treated as 100; no `limit` → 25. `raw_json` and `api_type` come with Apollo's requests and change nothing Houston renders; `sort` in the query is accepted only when it repeats the path's sort (Apollo's paging can send it back). Any other parameter → decline `unsupported` (decision: it may change the reply in a way Houston doesn't render, so the `.json` route answers). This holds for every feed endpoint built on this one (`popular.md`, the front page). Apollo's popular and front-page requests haven't been captured with Houston on, so if they carry another parameter (`geo_filter`, `sr_detail`), every page falls back; check the tweak's log before adding one here.

## Calls

`SubredditFeedSdui` with `subredditName`, `sort`, `time`, an empty `filterPosts`, and on later pages `after`. Decision: no top-level `distance`. The app never sends one: the `distance` it sends on later pages is inside `adContextInput` (values 0 to 3, an ad setting), and only one replay request put `distance: 3` at the top level (`subreddit-feed-sorts/replay-desktop-web/05`); 11 of the 12 captured page-2 requests have none. Copy the remaining variables from `subreddit-feed-sorts/replay-desktop-web/03-SubredditFeedSdui.request.json`, except `feedContextInput.navigationSessionId` ("The navigation session" below). Then `FeedPostDetailsByIds` for the page's post IDs not already in the store.

**The navigation session.** `feedContextInput.navigationSessionId` in every feed fixture is `00000000-0000-4000-8000-000000000000`: the scrubber's placeholder, not a value to send. The app makes one up per visit to a feed, and the replay tool sends a new UUID with every feed call (`{uuid}` in `tools/refresh/scenarios/subreddit-feed.json`, in capitals).

The server keeps a `BEST` feed per `navigationSessionId` and answers a first-page call from it, whatever `subredditName` the call names. Seen in the tweak on 2026-12-05 (web token, every call carrying the placeholder): after one subreddit's `BEST` feed, `SubredditFeedSdui` with `sort: BEST` for two other subreddits returned the first subreddit's posts, at once and still two minutes later; only the ad units differed. Ten minutes after a subreddit's `BEST` feed, with no feed call in between, another subreddit's call returned its own posts. With calls in between it lasted longer: a call 9 minutes 37 seconds after the feed began still returned it, and so did one 48 seconds after that, 10 minutes 26 seconds in. So the server lets the feed go about ten minutes after the session's last feed call, and each call renews it. The same calls with a new `navigationSessionId` returned the subreddit asked for, and so did a second page asked with the session of its first. A new `feedSlotIndexData.feedCorrelationId` alone changed nothing. `HOT`, `NEW` and `TOP` returned the subreddit asked for even with the placeholder, and `PopularFeedSdui` wasn't affected by a subreddit's feed.

Decision: every walk has its own navigation session, for every feed that uses this algorithm (subreddit, popular, front page, a user's posts) and every sort. A walk is a first page and the pages that continue it, each asked with the `after` the page before it handed out. It isn't the feed: the same feed open in two views is two walks ("The walk's returned IDs" below).

- A request with no `after` starts a walk, so it gets a new session: a random UUID in capitals, as the replay tool sends.
- Every feed call of that request carries it, and so do the walk's later pages. A page that hands out an `after` stores the session under that `after`, with the page's returned IDs, and the request that sends the `after` back takes the session from there. The session is found by the `after`, never by the feed alone: a second view of the same feed starts its own walk with its own session, and the first view's next page still carries the first view's.
- A request whose `after` leads to no stored page (it expired, the app restarted, or Houston didn't hand it out and the feed has no page stored) gets a new one, which is stored for the pages after it.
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

**The walk's returned IDs.** Decision: the store keeps the IDs of the posts a walk has returned, page by page, with the walk's navigation session ("Calls"), so a later page finds both from its `after` (README "Store and cache"). A walk is the pages that continue one another, not the feed (`account`, path, `sort`, `t`): a feed can have several walks stored at once.

- **What is stored.** A page that goes out with an `after` is stored under the key (`account`, path, `sort`, `t`, that `after`), the key its leftovers have (step 5): the IDs it returned, the session its feed calls carried, the `after` it was asked with (none for a first page), and the `after` of the stored page it continued (none for a page that continued no stored page; usually the `after` it was asked with, but not always, below). The feed also remembers the `after` of the page it stored last. A page that goes out with `after: null` stores nothing, since nothing continues it, and neither does a request that declines before its page goes out.
- **What a request reads.** A request with `after` continues the page stored under that `after`. Its session is that page's. Its returned IDs are that page's and those of the pages before it, found by following each page to the one it continued, newest first, until a page is missing, an `after` comes up a second time, or 1,000 IDs are collected (of the page that crosses 1,000, its last ones). Asking for a page again (a retry, or two identical requests at once) reads the same stored page, so it gives the same page.
- **A request with no `after`** starts a walk: it reads no stored page and removes none. The feed's other walks (the same feed open in a second view, or the list this view showed before a refresh) keep their pages, with their IDs and sessions. The feed does forget which page it stored last, until this walk stores one: if the request declines and `.json` answers the first page, the `after` that comes back next must not continue the list from before the refresh (next but one bullet), whose posts would be dropped from the new list as duplicates.
- **Two walks that hand out the same `after`.** Two views of one feed loaded close together usually do, and so does a refresh that returns the same first page (seen in the tweak: on 2026-12-05 two first pages of one subreddit's `BEST` feed, minutes apart and under different sessions, ended on the same post; on 2026-12-07 three first pages of a busy subreddit's `NEW` feed within 65 seconds did, and a fourth 75 seconds later ended on another). The request that sends that `after` back is the same from both, so nothing says which walk it continues. It continues the one whose page was stored last. After a refresh that is the list the view shows; for two views, the two pages ended on the same post.
- **An `after` nothing is stored under** (the page expired, the app restarted, or Houston didn't hand it out, below): the request continues the page the feed stored last, if the feed remembers one and it is still stored, with its session and its returned IDs. Otherwise nothing is dropped as a duplicate and the session is new. One exception, so that asking for such a page again gives the same page: if the page the feed stored last, or a page before it (followed back within the same limits), was itself asked with this `after`, the request is that page asked again. It takes that page's session and continues what that page continued, so that page's own posts and the later pages' aren't dropped. With two walks of the feed stored, the page the feed stored last may be the other view's; the request has nothing to tell them apart by.
- **Lifetime.** Each stored page lasts 10 minutes from when it went out, so a walk scrolled for longer checks duplicates against the pages of its last 10 minutes.

**An `after` Houston didn't hand out** (no leftovers stored under it, e.g. after a `.json` fallback page or an app restart): build the cursor from the fullname as in step 2. Drop the reply's posts that are in the returned IDs of the walk the request continues (above); if every post of the reply is dropped that way, decline, so the `.json` route answers.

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
