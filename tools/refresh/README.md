# Fixture refresh

Refreshes fixtures by sending a scenario's requests to Reddit directly, instead of capturing the Reddit app with Proxyman. The replies go through `tools/scrub/scrub.py import` and `check` like any capture, into one folder per scenario, `fixtures/<scenario>/replay-desktop-web/`, beside the hand captures (`ios-*`) rather than over them. Python 3.9+, standard library only.

```bash
python3 tools/refresh/refresh.py list
python3 tools/refresh/refresh.py run edge-image --dry-run
python3 tools/refresh/refresh.py run edge-image
python3 tools/refresh/refresh.py compare edge-image
python3 -m unittest discover tools/refresh/tests
```

Replays use the desktop-web token, the one Houston itself will use. Its replies can differ from the iOS app's (for example, fewer comments on a thread's first page), which is what `compare` is for. Replays don't replace the hand captures.

## Setup

1. Fill in `fixtures/targets.local.json` (see [`fixtures/SCENARIOS.md`](../../fixtures/SCENARIOS.md)).
2. Copy `refresh.local.example.json` to `refresh.local.json` (gitignored) and set:
   - `cookie`: the whole `Cookie` header of a signed-in `www.reddit.com` request from the **alt** account.
   - `account_type`: what `scrub.py import --account-type` should record (`api-key-free-ratelimited` or `api-key-free`).
   - `user_agent` (optional): a browser user agent; a Safari one is used if empty.
3. Make sure `tools/scrub/scrub.local.json` lists the alt, so the import and `check` catch its name.

## What `run` does

1. Mints a desktop-web token (`POST accounts.reddit.com/api/access_token`, client `0R-WAMhuoo-MyQ`, with the cookie).
2. Runs the steps in order: GraphQL steps go to `gql-fed.reddit.com` with the token; legacy steps go to `www.reddit.com` with the cookie and `Referer: https://www.reddit.com/`. If www answers with its 403 HTML block page, the call is retried once on `oauth.reddit.com` with the cookie.
3. Writes the calls to a HAR in a temporary folder, imports it with `scrub.py import … --source <source> --date <today>` into a hidden temporary folder beside the replay, runs `check` on it, and only then swaps it in for `fixtures/<scenario>/<source>/` (and `<source>.map.local.json`, gitignored). The HAR is deleted whatever happens.

`<source>` is the scenario's `source` field, `replay-desktop-web` unless the scenario says otherwise. A scenario that replays another client's operations names its own (`"source": "replay-android-web"` for steps from `catalog/android-*` templates), so its folder sits beside the desktop-web one instead of replacing it.

Each run replaces the scenario's replay folder, so `git diff` after a refresh shows exactly what Reddit changed, and the repository keeps one copy instead of one per date. The run date is in `meta.json` (`date`). If the run stops part-way, or the import or `check` fails, nothing is replaced and the previous replay stays as it was.

The cookie and token only go into outgoing request headers. They're never printed, and the HAR leaves out `Cookie`, `Authorization` and `Set-Cookie` headers, though it's still deleted after the import.

## Budgets and pacing

The alt is rate-limited, and the budget is shared with whatever else the account is doing:

| Lane | Limit per 10 min | Calls |
|---|---|---|
| GraphQL | about 750 | GraphQL steps |
| Cookie `.json` | about 100 | Legacy steps, on www and oauth alike |

- Calls are at least `--min-interval` seconds apart (default 1.5).
- After each reply the tool reads `x-ratelimit-remaining` and `-reset`, and stops before a lane's remaining count would drop below `--safety-margin` (default 20). GraphQL replies often carry no rate-limit headers; those calls are only paced.
- A 429 stops the run at once.
- A scenario that plans more calls than a lane allows (minus the margin) is refused before anything is sent.
- `--dry-run` prints the planned calls with placeholders (no real IDs) and the call count, and checks that every target in `targets.local.json` resolves. It sends nothing and needs no cookie.

## Scenarios

Each file in `scenarios/` lists steps:

- **GraphQL:** `operationName`, `sha256Hash`, `host`, `variables`. Or, instead of `operationName` and `sha256Hash`, a `template`: a request template under `catalog/` (e.g. `"template": "catalog/android-2026.46.0/PostComments.request.json"`). The template supplies the operation name and hash, and the step's `variables` are merged over the template's: the step's value wins, and `null` removes the variable so it's sent unset. A template value that is still a `<...>` placeholder (`"t3_<post id>"`) must be set by the step, or the scenario won't load. The template's `provenance` isn't sent. `--dry-run` shows each step's template path.
- **Legacy:** `method`, `host`, `path`, `query` (and `form` for a POST read).

Strings can hold placeholders:

| Placeholder | Value |
|---|---|
| `{name}` | A target from the scenario's `targets` map (a dotted path into `targets.local.json`, or a list of paths), a built-in, or a value extracted from an earlier reply |
| `{uuid}`, `{now_iso}` | A fresh uppercase UUID per run; the current time |
| `{name\|bare}` | Without the `t3_`-style prefix |
| `{name\|join}` | A list joined with commas |

A string that is only a placeholder is replaced by the value itself, so a list stays a list.

A step can also have:

- `extract`: `{"var": {"path": "data.after"}}` stores a value from the reply. Paths are dotted; numbers index lists, and `*` fans out (the result is then a list). Options: `"map": "b64decode"`, `"filter_prefix": "t3_"`, `"filter_regex": "t3_[a-z0-9]+"` (keeps values it fully matches; feed ad units have IDs like `t3_<id>-<uuid>`, which `FeedPostDetailsByIds` rejects), `"ignore": ["[deleted]"]`, `"limit"`. This is how feed pages chain (`pageInfo.endCursor` into `after`, `data.after` into `?after=`). A comment load-more step would extract a `MoreComments` stub's cursor the same way and pass it as `after` with `sort`.
- `skip_if_missing`: placeholders whose absence skips the step instead of stopping the run (no second page, a deleted author).
- `for_each`: `{"post_id": "post_ids"}` runs the step once per item of a list target.

A file with `items` defines a family: `edge.json` is named `edge-{item}` and provides `edge-image`, `edge-video` and so on, each binding `{post_id}` to a different target.

`refresh.py list` shows every scenario. Each file's `derived_from` names the fixture its operations come from.

## `compare`

`compare <scenario>` takes the scenario's replay folder (its `source`, usually `replay-desktop-web/`) and its newest `ios-*` capture (by `meta.json` date), pairs their GraphQL calls, and prints where the reply shapes differ: keys only one side has, type changes (including `null` against a value), and `__typename` differences. Values aren't compared. Keys that are data rather than schema (media IDs, fullnames) are folded together. A difference can come from the token or from the content itself (a post with no awards has no award fields), so read it against the capture.

`--replay` and `--baseline` pick other folders, by name inside `fixtures/<scenario>/` or as a path. To compare two replays of the same scenario when there's no iOS capture of the operation, name the other replay with `--against` (the same as `--baseline`); the output then labels the sides by client:

```bash
python3 tools/refresh/refresh.py compare <scenario> --replay replay-android-web --against replay-desktop-web
```

Calls of the same operation are paired by their ID variables (`id` and similar) when both folders have their `.map.local.json`: each import numbers IDs on its own, so `t3_0000006` in one folder and in the other are usually different posts, and only the local maps translate them back to the same real post. A replay call whose post the capture doesn't have is listed as not compared. Without the maps (in CI, say), calls pair by position.

## Clean-room rule

Operation names, hashes and variable shapes in `scenarios/` come only from the request files in `fixtures/*/*/NN-*.request.json`, with their placeholder IDs swapped for target placeholders, or from the request templates in `catalog/<client>-<version>/` (see its README), which a step names with `template`. Don't take requests, variables or code from other clients (Hydra or anything else); see [`CONTRIBUTING.md`](../../CONTRIBUTING.md). To add an operation, capture it first, import it as a fixture, then write the step from that request file. When the operation has a template and is later captured, switch the step to the captured request.
