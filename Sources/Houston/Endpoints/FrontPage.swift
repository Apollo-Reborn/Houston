// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// `GET /best.json`: the signed-in user's front page
/// (`spec/endpoints/front-page.md`).
///
/// `FollowingFeed` with `sort: BEST` backs it: subscriptions only, close to
/// legacy's front page but not the same order, and without quiet
/// subscriptions. The app's For You feed (`HomeFeedSdui`) is never used.
/// Apollo's other front-page sorts (`/hot.json`, `/new.json`, `/top.json`,
/// `/rising.json`, `/controversial.json`) decline `unsupported` until a
/// capture shows `FollowingFeed` takes them. An empty first page is a real
/// answer (no active subscriptions) and renders as an empty listing. Paging
/// and post selection are `FeedPage`'s.
enum FrontPage: Endpoint {
    static let name = "front-page"

    /// The one legacy sort answered.
    static let sort = "best"
    /// The front-page paths Apollo has, by sort.
    static let paths: [String: String] = [
        "/best.json": "best", "/hot.json": "hot", "/new.json": "new", "/top.json": "top",
        "/rising.json": "rising", "/controversial.json": "controversial",
    ]

    static func handles(method: String, path: String) -> Bool {
        method == "GET" && paths[path] != nil
    }

    static func start(_ request: LegacyRequest, store: Store) throws -> EndpointResult {
        let (feed, query) = try plan(request)
        return try FeedPage.start(request, feed: feed, query: query, store: store)
    }

    static func resume(_ request: LegacyRequest, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult {
        let (feed, _) = try plan(request)
        return try FeedPage.resume(request, feed: feed, store: store, state: state, results: results)
    }

    static func plan(_ request: LegacyRequest) throws -> (FeedSource, FeedListingQuery) {
        guard paths[request.path] == sort else {
            throw Decline(.unsupported, "\(name): only /\(sort).json has been captured")
        }
        let query = try FeedListingQuery.read(request.query, endpoint: name, sort: sort)
        // `sort: BEST` is among the operation's own variables.
        let feed = FeedSource(endpoint: name, walk: "\(name) BEST", operation: Operations.followingFeed,
                              variables: [:])
        return (feed, query)
    }
}
