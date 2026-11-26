# `/api/v1/user/<name>/trophies`

A user's trophy case. The legacy read returns 403 to cookie requests on both www and oauth.reddit.com, so for API-Key-Free accounts GraphQL is the only source, and there is no captured legacy reply to compare with.

## Calls

`UserTrophies` with `name`. Reply root `redditorInfoByName.trophies[]`. (`UserPublicTrophies`, which the app also sends, is the newer achievements case; not part of the legacy endpoint.)

## Reply

Sources: Reddit's API documentation and Apollo's trophy model, not a capture; tests check the shape below but have no legacy file to compare values with. Legacy shape:

```json
{"kind": "TrophyList", "data": {"trophies": [{"kind": "t6", "data": {…}}, …]}}
```

Each trophy, per Apollo's model ([`apollo-notes.md`](../apollo-notes.md) "Models"):

| Legacy | Source |
|---|---|
| `name` | `name` |
| `description` | `description` |
| `icon_70` | `icon70Url` |
| `icon_40` | Decision: `icon70Url` too (GraphQL has one size) |
| `award_id` | `trophyId` |
| `url` | `url` |

Apollo's model has no `id` or `created_utc` key for trophies, so `grantedAt` isn't used.

## Fixtures

`user/*` and `user-self/*` hold `UserTrophies` (15 and 4 trophies; some with null `description`, `trophyId` and `url`). No `expected/` file: the legacy read is blocked.

## Test notes

Since there's no legacy reply, test that every trophy renders with the fields above and that Apollo shows them (in the simulator, when the endpoint is first run).
