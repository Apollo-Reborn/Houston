# Contributing

## Where the code comes from

Houston is written from captures of Reddit's own clients and from the mapping spec in `spec/`. It doesn't copy other projects' code.

- Don't copy or translate code from other Reddit clients or libraries, even line by line into Swift. Facts about Reddit's API are fine to use from anywhere: endpoints, operation names, hashes, variables and reply shapes.
- If you've read another client's GraphQL code closely, write or review specs rather than library code.
- Specs describe behavior in prose and tables, not code or code-shaped pseudocode.
- Each operation in `catalog/` records where it was captured from (client, version, date).
- Replay steps are derived only from fixture request files, or from request templates in `catalog/<client>-<version>/`. A template is written by hand from an operation's name, persisted ID and variable signature, never from its query text, and records its provenance. When an operation that has a template is later captured, the captured request file replaces the template.
- Never commit a query document, from an APK or anywhere else. A persisted hash is all a request needs.

## Reddit's own apps

Reddit's own apps are a source of API facts, like captures of them. When an operation can't be captured (Reddit's Android app pins its certificates, so its traffic doesn't show in a proxy), its name, persisted hash and variable signature may be found by decompiling the app.

- Only facts leave the decompiled app, as a hand-written request template in `catalog/<client>-<version>/` whose `provenance` says how each fact was found. Never commit the app, decompiled code, query documents, or excerpts of them.
- Field names and reply shapes in the spec come from replayed replies (fixtures), not from the app's query or fragment definitions. If a field matters, replay it.
- If you've read the decompiled app, write specs, templates or tooling rather than library code, as for other clients' code.
- A capture replaces a template as soon as one exists, for example from a test device with certificate pinning disabled.

## Fixtures

- Capture with the steps in [`fixtures/SCENARIOS.md`](fixtures/SCENARIOS.md).
- Always import through `tools/scrub/scrub.py`, and run `python3 tools/scrub/scrub.py check fixtures/` before every commit. Never commit a raw HAR, a `*.local.json` file, or an archive of `fixtures/`.
- Use an alt account. Fixtures may only keep the text of content you wrote yourself; the scrubber replaces everyone else's.

## Code

- Don't implement an endpoint while its spec leaves an open question with no decision; settle it in the spec first (see `AGENTS.md`, "Settle open questions before implementing").
- Foundation only, Swift 5.9, iOS 14 and later.
- No Swift concurrency (`async`/`await`, actors) and no Combine.
- `swift test` and the scrubber's tests must pass.
