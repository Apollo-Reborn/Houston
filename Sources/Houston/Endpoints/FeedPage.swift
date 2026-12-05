// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A feed as the page algorithm sees it: the operation that returns it, the
/// variables that select it, and a name that tells its walk from every other
/// feed's. Each feed endpoint builds one from its request.
struct FeedSource {
    /// The endpoint's name, for decline reasons.
    var endpoint: String
    /// Names the feed within an account: the endpoint, the subreddit, the
    /// sort and the range. Leftovers, the walk's returned IDs and its
    /// navigation session are stored under it, so it must not depend on
    /// `limit` or `after`.
    var walk: String
    var operation: GraphQLOperation
    /// The variables this feed's calls set besides `after` and the
    /// navigation session.
    var variables: JSONObject
}

/// The listing parameters a feed request carries
/// (`spec/endpoints/subreddit-listing.md` "Request").
struct FeedListingQuery {
    static let defaultLimit = 25
    static let maxLimit = 100

    /// What a feed request may carry. `raw_json` and `api_type` come with
    /// every Apollo request; `count` and `show` are ignored; `sort` is what
    /// Apollo's pagination can send back, and is only accepted when it
    /// repeats the path's sort. Anything else may change the reply in a way
    /// Houston doesn't render, so it declines.
    static let parameters: Set<String> = ["limit", "after", "t", "raw_json", "api_type", "count", "show", "sort"]

    /// The page size: Apollo's `limit`, 25 without one, at most 100.
    var limit: Int
    /// Apollo's `after`, a plain post fullname.
    var after: String?
    /// `t` as sent, for the endpoints whose sort takes a range.
    var range: String?

    /// Reads and checks the query. `sort` is the sort the path names, nil for
    /// a path without one. Every problem declines `unsupported`: the reason
    /// is the request itself.
    static func read(_ query: [String: String], endpoint: String, sort: String?) throws -> FeedListingQuery {
        if query["before"] != nil {
            throw Decline(.unsupported, "\(endpoint): before (paging backwards) isn't covered")
        }
        if let key = query.keys.sorted().first(where: { !parameters.contains($0) }) {
            throw Decline(.unsupported, "\(endpoint): the parameter \(key) isn't covered")
        }
        if let querySort = query["sort"], querySort != sort {
            throw Decline(.unsupported, "\(endpoint): sort=\(querySort) doesn't repeat the path's sort")
        }

        var limit = defaultLimit
        if let text = query["limit"] {
            // Digits only; a number too long for `Int` is certainly over the maximum.
            guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
                throw Decline(.unsupported, "\(endpoint): limit=\(text) isn't a number")
            }
            limit = min(Int(text) ?? maxLimit, maxLimit)
            guard limit >= 1 else { throw Decline(.unsupported, "\(endpoint): limit=\(text)") }
        }

        let after = query["after"]
        if let after = after, !APIInfo.isPlainID(after, kind: "t3_") {
            throw Decline(.unsupported, "\(endpoint): after=\(after) isn't a plain post fullname")
        }
        return FeedListingQuery(limit: limit, after: after, range: query["t"])
    }
}

/// The legacy listing a feed endpoint replies with
/// (`spec/endpoints/subreddit-listing.md` "Reply").
enum FeedListing {
    /// `before` is always null; `dist` is the number of children.
    static func body(children: [Any], after: String?) -> JSONObject {
        [
            "kind": "Listing",
            "data": [
                "after": JSON.orNull(after),
                "before": NSNull(),
                "dist": children.count,
                "modhash": "",
                "geo_filter": "",
                "children": children,
            ] as JSONObject,
        ]
    }
}

/// The feed page algorithm (`spec/endpoints/subreddit-listing.md` "Feed page
/// algorithm"), shared by the subreddit feed, r/popular and the front page.
///
/// A feed call returns pages of its own size (6–7 posts on a first call, about
/// 25 after that), mixed with ads and other units; a legacy page is Apollo's
/// `limit`. For one legacy request:
///
/// 1. Leftovers stored for this feed under Apollo's `after` come first.
/// 2. Feed calls, one per round, until there are `limit` posts, the feed
///    ends, or 4 calls have gone out. Each continues from the cursor the
///    server sent with the one before; the first uses the cursor stored with
///    the leftovers, or the base64 of Apollo's `after` when there are none.
/// 3. From each reply, the post units that aren't ads are kept, minus posts
///    this request already holds and posts an earlier page of the walk
///    returned.
/// 4. One `FeedPostDetailsByIds` for the page's posts that aren't fresh in
///    the store. A post it doesn't return is left out.
/// 5. The first `limit` posts go out. What's left is stored with the cursor
///    that continues after it, under the page's `after`.
///
/// Every feed call carries the walk's navigation session
/// (`spec/endpoints/subreddit-listing.md` "The navigation session"): a new
/// one when the walk starts, the stored one on its later pages, never the
/// fixtures' placeholder.
///
/// Everything the request needs between rounds is in its state; the store
/// only carries leftovers, returned IDs and the session from one request to
/// the next.
enum FeedPage {
    /// The most feed calls one legacy request makes (the details call comes on top).
    static let maxFeedCalls = 4
    /// The most returned IDs kept per walk; the oldest go first.
    static let maxWalkIDs = 1_000

    private static let feedKey = "feed"
    private static let detailsKey = "details"
    /// The feed operations' variable that holds the navigation session.
    private static let contextKey = "feedContextInput"
    private static let sessionKey = "navigationSessionId"

    // MARK: - Rounds

    /// Round 1.
    static func start(_ request: LegacyRequest, feed: FeedSource, query: FeedListingQuery,
                      store: Store) throws -> EndpointResult {
        var walk = FeedWalk(limit: query.limit, after: query.after, session: newSession())
        if let after = query.after {
            // A later page carries the walk's session. A walk with none
            // stored (expired, an app restart, an `after` Houston didn't
            // hand out) keeps the new one, which `record` stores.
            if let session = storedSession(request, feed: feed, store: store) { walk.session = session }
            walk.seen = returnedIDs(before: after, request: request, feed: feed, store: store)
            let stored = store.fresh(.feedLeftovers, account: request.account, key: leftoversKey(feed, after: after),
                                     now: request.now)
            if let leftovers = JSON.object(stored), let ids = leftovers["ids"] as? [String] {
                var known = Set(walk.seen)
                walk.picked = ids.filter { known.insert($0).inserted }
                walk.cursor = JSON.string(leftovers["cursor"])
                walk.more = (JSON.bool(leftovers["more"]) ?? false) && walk.cursor != nil
            } else {
                // An `after` Houston stored nothing under: one it handed out
                // as a decoded cursor, one from a `.json` page, or one whose
                // leftovers expired. Its cursor is the base64 of the fullname.
                walk.cursor = cursor(for: after)
                walk.cursorFromAfter = true
            }
        } else {
            // A request without `after` starts the walk over: its list is
            // cleared, and its session is the new one.
            store.remove(.feedWalks, account: request.account, key: feed.walk)
        }
        return try advance(walk, request: request, feed: feed, store: store)
    }

    /// A later round.
    static func resume(_ request: LegacyRequest, feed: FeedSource, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult {
        guard var walk = FeedWalk(state) else { throw Decline(.failed, "\(feed.endpoint): malformed state") }
        switch walk.phase {
        case FeedWalk.feedPhase:
            let reply = try read(results[feedKey], feed: feed)
            walk.feedCalls += 1
            var known = Set(walk.picked).union(walk.seen)
            let new = reply.posts.filter { known.insert($0).inserted }
            // The server took a cursor built from a fullname and answered
            // with posts the walk already returned: it didn't continue where
            // Apollo is, so legacy answers.
            if walk.cursorFromAfter, walk.feedCalls == 1, !reply.posts.isEmpty, new.isEmpty {
                throw Decline(.failed, "\(feed.operation.name): the page after \(walk.after ?? "") repeats returned posts")
            }
            walk.picked += new
            walk.more = reply.hasNextPage
            walk.cursor = nil
            if reply.hasNextPage {
                // Kept as the server sent it; it isn't always the last post.
                guard let endCursor = reply.endCursor, !endCursor.isEmpty else {
                    throw Decline(.failed, "\(feed.operation.name): hasNextPage without an endCursor")
                }
                walk.cursor = endCursor
            }
            return try advance(walk, request: request, feed: feed, store: store)

        case FeedWalk.detailsPhase:
            guard let nodes = JSON.array(results[detailsKey]) else {
                throw Decline(.failed, "FeedPostDetailsByIds: postsInfoByIds isn't a list")
            }
            let wanted = Set(walk.page)
            for node in nodes {
                // A null element is a post the batch left out.
                guard let node = JSON.object(node) else { continue }
                guard let id = JSON.string(node["id"]) else {
                    throw Decline(.failed, "\(feed.endpoint): a post node has no id")
                }
                // Nodes for IDs nobody asked for are ignored.
                guard wanted.contains(id), walk.rendered[id] == nil else { continue }
                walk.rendered[id] = try render(node, request: request, feed: feed, store: store)
                store.put(.posts, account: request.account, key: id, value: node, now: request.now)
            }
            return try finish(walk, request: request, feed: feed, store: store)

        default:
            throw Decline(.failed, "\(feed.endpoint): malformed state")
        }
    }

    /// The next feed call, or, once there are enough posts (or no more to
    /// fetch, or no budget left), the page's details.
    private static func advance(_ walk: FeedWalk, request: LegacyRequest, feed: FeedSource,
                                store: Store) throws -> EndpointResult {
        var walk = walk
        if walk.picked.count < walk.limit, walk.more, walk.feedCalls < maxFeedCalls {
            var variables = feed.variables
            if let cursor = walk.cursor { variables["after"] = cursor }
            variables[contextKey] = context(of: feed.operation, session: walk.session)
            walk.phase = FeedWalk.feedPhase
            return .calls([PlannedCall(key: feedKey, operation: feed.operation, variables: variables)],
                          state: walk.json)
        }

        walk.page = Array(walk.picked.prefix(walk.limit))
        walk.rest = Array(walk.picked.dropFirst(walk.limit))
        // Without leftovers and with more to come, `after` will be the
        // server's cursor, decoded (`finish`). One that isn't a post fullname
        // can't go to Apollo, so decline before spending the lookup.
        if walk.rest.isEmpty, walk.more, !walk.page.isEmpty, let cursor = walk.cursor,
           fullname(fromCursor: cursor) == nil {
            throw Decline(.failed, "\(feed.operation.name): endCursor isn't the base64 of a post fullname")
        }
        var missing: [String] = []
        for id in walk.page {
            if let node = store.fresh(.posts, account: request.account, key: id, now: request.now) as? JSONObject {
                walk.rendered[id] = try render(node, request: request, feed: feed, store: store)
            } else {
                missing.append(id)
            }
        }
        if missing.isEmpty { return try finish(walk, request: request, feed: feed, store: store) }
        walk.phase = FeedWalk.detailsPhase
        return .calls([PlannedCall(key: detailsKey, operation: Operations.feedPostDetailsByIds,
                                   variables: ["ids": missing])], state: walk.json)
    }

    /// Pages out: the reply, its `after`, the leftovers and the walk's
    /// returned IDs (`spec/endpoints/subreddit-listing.md` step 5).
    private static func finish(_ walk: FeedWalk, request: LegacyRequest, feed: FeedSource,
                               store: Store) throws -> EndpointResult {
        let returned = walk.page.filter { walk.rendered[$0] != nil }
        let children = returned.compactMap { walk.rendered[$0] }
        // The feed listed posts and the details call returned none of them:
        // more likely a broken reply than a page of posts that all vanished,
        // and an empty page would end the feed in Apollo.
        if returned.isEmpty, !walk.page.isEmpty {
            throw Decline(.failed, "FeedPostDetailsByIds returned none of the page's \(walk.page.count) posts")
        }

        var after: String?
        if let last = returned.last, !walk.rest.isEmpty {
            // With leftovers: the last returned post, and the leftovers under
            // it with the cursor that continues after them.
            after = last
            let leftovers: JSONObject = ["ids": walk.rest, "cursor": JSON.orNull(walk.cursor), "more": walk.more]
            store.put(.feedLeftovers, account: request.account, key: leftoversKey(feed, after: last),
                      value: leftovers, now: request.now)
        } else if let cursor = walk.cursor, walk.more, !returned.isEmpty {
            // Without leftovers: the server's cursor, decoded, so the next
            // request re-encodes exactly that cursor.
            guard let fullname = fullname(fromCursor: cursor) else {
                throw Decline(.failed, "\(feed.operation.name): endCursor isn't the base64 of a post fullname")
            }
            after = fullname
            // Leftovers an earlier walk stored under the same fullname would
            // send the next page somewhere else.
            store.remove(.feedLeftovers, account: request.account, key: leftoversKey(feed, after: fullname))
        }
        // Otherwise the feed ended, or the budget ran out without a post:
        // `after: null`, since an empty page ends the feed in Apollo anyway.

        record(returned, walk: walk, request: request, feed: feed, store: store)
        return .reply(status: 200, body: FeedListing.body(children: children, after: after))
    }

    private static func render(_ node: JSONObject, request: LegacyRequest, feed: FeedSource,
                               store: Store) throws -> JSONObject {
        do {
            return try PostRenderer(store: store, account: request.account, now: request.now).thing(node)
        } catch let error as PostRenderer.Failure {
            throw Decline(.failed, "\(feed.endpoint): \(error.reason)")
        }
    }

    // MARK: - A feed reply

    struct Reply {
        /// The post units' fullnames, in feed order, ads and other units dropped.
        var posts: [String]
        var endCursor: String?
        var hasNextPage: Bool
    }

    /// Reads a feed operation's root (`subredditV3`, `popularV3`, `homeV3`).
    /// A null root declines `not-found`; a root without `elements.edges` and
    /// `elements.pageInfo` is an unusable reply.
    static func read(_ root: Any?, feed: FeedSource) throws -> Reply {
        let name = "\(feed.operation.name): \(feed.operation.root)"
        if JSON.isNull(root) { throw Decline(.notFound, "\(name) is null") }
        guard let elements = JSON.object(JSON.path(root, "elements")),
              let edges = JSON.array(elements["edges"]),
              let pageInfo = JSON.object(elements["pageInfo"]),
              let hasNextPage = JSON.bool(pageInfo["hasNextPage"])
        else { throw Decline(.failed, "\(name) has no elements.edges and pageInfo") }
        return Reply(posts: posts(inEdges: edges), endCursor: JSON.string(pageInfo["endCursor"]),
                     hasNextPage: hasNextPage)
    }

    /// The posts among a reply's `edges[].node` units, in order
    /// (`spec/endpoints/subreddit-listing.md` step 3): a unit is a post when
    /// its `groupId` is a plain post fullname and it isn't an ad. Sort
    /// headers, recommendations, carousels, previews and any other unit have
    /// no such `groupId` and are dropped. A fullname is listed once.
    static func posts(inEdges edges: [Any]) -> [String] {
        var seen = Set<String>()
        var posts: [String] = []
        for edge in edges {
            guard let unit = JSON.object(JSON.path(edge, "node")),
                  let groupID = JSON.string(unit["groupId"]), APIInfo.isPlainID(groupID, kind: "t3_"),
                  !isAd(unit), seen.insert(groupID).inserted
            else { continue }
            posts.append(groupID)
        }
        return posts
    }

    /// An ad unit has a post's `groupId`, but its `id` is the base64 of
    /// `t3_<id>-<uuid>` and its first cell is an `AdMetadataCell`. Either
    /// marks it.
    static func isAd(_ unit: JSONObject) -> Bool {
        if let id = JSON.string(unit["id"]), let data = Data(base64Encoded: id),
           let decoded = String(data: data, encoding: .utf8), decoded.hasPrefix("t3_"), decoded.contains("-") {
            return true
        }
        let firstCell = JSON.array(unit["cells"])?.first
        return JSON.string(JSON.path(firstCell, "__typename")) == "AdMetadataCell"
    }

    // MARK: - Cursors

    /// A feed cursor for a post fullname: its base64, as `pageInfo.endCursor`
    /// is (`spec/README.md` "Cursors").
    static func cursor(for fullname: String) -> String {
        Data(fullname.utf8).base64EncodedString()
    }

    /// The post fullname a server cursor stands for, or nil when it isn't the
    /// base64 of one, or wouldn't come back the same when encoded again.
    static func fullname(fromCursor cursor: String) -> String? {
        guard let data = Data(base64Encoded: cursor), let fullname = String(data: data, encoding: .utf8),
              APIInfo.isPlainID(fullname, kind: "t3_"), self.cursor(for: fullname) == cursor
        else { return nil }
        return fullname
    }

    // MARK: - The navigation session

    /// A walk's new navigation session: a random UUID in capitals, as
    /// `uuidString` writes it (`spec/endpoints/subreddit-listing.md` "The
    /// navigation session").
    static func newSession() -> String {
        UUID().uuidString
    }

    /// The operation's `feedContextInput` with the walk's session in it. A
    /// call's variables replace the operation's whole top-level values
    /// (`GraphQLOperation.body`), so the rest of the object goes along.
    private static func context(of operation: GraphQLOperation, session: String) -> JSONObject {
        var context = JSON.object(operation.baseVariables[contextKey]) ?? [:]
        context[sessionKey] = session
        return context
    }

    // MARK: - The store

    private static func leftoversKey(_ feed: FeedSource, after: String) -> String {
        feed.walk + " " + after
    }

    /// The walk as the store holds it: its `session` and its `pages`.
    private static func storedWalk(_ request: LegacyRequest, feed: FeedSource, store: Store) -> JSONObject? {
        JSON.object(store.fresh(.feedWalks, account: request.account, key: feed.walk, now: request.now))
    }

    /// The navigation session stored with the walk, nil when the walk has
    /// none: no page of it went out, or it expired.
    private static func storedSession(_ request: LegacyRequest, feed: FeedSource, store: Store) -> String? {
        JSON.string(storedWalk(request, feed: feed, store: store)?["session"])
    }

    /// The walk's stored pages, oldest first: the `after` each was requested
    /// with (`""` for the first) and the IDs it returned.
    private static func storedPages(_ request: LegacyRequest, feed: FeedSource, store: Store) -> [JSONObject] {
        let pages = storedWalk(request, feed: feed, store: store)?["pages"]
        return (JSON.array(pages) ?? []).compactMap(JSON.object)
    }

    /// The IDs the walk's earlier pages returned: every stored page before
    /// the one requested with `after`. Asking for a page again (a retry, or
    /// two identical requests at once) therefore gives the same page, not
    /// its posts dropped as duplicates of themselves.
    private static func returnedIDs(before after: String, request: LegacyRequest, feed: FeedSource,
                                    store: Store) -> [String] {
        var pages = storedPages(request, feed: feed, store: store)
        if let index = pages.firstIndex(where: { JSON.string($0["after"]) == after }) {
            pages.removeSubrange(index...)
        }
        return pages.flatMap { ($0["ids"] as? [String]) ?? [] }
    }

    /// Adds this page's returned IDs to the walk, replacing the page stored
    /// for the same `after` and everything after it, and keeps the session
    /// this request's feed calls carried beside them, for the pages after
    /// it. Storing again restarts the walk's lifetime, which runs from its
    /// last page.
    private static func record(_ returned: [String], walk: FeedWalk, request: LegacyRequest, feed: FeedSource,
                               store: Store) {
        var pages: [JSONObject] = []
        if let after = walk.after {
            pages = storedPages(request, feed: feed, store: store)
            if let index = pages.firstIndex(where: { JSON.string($0["after"]) == after }) {
                pages.removeSubrange(index...)
            }
        }
        pages.append(["after": walk.after ?? "", "ids": returned])

        var excess = pages.reduce(0) { $0 + (($1["ids"] as? [String])?.count ?? 0) } - maxWalkIDs
        while excess > 0, let oldest = pages.first {
            let ids = (oldest["ids"] as? [String]) ?? []
            if ids.count <= excess {
                pages.removeFirst()
                excess -= ids.count
            } else {
                pages[0]["ids"] = Array(ids.dropFirst(excess))
                excess = 0
            }
        }
        let stored: JSONObject = ["session": walk.session, "pages": pages]
        store.put(.feedWalks, account: request.account, key: feed.walk, value: stored, now: request.now)
    }
}

/// A feed request's state between rounds.
private struct FeedWalk {
    static let feedPhase = "feed"
    static let detailsPhase = "details"

    /// What the last round asked for.
    var phase = FeedWalk.feedPhase
    var limit: Int
    /// Apollo's `after`.
    var after: String?
    /// The walk's navigation session, which every feed call of the request
    /// carries.
    var session: String
    /// Posts not returned yet, in feed order: leftovers, then what the feed
    /// calls added.
    var picked: [String] = []
    /// Where the next feed call continues; nil for a first call, and at the
    /// end of the feed.
    var cursor: String?
    /// Whether the feed has more after `picked`.
    var more = true
    var feedCalls = 0
    /// The posts the walk's earlier pages returned.
    var seen: [String] = []
    /// `cursor` started as the base64 of Apollo's `after`, not as a cursor
    /// stored with leftovers.
    var cursorFromAfter = false
    /// The page going out and what stays behind, once the feed calls are done.
    var page: [String] = []
    var rest: [String] = []
    /// The page's posts rendered so far, by fullname.
    var rendered: JSONObject = [:]

    init(limit: Int, after: String?, session: String) {
        self.limit = limit
        self.after = after
        self.session = session
    }

    init?(_ json: JSONObject) {
        guard let phase = JSON.string(json["phase"]), let limit = JSON.int(json["limit"]),
              let session = JSON.string(json["session"]),
              let picked = json["picked"] as? [String], let more = JSON.bool(json["more"]),
              let feedCalls = JSON.int(json["feedCalls"]), let seen = json["seen"] as? [String],
              let cursorFromAfter = JSON.bool(json["cursorFromAfter"]), let page = json["page"] as? [String],
              let rest = json["rest"] as? [String], let rendered = JSON.object(json["rendered"])
        else { return nil }
        self.phase = phase
        self.limit = limit
        self.after = JSON.string(json["after"])
        self.session = session
        self.picked = picked
        self.cursor = JSON.string(json["cursor"])
        self.more = more
        self.feedCalls = feedCalls
        self.seen = seen
        self.cursorFromAfter = cursorFromAfter
        self.page = page
        self.rest = rest
        self.rendered = rendered
    }

    var json: JSONObject {
        [
            "phase": phase,
            "limit": limit,
            "after": JSON.orNull(after),
            "session": session,
            "picked": picked,
            "cursor": JSON.orNull(cursor),
            "more": more,
            "feedCalls": feedCalls,
            "seen": seen,
            "cursorFromAfter": cursorFromAfter,
            "page": page,
            "rest": rest,
            "rendered": rendered,
        ]
    }
}
