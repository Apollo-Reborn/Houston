# Houston

Houston translates the legacy Reddit API requests that [Apollo-Reborn](https://github.com/Apollo-Reborn/Apollo-Reborn) makes into calls to Reddit's GraphQL API, and renders the replies back into the legacy JSON Apollo expects. It's a pure Swift library: no networking, no hooks, nothing specific to Apollo. The app decides when to call it and makes the network calls itself.

Status: the mapping spec ([`spec/README.md`](spec/README.md)) is complete. The library answers `/api/info.json` so far; [`Sources/Houston/README.md`](Sources/Houston/README.md) maps the code.

## Layout

| Path | What's there | License |
|---|---|---|
| `Sources/Houston/` | The library: store, planner, renderers | MPL-2.0 |
| `Tests/HoustonTests/` | Tests that replay fixtures | MPL-2.0 |
| `catalog/` | GraphQL operations: name, hash, server, where each was captured | CC0 |
| `spec/` | Per-endpoint mapping from GraphQL replies to legacy JSON, notes on how the API behaves, and the rich-text body format | CC0 |
| `fixtures/` | Scrubbed captures, each with the legacy reply it should render to | CC0 |
| `tools/scrub/` | Turns a Proxyman HAR export into a fixture, and checks fixtures for leaks | MPL-2.0 |
| `tools/refresh/` | Refreshes fixtures by replaying a scenario's requests with an alt account | MPL-2.0 |

The catalog, spec and fixtures are data, not code, so other clients can reuse them in any language.

## Building

Requires Swift 5.9 or later. Targets iOS 14 and later; tests run on macOS.

```bash
swift build
swift test
python3 -m unittest discover tools/scrub/tests
python3 -m unittest discover tools/refresh/tests
```

Rules for the library, so it fits inside the Apollo-Reborn tweak:

- Foundation only.
- No Swift concurrency (`async`/`await`, actors) and no Combine: on iOS 14 they need a runtime library the tweak can't bundle.
- The tweak calls Houston through one small `@objc` or `@_cdecl` entry point that takes and returns Foundation types.

## Adding a fixture

Follow [`fixtures/SCENARIOS.md`](fixtures/SCENARIOS.md) for what to capture, then import and check it:

```bash
python3 tools/scrub/scrub.py import capture.har --scenario <name> --source <client-version> \
    --date <YYYY-MM-DD> --account-type <type> --out fixtures/
python3 tools/scrub/scrub.py check fixtures/
```

Delete the HAR afterwards: it holds cookies and tokens. See [`tools/scrub/README.md`](tools/scrub/README.md) for what the scrubber removes and what it can't handle yet.

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md).

## License

The code is licensed under the [Mozilla Public License 2.0](LICENSE). The catalog, spec and fixtures are dedicated to the public domain under [CC0 1.0](LICENSE-DATA).
