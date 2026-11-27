# Android 2026.46.0 request templates

Request templates for operations of Reddit's Android app (`com.reddit.frontpage` 2026.46.0) that Houston may use but that can't be captured: the app pins its certificates, so its traffic doesn't show in a proxy.

Each `<Operation>.request.json` holds what a fixture request file holds, minus anything captured: `operationName`, the persisted query hash in `extensions`, the `variables` Houston sends (unset variables are left out), and `provenance`: where the facts came from and which replay confirmed them.

**Facts only.** The templates were written by hand from each operation's name, persisted ID and variable signature, found by decompiling the APK. No query text is in this repository and none may be added: the persisted hash is all a request needs (sending the query text was refused). Replay scenarios built from these files cite them in `derived_from`.

Placeholders (`t3_<post id>`, `<query>`) are filled by the replay scenario. A `null` variable is one whose value is still to be settled; don't use that template until it is. (`SearchPosts`' `productSurface` was one; the `search-android` replay settled it as `"search"`.)
