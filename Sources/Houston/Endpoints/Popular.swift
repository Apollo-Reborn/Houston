// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// `GET /r/popular/hot.json`: r/popular, a feed of its own in GraphQL
/// (`spec/endpoints/popular.md`).
///
/// Legacy `hot` is `PopularFeedSdui` with `sort: BEST`, what the Reddit app
/// sends for its Popular tab. Every other sort of r/popular, the path without
/// a sort, and a region filter (`geo_filter`) decline `unsupported`: none has
/// been captured. Paging and post selection are `FeedPage`'s.
enum Popular: Endpoint {
    static let name = "popular"

    /// The subreddit name this endpoint answers for, in lowercase.
    static let subreddit = "popular"
    /// The one legacy sort answered.
    static let sort = "hot"

    static func handles(method: String, path: String) -> Bool {
        method == "GET" && SubredditListing.route(path)?.subreddit.lowercased() == subreddit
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
        let route = SubredditListing.route(request.path)
        guard route?.sort == sort else {
            throw Decline(.unsupported, "\(name): only /r/popular/\(sort).json has been captured")
        }
        if request.query["geo_filter"] != nil {
            throw Decline(.unsupported, "\(name): a region filter hasn't been captured")
        }
        let query = try FeedListingQuery.read(request.query, endpoint: name, sort: sort)
        // `sort: BEST` is among the operation's own variables.
        let feed = FeedSource(endpoint: name, walk: "\(name) BEST", operation: Operations.popularFeedSdui,
                              variables: [:])
        return (feed, query)
    }
}
