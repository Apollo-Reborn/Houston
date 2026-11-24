# Contributing

## Where the code comes from

Houston is written from captures of Reddit's own clients and from the mapping spec in `spec/`. It doesn't copy other projects' code.

- Don't copy or translate code from other Reddit clients or libraries, even line by line into Swift. Facts about Reddit's API are fine to use from anywhere: endpoints, operation names, hashes, variables and reply shapes.
- If you've read another client's GraphQL code closely, write or review specs rather than library code.
- Specs describe behavior in prose and tables, not code or code-shaped pseudocode.
- Each operation in `catalog/` records where it was captured from (client, version, date).

## Fixtures

- Capture with the steps in [`fixtures/SCENARIOS.md`](fixtures/SCENARIOS.md).
- Always import through `tools/scrub/scrub.py`, and run `python3 tools/scrub/scrub.py check fixtures/` before every commit. Never commit a raw HAR, a `*.local.json` file, or an archive of `fixtures/`.
- Use an alt account. Fixtures may only keep the text of content you wrote yourself; the scrubber replaces everyone else's.

## Code

- Foundation only, Swift 5.9, iOS 14 and later.
- No Swift concurrency (`async`/`await`, actors) and no Combine.
- `swift test` and the scrubber's tests must pass.
