// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Houston's entry points for the tweak. Both take and return Foundation
/// types only; `spec/README.md` "Interface" defines every key.
@objc(Houston)
public final class HoustonEntry: NSObject {
    /// Runs one round of a legacy request.
    ///
    /// Call it first with the request alone (`account`, `username`, `method`,
    /// `path`, `query`, `form`, `now`). While it answers `kind: "steps"`, send
    /// the steps and call it again with the same request plus the returned
    /// `state` and the `responses`. It ends with `kind: "reply"` (hand `status`
    /// and `body` to Apollo) or `kind: "decline"` (use the `.json` route and
    /// act on `code`).
    @objc(handleRound:)
    public static func handleRound(_ input: NSDictionary) -> NSDictionary {
        Engine(store: .shared).run(input).dictionary
    }

    /// Forgets everything stored for `account` (sign-out, account removal, or
    /// an account switch that wants a clean slate).
    @objc(clearStoreForAccount:)
    public static func clearStore(forAccount account: NSString) {
        Store.shared.clear(account: account as String)
    }
}
