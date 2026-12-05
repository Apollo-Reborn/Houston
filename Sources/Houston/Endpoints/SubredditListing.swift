// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// `GET /r/<sub>/<sort>.json` and `/r/<sub>.json`: a subreddit's posts
/// (`spec/endpoints/subreddit-listing.md`).
///
/// | Legacy | `SubredditFeedSdui` |
/// |---|---|
/// | `best`, or no sort | `sort: BEST`, no `time` |
/// | `hot`, `new` | `sort: HOT` / `NEW`, `time: ALL` |
/// | `top` | `sort: TOP`, `time` from `t` (`DAY` without one) |
///
/// `rising` and `controversial`, `/r/all`, multireddits (`/r/a+b/…`), `before`
/// and parameters the spec doesn't name decline `unsupported`. Paging and
/// post selection are `FeedPage`'s. r/popular has its own endpoint, `Popular`.
enum SubredditListing: Endpoint {
    static let name = "subreddit-listing"

    /// The sort names a listing path may end in. Other last segments
    /// (`about.json`, `search.json`, …) belong to other endpoints.
    static let sorts: Set<String> = ["best", "hot", "new", "top", "rising", "controversial"]

    /// `t` → `time`, for `top`.
    static let ranges: [String: String] = [
        "hour": "HOUR", "day": "DAY", "week": "WEEK", "month": "MONTH", "year": "YEAR", "all": "ALL",
    ]

    /// A listing path's parts: `/r/<subreddit>.json` (no sort) or
    /// `/r/<subreddit>/<sort>.json`.
    struct Route {
        var subreddit: String
        var sort: String?
    }

    /// Nil for a path that isn't a subreddit listing. `r` and the sort match
    /// case-sensitively, as Apollo sends them.
    static func route(_ path: String) -> Route? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 || parts.count == 4, parts[0].isEmpty, parts[1] == "r",
              let last = parts.last, last.hasSuffix(".json")
        else { return nil }
        let stem = String(last.dropLast(".json".count))
        if parts.count == 3 {
            return stem.isEmpty ? nil : Route(subreddit: stem, sort: nil)
        }
        guard !parts[2].isEmpty, sorts.contains(stem) else { return nil }
        return Route(subreddit: parts[2], sort: stem)
    }

    /// Letters, digits and underscores: what a subreddit's name is made of.
    /// A multireddit (`a+b`) or anything else isn't one.
    static func isSubredditName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95
        }
    }

    static func handles(method: String, path: String) -> Bool {
        guard method == "GET", let route = route(path) else { return false }
        return route.subreddit.lowercased() != Popular.subreddit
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

    /// The feed and listing parameters a request asks for, or the decline for
    /// what the spec doesn't cover.
    static func plan(_ request: LegacyRequest) throws -> (FeedSource, FeedListingQuery) {
        guard let route = route(request.path) else {
            throw Decline(.unsupported, "\(name): \(request.path) isn't a subreddit listing")
        }
        let subreddit = route.subreddit
        if subreddit.contains("+") { throw Decline(.unsupported, "\(name): multireddits aren't covered") }
        if subreddit.lowercased() == "all" { throw Decline(.unsupported, "\(name): r/all isn't covered") }
        guard isSubredditName(subreddit) else {
            throw Decline(.unsupported, "\(name): \(subreddit) isn't a subreddit name")
        }
        let query = try FeedListingQuery.read(request.query, endpoint: name, sort: route.sort)

        let sort: String
        var time: String?
        switch route.sort ?? "best" {
        case "best":
            sort = "BEST"
        case "hot":
            sort = "HOT"
            time = "ALL"
        case "new":
            sort = "NEW"
            time = "ALL"
        case "top":
            sort = "TOP"
            if let range = query.range {
                guard let mapped = ranges[range] else {
                    throw Decline(.unsupported, "\(name): t=\(range) isn't a range")
                }
                time = mapped
            } else {
                time = "DAY"
            }
        case let other:
            throw Decline(.unsupported, "\(name): the sort \(other) hasn't been captured")
        }

        // The name goes out as Apollo sent it; the walk's key ignores its case.
        var variables: JSONObject = ["subredditName": subreddit, "sort": sort]
        if let time = time { variables["time"] = time }
        let feed = FeedSource(endpoint: name, walk: "\(name) \(subreddit.lowercased()) \(sort) \(time ?? "-")",
                              operation: Operations.subredditFeedSdui, variables: variables)
        return (feed, query)
    }
}
