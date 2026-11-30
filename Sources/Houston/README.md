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
| `Render/SubredditInfoRenderer.swift` | A `SubredditsInfoByIds` node as a partial legacy `t5`, only the fields it has values for (`spec/endpoints/api-info.md` "Subreddit IDs") |
| `Render/PostRenderer.swift` | A post node (`SubredditPost`, `ProfilePost`, `DeletedSubredditPost`) as a legacy `t3` (`spec/things.md` "Post") |

## How a request runs

1. Round 1: the engine finds the endpoint whose `handles(method:path:)` matches and calls its `start`. A path no endpoint handles declines `unsupported`.
2. The endpoint answers `.calls` (GraphQL calls, plus its own state as JSON), `.reply` or `.decline`. For `.calls`, the engine turns each call into a step and wraps the endpoint's state in its own, which the tweak hands back unchanged.
3. Later rounds: the engine classifies each step's reply. A 401 sends that step again with `retry: "new-token"` and keeps the other replies in state; any other failure declines the whole request. Once every step has a usable reply, the engine calls the endpoint's `resume` with the roots by call key.

Nothing a request needs between rounds comes from the store: the store only holds what later requests may reuse.

## Adding an endpoint

- Add a type conforming to `Endpoint` under `Endpoints/` and list it in `Engine.endpoints`.
- Add its operations to `Operations` (and to `Engine.operations`), copying the hash and variables from the fixture request its spec names.
- Add any store rows it needs as `Store.Table` cases, each with its lifetime and cap group.
- Renderers go under `Render/`.

## Rules

Foundation only, Swift 5.9, iOS 14 and later; no Swift concurrency and no Combine; no networking. See [`CONTRIBUTING.md`](../../CONTRIBUTING.md) for where code may come from.
