# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

`CLAUDE.md` is a symlink to this file (`AGENTS.md`); edit `AGENTS.md`.

## What this is

Houston translates the legacy Reddit API requests Apollo makes into calls to Reddit's GraphQL API, and renders the replies back into the legacy JSON Apollo expects. See `README.md` for the layout and licenses (code MPL-2.0; `catalog/`, `spec/`, `fixtures/` CC0).

`catalog/android-2026.46.0/` holds request templates for Android operations that can't be captured (the app pins its certificates); see its README.

Current state: **phase 2 (the mapping spec) is complete, has been through independent clean-room reviews, and awaits a maintainer's review; phase 3 (the library) is under way: `Sources/Houston/` answers `/api/info.json`, subreddit listings, `/r/<sub>/about.json`, r/popular's Hot, the front page's Best, `/comments/<post>.json` (and its single-thread form) and `/api/morechildren.json` (layout in `Sources/Houston/README.md`), and the other endpoints come next.** `catalog/` holds only the Android request templates so far. The work so far is the fixtures, the scrubber (`tools/scrub/`), the replay tool (`tools/refresh/`) and the spec: `spec/README.md` (shared rules: Houston's interface, what Apollo reads, conventions, cursors, deleted content, the store), `spec/things.md` (field tables for posts, comments, `more` stubs, subreddits and users), `spec/transport.md` (persisted queries, host, token, failures), `spec/apollo-notes.md` (the source of every claim about Apollo's behaviour), `spec/endpoints/` (one file per legacy endpoint), `spec/api-notes.md` (how the API behaved: endpoints to operations, tokens, rate limits, paging, writes) and `spec/richtext.md` (the rich-text body format).

## Commands

```bash
swift build
swift test                                    # fixture layout, api-info replays, renderer, planner, transport, store
swift test --filter FixtureLayoutTests       # one test class (APIInfoFixtureTests, PostRendererTests, …)
python3 -m unittest discover tools/scrub/tests
python3 -m unittest discover tools/scrub/tests -k MetadataCell      # one test class or method
python3 -m unittest discover tools/refresh/tests

python3 tools/scrub/scrub.py import <har> --scenario <name> --source ios-<version> \
    --date <YYYY-MM-DD> --account-type api-key-free-ratelimited --out fixtures/ [--force]
python3 tools/scrub/scrub.py check fixtures/  # run before every commit; also scans SCENARIOS.md
python3 tools/scrub/scrub.py check spec/      # the spec too

python3 tools/refresh/refresh.py list
python3 tools/refresh/refresh.py run <scenario> --dry-run
python3 tools/refresh/refresh.py run <scenario>
python3 tools/refresh/refresh.py compare <scenario>
```

Python tools are standard library only (3.9+). The repository uses git.

## How the pieces fit

- **Fixtures** (`fixtures/<scenario>/<source>/`): `meta.json` lists every call in order; `NN-<Operation>.request.json`/`.response.json` per GraphQL call; `expected/<endpoint>.json` per legacy reply (what Houston must render). `ios-<version>-<date>/` folders are hand captures of the Reddit iOS app; `replay-desktop-web/` (undated, overwritten on each run) is the replay tool's output for the same scenario. `fixtures/SCENARIOS.md` is the source of truth for each scenario's steps, what to keep, and what each capture showed (its "Captured:" lines).
- **Scrubber** (`tools/scrub/scrub.py import`): two passes over a HAR. `collect` learns every ID, username and post→subreddit relation in the whole scenario; `scrub` then rewrites everything consistently (same fake ID in every file of one import). Output goes to a temp folder and only replaces the real folder if `check` passes. `tools/scrub/README.md` lists every rule.
- **Check** (`tools/scrub/check.py`): written independently of the importer, so it doesn't share its blind spots. It flags tokens, headers off the allowlist, configured names (case-insensitive, also inside words), unscrubbed IDs in known places, and structural tells (e.g. a `MetadataCell` with `u/…` whose `detailsLink` isn't a placeholder). It can't recognise other people's real text or real IDs it has no rule for.
- **Replay tool** (`tools/refresh/`): mints a desktop-web token from the alt account's cookie, runs a scenario's steps (`scenarios/*.json`, derived only from fixture request files or `catalog/` request templates), writes a HAR to a temp folder, imports it through the scrubber, and swaps it in. Legacy steps go to www with the cookie and fall back to oauth.reddit.com on the 403 block page. It paces calls and stops near the rate limit. `compare` diffs reply shapes against the newest `ios-*` capture.
- **Local, gitignored files** (never commit, never print): `tools/scrub/scrub.local.json` (real account names and IDs), `tools/refresh/refresh.local.json` (the alt's cookie), `fixtures/targets.local.json` (real post IDs, subreddits and users each scenario targets), `*.map.local.json` (real → placeholder tables per import).

## Turning a capture into fixtures

The routine used for every scenario so far:

1. **Export** from Proxyman (its MCP `export_flows`, `format: har`) to a scratch folder outside the repository. Filter by host (`reddit.com`; chat is on `matrix.redditspace.com`) and by time with `since` when the Proxyman session wasn't cleared. Flows still in progress show status 999.
2. **List** the calls (operation names, key variables) and pick the scenario's calls per `SCENARIOS.md`: leave out background operations (experiments, configs, ads, `BadgeCountsV2` outside launch, achievements, `v2p` telemetry) and the app's prefetches (`PostInfoByIdComments` for posts merely shown in a feed).
3. **Write a filtered HAR** with only those entries (one HAR per scenario), and import it. Import a whole scenario in one go: IDs are numbered per import. Use `--force` to replace an earlier import.
4. **Delete the HARs** right away; they hold cookies and tokens. In shell commands use `rm "${DIR:?}/file.har"` so an unset variable can't expand to `/`.
5. **Run `check`, then scan for what it can't see.** Load the import's `*.map.local.json` and search the fixture for every real ID and username it maps (case-insensitive); list the remaining `title`/`text`/`markdown`/`preview`/`name`/`detailsLink` values that aren't placeholders. Expected leftovers: text from the private test subreddit (kept on purpose), UI strings, subreddit and flair names, advertiser names and domains. Anything else is a scrubber gap: fix it in `scrub.py` and `check.py` with a test, then correct the affected fixtures.
6. **Write a replay scenario** in `tools/refresh/scenarios/` from the fixture's request files: swap placeholder IDs for `{target}` placeholders, send `filterPosts` empty, and use `{uuid}`/`{now_iso}` for session IDs and times. Add legacy steps for the matching Apollo endpoints so `expected/` gets Apollo's replies. `--dry-run`, then `run`, then `compare`.
7. **Record what the capture showed** under the scenario in `SCENARIOS.md`: variables, reply roots, how it maps to the legacy endpoint, and open questions.

## When a leak reaches a commit

The repository isn't public yet, so fix history instead of adding a fix on top. For each corrected file, list the commits that contain it (`git log --format=%h -- <path>`) and fold the fix into the one that added the leak: commit the fix as `git commit --fixup=<commit> <paths>`, then `git rebase -i --autosquash <commit>~1`. If a later commit replaced the leaky file, the rebase stops there with a conflict; resolve it with the corrected copy of the file, `git add` it and `git rebase --continue`. Then verify every commit: `git archive <commit> fixtures | tar -x -C <tmp>` and run the current `check` on it, plus the map-based scan where maps exist.

## Picking up after a cleared or compacted session

1. `git log` and `git status`: what's committed, and what's sitting in the working tree (often a fixture that's waiting on a scrubber fix, or a replay that hasn't been run).
2. `fixtures/SCENARIOS.md`: the "Captured:" lines say which scenarios exist and what they showed; scenarios without one are still to record.
3. `python3 tools/scrub/scrub.py check fixtures/` and both test suites, to confirm the working copy is in a good state.
4. Check `tools/refresh/scenarios/` against `fixtures/`: a scenario with an `ios-*` capture but no `replay-desktop-web/` folder still needs its replay run.
5. If the project's planning notes are available outside the repository, read them for phase goals and open questions.

Don't commit, squash or rewrite history yourself: give the user the `git` commands.

## Rules

- **Clean room.** Everything in this repository comes from captures of Reddit's own clients (or, for operations that can't be captured, facts found in the apps themselves) and from the specs. Don't copy or translate other clients' code. Whoever has read another client's GraphQL code closely, or a decompiled Reddit app, may write specs, templates and tooling but not library code (see `CONTRIBUTING.md`, "Reddit's own apps"). Replay steps are derived only from fixture request files, or from request templates in `catalog/<client>-<version>/`. A template is written by hand from an operation's name, persisted ID and variable signature, never from its query text, and records its provenance. When an operation that has a template is later captured, the captured request file replaces the template. Query documents (from an APK or anywhere else) are never committed.
- **Accounts.** Capture and replay only with the alt account. Writes (votes, saves, replies, submissions) run only in the private test subreddit and only with the user's go-ahead.
- **Budgets.** The alt shares about 750 GraphQL and about 100 cookie `.json` calls per 10 minutes with everything else it does, including the phone app. Dry-run first.
- **Settle open questions before implementing.** Before writing library code for an endpoint, list every open question its spec depends on: "Open question", "Not checked", "unverified", "hasn't been checked" or "not captured" in its endpoint file, in the `spec/things.md` rows it renders, and in `spec/apollo-notes.md` "Not checked". Each one needs a decision in the spec that says what Houston does (declining counts), or has to be settled first (a capture, a replay or a check in the simulator) with the result written into the spec. If one has neither and the answer changes what Apollo shows, stop and report it; don't choose in code. Questions about cases Houston declines don't block.
- **Library code:** Foundation only, Swift 5.9, iOS 14+; no Swift concurrency and no Combine; one `@objc`/`@_cdecl` entry point taking and returning Foundation types.
- **Never print** cookies, tokens or `*.local.json` contents. Don't paste real IDs or usernames into tracked files, including `SCENARIOS.md` (`check` scans it too).
