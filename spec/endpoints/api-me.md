# `/api/v1/me` (and `/api/me.json`)

The signed-in account: name, karma, mail flags. **Not translated yet: Houston declines it.**

`GetAccount` is the app's operation for this (`launch/*`, with only `environment: "PRODUCTION"` and `includeIsActionNeeded: true`), and `launch/replay-desktop-web/expected/api-me.json` is Apollo's legacy reply for the same account. A mapping hasn't been written: the legacy endpoint is cheap, called rarely, and still works on `.json`. `/api/v1/me` itself (no `.json`) isn't imported by the scrubber yet, so the replay fetched `/api/me.json`.

When it's written, it renders Apollo's `RDKMe` model, which reads the user keys without a `data.` prefix plus `id` and `created_utc` ([`apollo-notes.md`](../apollo-notes.md) "Models"), and it's where the account's own top-level `over_18` and the mail flags (`has_mail`, `has_mod_mail`) would come from.
