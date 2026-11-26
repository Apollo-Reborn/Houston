# `/search.json`

Post search, across Reddit or within a subreddit. [`subreddits-search.md`](subreddits-search.md) and [`users-search.md`](users-search.md) use the same operation.

Apollo's legacy searches only worked on oauth.reddit.com in the captures (www gave the block page), so the `.json` fallback is thin here.

## Request

`GET /search.json?q=<query>&type=link&sort=<sort>&t=<range>&limit=25&after=<token>&raw_json=1`, or `/r/<sub>/search.json?…&restrict_sr=1` (from `search/replay-desktop-web/meta.json`).

## Calls

`SearchDynamic` with `query` and two key/value lists (copy the rest from `search/replay-desktop-web/03-SearchDynamic.request.json`, the first Posts page):

- `searchComponentOptions`: `pane: posts`, plus the captured `mode`, `treatment`, `include_spellcheck`, `translated`, `pref_allow_nsfw`, `is_eligible_for_kwf`; on later pages an `after` entry with the previous `pageInfo.endCursor`.
- `filters`, as captured per page:
  - first page, relevance: `safe_search: auto` only (`search/replay-desktop-web/03`; iOS `04`);
  - every later page, and any page with a sort: `safe_search: auto` plus the `SearchAppliedState` entries (`component: SearchAppliedState`, `experience_selection: posts_v2`, `experience_version: default`, `structure_type: search`), and `sort` when there is one (replay `05`, a later page without a sort; replay `07`, a first page sorted New; iOS `05` and `12`).
- The All pane (`pane: ""` or `all`, `safe_search: unset`, `01`) is the app's mixed results page; Houston doesn't use it.

| Legacy `sort` | `filters` `sort` | Seen |
|---|---|---|
| `relevance` (default) | none | Yes |
| `new` | `NEW` | Yes |
| `top`, `comments`, `hot` (with `t`) | not captured | Decline |

Restricting to a subreddit hasn't been captured; decline `restrict_sr` until a replay shows the filter. Other inputs, as decisions (none captured):
- `/r/<sub>/search.json` without `restrict_sr`: decline too, since what it searches on the GraphQL side isn't known.
- `type` other than `link` (or absent, which legacy treats as several types): decline. Apollo's subreddit and user searches use their own endpoints.
- `t`: ignored for `relevance` and `new`; the sorts that use it decline anyway (table above).
- A token whose stored query, pane or sort differs from the request's: treated as a missing token (README "Cursors": an empty page with `after: null`).

Replies are `search.dynamic.components.main.edges[].node.children[]`. For this endpoint keep `SearchPost`, `SearchPostWithContentPreview` and `SearchCrosspost` (each has the post under `post`); drop `SearchQuerySuggestion`, `SearchCommunity` (the All pane's community row) and other extras.

**A page holds 7 posts** and there's no page-size variable. A search result's `post` lacks fields Apollo reads (`voteState`, `isSaved`, `upvoteRatio`, `isLocked`, `isStickied`, moderation fields), so after collecting the IDs, fetch them with `FeedPostDetailsByIds` (or from the store) and render those.

## Paging

Apollo accepts a page of any size above zero (README "What Apollo reads"), so how many search calls go into one legacy page is Houston's choice. Every page also needs one `FeedPostDetailsByIds` call for the posts not already in the store. Three ways to page; the spec allows all three. Decision for the first build: adaptive; measure the others once it runs in the app.

**Adaptive (the recommended starting point):**

1. A request without `after` (the first page): one search call, 7 posts.
2. A request with `after` (the user is scrolling): 3 search calls, 21 posts, fewer when `hasNextPage` turns false.
3. One `FeedPostDetailsByIds` for the page's posts, leaving out those the store already holds (from a feed or a thread view).
4. `after` is a stored token (README "Cursors") holding the query, pane, sort and the GraphQL cursor. Each page uses whole search calls, so nothing is left over.

The first page costs 2 calls and arrives after 2; later pages cost 4 calls for 21 posts. Most searches don't go past the top results, so the cheap first page saves the most.

**Fill to `limit`:**

1. Search calls until there are `limit` posts or `hasNextPage` is false: 4 calls for 25 posts, one after another (each needs the previous cursor).
2. One `FeedPostDetailsByIds` for the posts.
3. Return `limit` posts; keep the rest (posts of the last call past `limit`) in the token with the search cursor.

About 5 calls per page: the cheapest per post for a user who scrolls far, but the first page waits on 5 calls.

**One search call per page:** 7 posts for 2 calls per page. The simplest, but about 8 calls for 25 posts and the most page requests while scrolling.

In every mode:

- **Never return an empty page with an `after`.** Apollo ends the list on a page with no items, whatever `after` says ([`apollo-notes.md`](../apollo-notes.md) "Listings and paging"). If a search call's results are all dropped extras, make another call before replying, or reply with `after: null` once `hasNextPage` is false.
- The cursor is opaque base64 JSON and can't be rebuilt from a post ID, so a missing or expired token ends the list.

**To check in the simulator** before choosing a small first page: when 7 posts don't fill the screen (iPad, compact mode), Apollo must request the next page by itself. Apollo loads more when the last row appears, which should happen at once, but that hasn't been tested. If it doesn't, make the first page 2 search calls (14 posts).

## Reply

A `Listing` of `t3` (per [`things.md`](../things.md) "Post"), `after` = the token or `null`.

## How it compares

Sorted New, the results matched legacy (the first 5 posts identical and in order). By relevance they barely overlap (2 of 25): GraphQL ranks differently. Not a bug to fix; record it in the endpoint's notes for users.

## Fixtures

| Fixture | Covers |
|---|---|
| `search/ios-2026.46.0-2026-11-24` | All pane (two more pages), Posts (three more pages), Communities, Media, Comments, People, Posts sorted New |
| `search/replay-desktop-web` | The same tabs with the web token (`SearchPostWithContentPreview` appears); `expected/search.json` (relevance), `search-2.json` (its next page), `search-3.json` (New), plus the community and people searches |

Media (`post_types` filter) and Comments panes have no legacy counterpart Apollo uses; they're not translated.
