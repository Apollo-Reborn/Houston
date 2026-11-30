// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Houston's entry points for the tweak. All take and return Foundation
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

    /// Forgets the posts (`t3_`), comments (`t1_`) and subreddits (`t5_`)
    /// `fullnames` names from `account`'s store, so the next request that
    /// needs one fetches it again. Other fullnames are ignored; listing pages,
    /// feed leftovers, tokens and stub keys stay. For a caller polling one
    /// thing for a change, such as a new video post waiting on its video.
    @objc(forgetFullnames:forAccount:)
    public static func forget(fullnames: NSArray, forAccount account: NSString) {
        let names = fullnames.compactMap { $0 as? String }
        Store.shared.forget(names, account: account as String)
    }
}
