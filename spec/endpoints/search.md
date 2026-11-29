# `/search.json`

Post search, across Reddit or within a subreddit. [`subreddits-search.md`](subreddits-search.md) and [`users-search.md`](users-search.md) stay on iOS `SearchDynamic`; this endpoint uses Android's `SearchPosts`.

Apollo's legacy searches only worked on oauth.reddit.com in the captures (www gave the block page), so the `.json` fallback is thin here.

## Request

`GET /search.json?q=<query>&type=link&sort=<sort>&t=<range>&limit=25&after=<token>&raw_json=1`, or `/r/<sub>/search.json?…&restrict_sr=1` (from `search/replay-desktop-web/meta.json`).

## Calls

**Decision: Android `SearchPosts`** (template `catalog/android-2026.46.0/SearchPosts.request.json`) replaces iOS `SearchDynamic`'s 7-post pages and the multi-call walk. Observed in `search-android/replay-android-web`: every call returned exactly `pageSize` posts (25), and its order matched legacy's closely ("How it compares").

1. **`SearchPosts`** with:
   - `query`: Apollo's `q`, unchanged;
   - `productSurface: "search"`. Observed: accepted (every call in `search-android`); the value the app sends isn't known, decision;
   - `pageSize`: Apollo's `limit`, capped at 100 (decision: legacy's own cap; 10, 25, 50 and 100 were each returned exactly, per the template's provenance note); no `limit` → 25;
   - `afterCursor`: on later pages, the stored GraphQL cursor (below);
   - `filters`: the sort and time range as key/value pairs (table below), plus `subreddit_names` for `restrict_sr=1` (below). These are the keys and values the reply's own `search.dynamic.modifiers.localModifiers` lists as the sort and time menus (`search-android/replay-android-web/01`). Decision: the separate `sort` variable isn't sent.
2. **`FeedPostDetailsByIds`** for the page's post IDs that aren't in the store, as in [`api-info.md`](api-info.md) "Calls" (one batch of up to 100). Decision, because `SearchPosts`' post node is close to the details node but lacks fields Apollo renders ("The post node" below). Render the details nodes per [`things.md`](../things.md) "Post", in `SearchPosts`' order.

Two calls in two rounds per legacy page of 25 (the iOS walk took 4 calls for 21).

Reply root: `search.general.posts`: `edges[].node` (a `SubredditPost` in every result captured), `pageInfo` and `feedMetadata`. `feedMetadata.appliedSort` names the sort the server used (`null` for relevance, `timestamp` for new, `hot`, `upvotes` for top, `comments`), and `feedMetadata.appliedFilters` the time range and NSFW setting; they're a cross-check, not rendered.

| Legacy `sort` | `filters` | Observed against legacy (`search-android/replay-android-web`) |
|---|---|---|
| `relevance` (default) | `sort: RELEVANCE` | Page 1: the same 25 posts in the same order |
| `new` | `sort: NEW` | Pages 1 and 2: the same 25 each, in order |
| `hot` | `sort: HOT` | The same 25, in order |
| `top` | `sort: TOP` | 23 of 25 shared, the shared ones in the same order, the first 6 identical |
| `comments` | `sort: COMMENTS` | 23 of 25 shared, in the same order, the first 10 identical |

| Legacy `t` (with `top`) | `filters` | Observed |
|---|---|---|
| `week` | `time_range: week` | The same 25 as legacy, in order |
| `all` | `time_range: all` | The same as `top` without `t`, on both sides |
| `hour`, `day`, `month`, `year` | `time_range: hour` / `day` / `month` / `year` | Listed by the reply's own time menu; not replayed |

Decision: `t` is sent only with `top` and `comments` (with `relevance`, `new` and `hot` it's ignored, as the reply's own sort menu clears `time_range` for `hot` and `new`). `top` and `comments` without `t` send no `time_range` (observed for `top`: the server applied `all`, as legacy does).

**Restricting to a subreddit.** `/r/<sub>/search.json?restrict_sr=1` adds the filter `{key: "subreddit_names", value: "<sub>"}` and leaves `q` as it is. It's the filter the Reddit iOS app sends when searching inside a subreddit (a capture of the app; its `SearchDynamic` request kept the query untouched). Observed in `search-android-subreddit/replay-android-web`, on the busy subreddit:
- sorted new: the same 25 posts in the same order as legacy `restrict_sr=1&sort=new`, all from that subreddit;
- by relevance: 23 of 25 shared with legacy, the shared ones in order, the first 9 identical, all from that subreddit;
- the reply echoes the filter in `appliedState.filters` and `feedMetadata.appliedFilters`.

Decision: a query holding its own `subreddit:` term goes through unchanged, with or without the filter (not captured). Without `restrict_sr`, decline (decision: what it searches isn't known).

Note: putting ` subreddit:<sub>` in the query gave the same 25 posts as the filter, sorted new (`search-android-subreddit`, and `search-android` against legacy). It isn't used: the filter is what the app sends and keeps the query as the user typed it.

**NSFW.** Decision: send no `safe_search` or `nsfw` filter. Observed: with none, the server applied `safe_search: off` (`appliedState`), and the result sets equalled legacy's (which Apollo sends without `include_over_18`). `safe_search: on` and `off` gave the same 25 posts as each other and as legacy with `include_over_18=on`, but this query's relevance results held no NSFW post, so whether the default hides any isn't shown. Unverified: a query with NSFW results.

Other inputs, as decisions (none captured):
- `type` other than `link` (or absent, which legacy treats as several types): decline. Apollo's subreddit and user searches use their own endpoints.
- A token whose stored query, sort or `t` differs from the request's: treated as a missing token (README "Cursors": an empty page with `after: null`).

### The post node

Observed: `SearchPosts`' node is Android's post fragment. Against `FeedPostDetailsByIds` for the same 25 posts (`search-android/replay-android-web`, calls 01 and 02), it differs in what [`things.md`](../things.md) "Post" reads:
- `postTitle` instead of `title`;
- `authorInfo.name` instead of `authorInfo.displayName` (as Android's comment nodes, [`things.md`](../things.md) "Comment" `author`);
- no `isOriginalContent` (legacy had `is_original_content: false` on all 275 results), and no `authorOnlyInfo` (`send_replies`);
- `media` without `previewMediaId` (`preview.images[0].id`) and with `obfuscated_still` in place of `obfuscated`;
- `content.richtextMedia` entries without sized renditions or `mp4Url` (`media_metadata` `p` and `s.mp4`, "Inline media in self text");
- `media.packagedMedia` with `muxedMp4s` only and no `playbackMp4s`, and 2 of 36 videos with empty `muxedMp4s`, so `reddit_video.fallback_url` has no source there;
- smaller `subreddit`, `authorInfo` and `flair.template` objects. Its template has no `backgroundRGBA` (only `backgroundColor`, for example `"transparent"`), so flair backgrounds come from the details call ([`things.md`](../things.md) "Flair colours"). If the details call is ever dropped, some posts use a template whose background shows up in other operations (33 of the 249 distinct `SearchPosts` posts paired with legacy, counting link or author flair, against templates with a `backgroundRGBA` in any other fixture reply), so the store could remember backgrounds by template ID (not decided);
- missing nothing else the Post table reads.

Everything else the table reads is there under the same name. So the node could be rendered directly with those fields defaulted, saving the details call; decision: not for the first build, so that every post goes through the one tested `FeedPostDetailsByIds` mapping. Revisit if the second round proves slow. The SearchPosts template's `include…` flags (for example `includePlaybackMp4s`) weren't varied.

## Paging

Decision: one `SearchPosts` call per legacy page, `pageSize` = `limit`; nothing is left over, so there are no stored leftovers.

`pageInfo.endCursor` is the base64 of the index of the page's last result (`MjQ=` = `24` after the first 25, `NDk=` = `49` after the second; `search-android/replay-android-web`), and page 2 shared no post with page 1, for relevance and for new. Decision: `after` stays a stored token (README "Cursors") holding the query, sort, `t` and the cursor, rather than an offset Apollo could carry, because the cursor format isn't documented and the token also guards against a changed query.

**Never return an empty page with an `after`.** Apollo ends the list on a page with no items, whatever `after` says ([`apollo-notes.md`](../apollo-notes.md) "Listings and paging"). With `hasNextPage` false, reply `after: null`.

## Reply

A `Listing` of `t3` (per [`things.md`](../things.md) "Post"), `after` = the token or `null`.

## How it compares

Observed in `search-android/replay-android-web` (one query, one moment):
- Every sort's first page matched legacy's closely (table above). Relevance page 1 was identical.
- **Relevance page 2 is offset.** Android's page 2 (results 26–50) began with 8 posts that are in neither of legacy's two pages; its items 9–25 are legacy's page 2 items 1–17, in order. So legacy's second relevance page skips some results Android keeps. Not a bug to fix; tests compare relevance page 2 by overlap and order of the shared posts. New page 2 was identical.
- The iOS operation matched legacy only sorted new, and barely by relevance (2 of 25, `search/replay-desktop-web`).

## Fixtures

| Fixture | Covers |
|---|---|
| `search-android-subreddit/replay-android-web` | `SearchPosts` with the `subreddit_names` filter, sorted new and by relevance, and the `subreddit:` query form, against legacy `restrict_sr=1` new and relevance |
| `search-android/replay-android-web` | `SearchPosts`: relevance and new two pages each, hot, top, comments, top with `time_range` week and all, a `subreddit:` query, `safe_search` on and off; `FeedPostDetailsByIds` for relevance page 1; legacy `/search.json` for each, plus `restrict_sr=1` and `include_over_18=on` |
| `search/ios-2026.46.0-2026-11-24`, `search/replay-desktop-web` | iOS `SearchDynamic` (7-post pages), kept for `subreddits-search` and `users-search` and as the iOS reference; `expected/search.json`, `search-2.json`, `search-3.json` |

Media (`post_types` filter) and Comments panes have no legacy counterpart Apollo uses; they're not translated.
