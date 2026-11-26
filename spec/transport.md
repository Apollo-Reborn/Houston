# Transport

How a GraphQL call goes over the wire, who supplies the token, and what each kind of failure means. Houston itself does no networking: it returns each call as a request description (a step, see [`README.md`](README.md) "Interface"), and the tweak sends it and hands the reply back. So this file is for both sides: Houston builds requests in this shape and interprets replies by the error table; the tweak sends them as given.

## The request

Every operation is a **persisted query**: the body names the operation and carries the SHA-256 hash of a query the server already knows, with no query text.

```
POST https://gql-fed.reddit.com/
content-type: application/json
accept: application/json
<token header, below>

{"operationName": "FeedPostDetailsByIds",
 "variables": {…},
 "extensions": {"persistedQuery": {"version": 1, "sha256Hash": "<64 hex digits>"}}}
```

- **Method and path:** `POST /`, no URL query string. Every fixture request has this shape (`*/*/NN-<Operation>.request.json`: `method`, `host`, `path`, then the body's `operationName`, `variables` and `extensions`).
- **Hash:** each operation's hash is the one in its fixture request files. Until `catalog/operations.json` exists (it will hold name, hash and capture date per operation), take it from the newest fixture of that operation. The same operation has had the same hash in every capture so far.
- **Variables:** each endpoint spec says which to set; the rest are copied from the fixture request it names.
- **Host.** `gql-fed.reddit.com`, the host every replay used with the desktop-web token. `cf.gql-fed.reddit.com` (what the iOS app used) answered the same requests the same way and shares the same rate-limit counter (`api-notes.md` "Rate limits"), so it's a fallback host, not a second budget. Decision: Houston always emits `gql-fed.reddit.com`; switching hosts is the tweak's business.
- **`accept`.** Send `application/json`, as every replay did; the replies were single JSON documents. The iOS app sends `multipart/mixed;deferSpec=20220824,application/json`, which allows `@defer` replies split into multipart chunks; Houston doesn't parse multipart. A reply whose `content-type` isn't JSON is a failure (table below).
- **Other headers:** none are needed. The replays sent only `content-type`, `accept`, a user agent and the token: no cookies, device IDs or session headers (`api-notes.md` "Tokens and hosts").

## The token

- **What:** a desktop-web access token for the signed-in account.
- **Who mints it: the tweak**, never Houston. Houston never sees the token or the cookie; steps leave the token header for the tweak to add.
- **How (for the tweak):** `POST https://accounts.reddit.com/api/access_token` with the account's reddit.com cookie, the website's client ID (`0R-WAMhuoo-MyQ`) with an empty secret as the client credentials (the RFC 6749 section 2.3.1 form, as `tools/refresh/runner.py` `mint` sends them), `content-type: application/json` and the body `{"scopes":["*"]}`; the reply's `access_token` is the token. This is what `tools/refresh/runner.py` (`mint`) does.
- **Where it goes:** the standard OAuth 2 header for access tokens (RFC 6750, section 2.1), exactly as `tools/refresh/runner.py` (`_send`) sends it.
- **Lifetime:** not measured. Keep one token per account and mint a new one on HTTP 401. Minting a second token doesn't revoke the first, and a new token doesn't bring a new rate-limit budget (`api-notes.md`).

## Replies and failures

A good reply is HTTP 200 with a JSON body that has `data` with the operation's root (`postsInfoByIds`, `postInfoById`, `subredditV3`, …) and no top-level `errors`.

The tweak passes every reply to Houston, status and headers included. Houston decides what it means:

| What comes back | Seen | Meaning | Houston does |
|---|---|---|---|
| HTTP 200, `data` with the root, no `errors` | Every fixture | Success | Continue |
| HTTP 200, top-level `errors` with `PersistedQueryNotFound` (or a message saying the persisted query is unknown) | Not captured | The hash is stale: Reddit dropped this query | **Decline**, with a reason that names the operation, so the tweak can stop sending it until the catalog has a fresh hash |
| HTTP 200, top-level `errors`, other messages | `FeedPostDetailsByIds` with an ad unit's ID in the batch (api-notes "Feeds"; no fixture) | The request was rejected | **Decline** |
| HTTP 200, the root is `null` | `PostInfoById` for a gone post: not captured | The object doesn't exist | Per endpoint (e.g. `api-info` leaves the ID out) |
| HTTP 200, `data` missing, or a body that isn't JSON (including multipart) | Not captured | Unusable reply | **Decline** |
| HTTP 401 | Not captured | The token expired or was revoked | Return the same steps again with `retry: "new-token"`: the tweak mints a new token and resends once. A second 401 → **decline** |
| HTTP 403 | Not captured on GraphQL | Blocked for this client or account | **Decline** |
| HTTP 429 | Not captured on GraphQL | Out of budget | **Decline**. The tweak stops GraphQL calls for this account until `x-ratelimit-reset` has passed |
| HTTP 5xx, timeout, no connection | — | Transient | **Decline** (the tweak may retry the whole legacy request once) |
| A mutation with `ok: false` (an `OperationError` list in `errors`, `fieldErrors` for creates) | `PollVote` "Can't vote twice on a poll" (`write-poll/replay-desktop-web/01-PollVote.response.json`) | The server refused the write | Per endpoint (see the write specs) |

Rate limits: GraphQL replies carry `x-ratelimit-used`, `-remaining` and `-reset` (some accounts get none); the tweak meters them per account (`api-notes.md` "Rate limits"). Houston doesn't track the budget, but keeps each legacy request's calls few (each endpoint spec gives its cost).

Decision: "decline" on any failure, rather than a partial reply, because the tweak always has the `.json` route to fall back on, and a partial page would look to Apollo like a real (shorter) one.
