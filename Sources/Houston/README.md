# The Houston library

Houston answers Apollo's legacy Reddit requests from Reddit's GraphQL API without doing any networking itself. The tweak calls one entry point per round: Houston either returns GraphQL requests (`steps`) for the tweak to send, a legacy reply, or a decline that sends the tweak to its `.json` route. [`spec/README.md`](../../spec/README.md) "Interface" defines every key; this file is only a map of the code.

## Layout

| File | What it does |
|---|---|
| `Houston.swift` | The public entry points, `HoustonEntry` (Objective-C name `Houston`): `handleRound:` runs one round of a legacy request, `clearStoreForAccount:` forgets an account's stored data, `forgetFullnames:forAccount:` evicts given posts, comments and subreddits from it |
| `Core/Interface.swift` | Reads the input dictionary, builds the output dictionary, and defines the `Endpoint` protocol every legacy endpoint implements, with decline codes |
| `Core/Engine.swift` | Routes a request to its endpoint, numbers steps `"<round>-<n>"`, matches replies to steps, retries a step once after HTTP 401, declines past 8 rounds, and serialises its own state between rounds |
| `Core/Transport.swift` | The persisted-query request body, host and headers, and how each kind of reply is classified (`spec/transport.md`) |
| `Core/Operations.swift` | Each GraphQL operation's name, hash and base variables, copied from the fixture request the endpoint spec names |
| `Core/Store.swift` | The in-memory, per-account store, with a lifetime per table, size caps shared by table group, and eviction of named entities |
| `Core/JSON.swift`, `Core/Time.swift` | Typed reads of `JSONSerialization` output, and GraphQL's ISO 8601 timestamps |
| `Endpoints/APIInfo.swift` | `/api/info.json`: request validation; for posts, store lookup, one `FeedPostDetailsByIds` batch and `PostInfoById` for what the batch leaves out; for subreddits, one `SubredditsInfoByIds` call; the reply in request order |
| `Endpoints/Comments.swift` | `/comments/<post>.json` and the single-thread form `/comments/<post>/_/<comment>.json`: request validation and sort mapping; `PostInfoById` (unless the post is stored) with Android's `PostComments` in round 1; for a single thread, the focus crop and one more round for the focused comment's reply stub; the two-listing reply |
| `Endpoints/MoreChildren.swift` | `/api/morechildren.json`: the stub's stored key (`CommentStubKey`: post, cursor, sort, parent, depth), one `PostComments` load-more with the stored cursor, and the flat `things` reply |
| `Render/SubredditInfoRenderer.swift` | A `SubredditsInfoByIds` node as a partial legacy `t5`, only the fields it has values for (`spec/endpoints/api-info.md` "Subreddit IDs") |
| `Render/PostRenderer.swift` | A post node (`SubredditPost`, `ProfilePost`, `DeletedSubredditPost`) as a legacy `t3` (`spec/things.md` "Post") |
| `Render/InlineMedia.swift` | Media embedded in a post's or comment's text: which `richtextMedia` entries are GIFs or still images, and the text with their embeds replaced by URLs (`spec/things.md` "Inline media in comments", "Inline media in self text") |
| `Render/CommentForest.swift` | The rules that turn a flat `commentForest.trees` list into the entries a reply shows: a `DeletedComment`'s ID recovered from its first child, depths derived from the parent chain, the single-thread crop and renumbering, reply-less tombstones dropped, everything at depth 10 or more folded into deep-thread stubs |
| `Render/CommentRenderer.swift` | Those entries as legacy JSON: a comment node (`Comment`, `DeletedComment`) as a `t1` (`spec/things.md` "Comment"), `more` stubs with a new stored key each, deep-thread stubs, and the nested (thread) and flat (`morechildren`) listings; stores each comment as an entity |
| `Core/FeedOperations.swift` | The operations behind the feed endpoints and `about.json` (`SubredditFeedSdui`, `PopularFeedSdui`, `FollowingFeed`, `SubredditsForNames`, `FetchStructuredStyleAndWidgets`), copied from the fixture requests their specs name, and those endpoints' entries in the engine's endpoint and operation lists |
| `Endpoints/FeedPage.swift` | The feed page algorithm the feed endpoints share (`spec/endpoints/subreddit-listing.md`): the listing parameters, leftovers first, up to 4 feed calls from the server's cursors, ads and other units dropped, one `FeedPostDetailsByIds` for the page, `after`, and each walk's pages, stored under the `after` they hand out, where the request that sends it back finds the walk's returned IDs and navigation session |
| `Endpoints/SubredditListing.swift` | `/r/<sub>/<sort>.json` and `/r/<sub>.json`: the sort and range mapping onto `SubredditFeedSdui`, and the declines (`rising`, `controversial`, `/r/all`, multireddits) |
| `Endpoints/SubredditAbout.swift` | `/r/<sub>/about.json`: store lookups for the node and the 256 px icon, one round of `SubredditsForNames` and `FetchStructuredStyleAndWidgets` (the icon, falling back to the node's 64 px one), and the cases only legacy answers |
| `Endpoints/Popular.swift` | `/r/popular/hot.json`: `PopularFeedSdui` through the feed page algorithm; other sorts and a region filter decline |
| `Endpoints/FrontPage.swift` | `/best.json`: `FollowingFeed` through the feed page algorithm; the other front-page sorts decline |
| `Render/SubredditRenderer.swift` | A `SubredditsForNames` node as a whole legacy `t5` (`spec/things.md` "Subreddit"), with the defaults for sources a node lacks |

## How a request runs

1. Round 1: the engine finds the endpoint whose `handles(method:path:)` matches and calls its `start`. A path no endpoint handles declines `unsupported`.
2. The endpoint answers `.calls` (GraphQL calls, plus its own state as JSON), `.reply` or `.decline`. For `.calls`, the engine turns each call into a step and wraps the endpoint's state in its own, which the tweak hands back unchanged.
3. Later rounds: the engine classifies each step's reply. A 401 sends that step again with `retry: "new-token"` and keeps the other replies in state; any other failure declines the whole request. Once every step has a usable reply, the engine calls the endpoint's `resume` with the roots by call key. A call the endpoint planned as `optional` (one whose failure its spec names a safe partial reply for) doesn't decline the request when it fails: `resume` gets the results without that call's key.

Nothing a request needs between rounds comes from the store: the store only holds what later requests may reuse.

## Adding an endpoint

- Add a type conforming to `Endpoint` under `Endpoints/` and list it in `Engine.endpoints`.
- Add its operations to `Operations` (and to `Engine.operations`), copying the hash and variables from the fixture request its spec names.
- Add any store rows it needs as `Store.Table` cases, each with its lifetime and cap group.
- Renderers go under `Render/`.

## Rules

Foundation only, Swift 5.9, iOS 14 and later; no Swift concurrency and no Combine; no networking. See [`CONTRIBUTING.md`](../../CONTRIBUTING.md) for where code may come from.
