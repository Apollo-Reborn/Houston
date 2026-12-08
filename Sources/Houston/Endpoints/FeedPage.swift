// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A feed as the page algorithm sees it: the operation that returns it, the
/// variables that select it, and a name that tells it from every other feed.
/// Each feed endpoint builds one from its request.
struct FeedSource {
    /// The endpoint's name, for decline reasons.
    var endpoint: String
    /// Names the feed within an account: the endpoint, the subreddit, the
    /// sort and the range. It names the feed and not one walk of it: the
    /// same feed open in two views is two walks, which share nothing. What a
    /// page stores (its leftovers, and the page itself for the walk's later
    /// requests) is keyed by this and the `after` the page handed out; the
    /// `after` of the page the feed stored last is keyed by this with no
    /// `after`. So it must not depend on `limit` or `after`.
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
/// A walk is a first page and the pages that continue it, each asked with
/// the `after` the page before it handed out. It isn't the feed: the same
/// feed open in two views is two walks, and a refresh starts another. So a
/// walk's returned IDs and navigation session are stored by `after`, never
/// by the feed alone (`spec/endpoints/subreddit-listing.md` "The walk's
/// returned IDs"):
///
/// - A page that goes out with an `after` is stored under that `after`: the
///   IDs it returned, the navigation session its feed calls carried, the
///   `after` it was asked with, and the `after` of the stored page it
///   continued. The feed remembers the `after` of the page it stored last.
/// - A request with `after` continues the page stored under it. It takes
///   that page's session, and drops the posts that page and the pages
///   before it returned, found by following each page to the one it
///   continued.
/// - A request without `after` starts a walk under a new session. It reads
///   no stored page and removes none, but the feed forgets which page it
///   stored last, until this walk stores one.
/// - An `after` nothing is stored under continues the page the feed stored
///   last, if the feed remembers one that is still stored. Unless that
///   page, or one before it, was asked with this same `after`: then the
///   request is that page asked again, and continues what that page
///   continued. With no page to go by, its session is new and nothing is
///   dropped as a duplicate.
///
/// Every feed call of a request carries the session the request settled on
/// in round 1 (`spec/endpoints/subreddit-listing.md` "The navigation
/// session"), never the fixtures' placeholder.
///
/// Everything the request needs between rounds is in its state; the store
/// only carries leftovers and walks' pages from one request to the next.
enum FeedPage {
    /// The most feed calls one legacy request makes (the details call comes on top).
    static let maxFeedCalls = 4
    /// The most returned IDs a request reads back from its walk's stored
    /// pages, newest pages first.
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
            // A later page goes on from the stored page it continues: under
            // that page's session, and without the posts its walk has
            // returned. With no such page (it expired, the app restarted, or
            // Houston didn't hand the `after` out and the feed remembers no
            // page) the session stays the new one, which `record` stores,
            // and nothing counts as returned.
            if let continued = continuation(of: after, request: request, feed: feed, store: store) {
                walk.session = continued.session
                walk.previous = continued.previous
                walk.seen = continued.returned
            }
            let stored = store.fresh(.feedLeftovers, account: request.account, key: pageKey(feed, after: after),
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
            // A request without `after` starts a walk under the new session.
            // It reads no stored page and removes none: the feed's other
            // walks (the same feed in a second view, the list this view
            // showed before a refresh) keep their pages, and a request that
            // sends one of their `after`s back still finds them. The feed
            // only forgets which page it stored last, until this walk
            // stores one. If this request declines and `.json` answers the
            // first page, the `after` that comes back next is one nothing is
            // stored under, and it must not continue the list from before:
            // that list's posts would be dropped from the new one.
            store.remove(.feedWalks, account: request.account, key: lastPageKey(feed))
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

    /// Pages out: the reply, its `after`, the leftovers, and the page as the
    /// request that sends the `after` back will find it
    /// (`spec/endpoints/subreddit-listing.md` step 5, "What is stored").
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
            store.put(.feedLeftovers, account: request.account, key: pageKey(feed, after: last),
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
            store.remove(.feedLeftovers, account: request.account, key: pageKey(feed, after: fullname))
        }
        // Otherwise the feed ended, or the budget ran out without a post:
        // `after: null`, since an empty page ends the feed in Apollo anyway.

        // A page without an `after` stores nothing: no request continues it.
        if let after = after {
            record(returned, under: after, walk: walk, request: request, feed: feed, store: store)
        }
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

    /// The key of what a page stores, its leftovers and the page itself: the
    /// feed and the `after` the page handed out
    /// (`spec/endpoints/subreddit-listing.md` step 5, "What is stored").
    private static func pageKey(_ feed: FeedSource, after: String) -> String {
        feed.walk + " " + after
    }

    /// The key under which the feed remembers the `after` of the page it
    /// stored last. A page's key ends in a post fullname and this one never
    /// does, so the two can't meet, whatever the feed is called.
    private static func lastPageKey(_ feed: FeedSource) -> String {
        feed.walk + " last"
    }

    /// The page stored under `after` for the request's account, nil when
    /// there is none: no page handed that `after` out, or the one that did
    /// went out more than 10 minutes ago. Reading a page doesn't extend its
    /// lifetime.
    private static func storedPage(after: String, request: LegacyRequest, feed: FeedSource,
                                   store: Store) -> FeedStoredPage? {
        FeedStoredPage(store.fresh(.feedWalks, account: request.account, key: pageKey(feed, after: after),
                                   now: request.now))
    }

    /// What a request with `after` takes from its walk's stored pages.
    private struct Continuation {
        /// The walk's navigation session.
        var session: String
        /// The `after` of the stored page the request continues; nil when it
        /// continues none.
        var previous: String?
        /// The IDs the walk returned up to that page.
        var returned: [String]
    }

    /// What a request with `after` goes on from, nil when no stored page
    /// says (`spec/endpoints/subreddit-listing.md` "What a request reads",
    /// "An `after` nothing is stored under"):
    ///
    /// - The page that handed `after` out, when one is stored under it. The
    ///   session is found by the `after`, never by the feed alone, so the
    ///   same feed open in a second view doesn't take over the first view's
    ///   next page. When two walks handed out the same `after`, the page
    ///   stored last is the one under it, since nothing in the request says
    ///   which walk it continues.
    /// - With nothing stored under `after`, the page the feed stored last,
    ///   if the feed remembers one and it is still stored.
    /// - Unless that page, or a page before it (the same walk back, within
    ///   the same limits), was itself asked with this `after`. Then the
    ///   request is that page asked again: it takes that page's session and
    ///   continues what that page continued, so that page's own posts and
    ///   the later pages' aren't dropped and the same page comes out.
    private static func continuation(of after: String, request: LegacyRequest, feed: FeedSource,
                                     store: Store) -> Continuation? {
        if let page = storedPage(after: after, request: request, feed: feed, store: store) {
            let pages = walkBack(from: page, under: after, request: request, feed: feed, store: store)
            return Continuation(session: page.session, previous: after, returned: returnedIDs(pages))
        }

        let remembered = store.fresh(.feedWalks, account: request.account, key: lastPageKey(feed), now: request.now)
        guard let last = JSON.string(remembered),
              let lastPage = storedPage(after: last, request: request, feed: feed, store: store)
        else { return nil }
        let pages = walkBack(from: lastPage, under: last, request: request, feed: feed, store: store)

        if let again = pages.first(where: { $0.asked == after }) {
            var returned: [String] = []
            if let previous = again.previous,
               let page = storedPage(after: previous, request: request, feed: feed, store: store) {
                returned = returnedIDs(walkBack(from: page, under: previous, request: request, feed: feed,
                                                store: store))
            }
            return Continuation(session: again.session, previous: again.previous, returned: returned)
        }
        return Continuation(session: lastPage.session, previous: last, returned: returnedIDs(pages))
    }

    /// A walk's stored pages back from `page`, which is stored under
    /// `after`, newest first: that page, then each page before it, found
    /// from the one that continued it. The walk back stops where a page is
    /// missing (it expired, or was never stored), where an `after` comes up
    /// a second time (two pages can name each other once the server hands a
    /// cursor out twice), and once the pages hold `maxWalkIDs` IDs. Every
    /// stored page holds at least one ID, so that is at most `maxWalkIDs`
    /// pages.
    private static func walkBack(from page: FeedStoredPage, under after: String, request: LegacyRequest,
                                 feed: FeedSource, store: Store) -> [FeedStoredPage] {
        var pages = [page]
        var count = page.ids.count
        var followed: Set<String> = [after]
        var next = page.previous
        while count < maxWalkIDs, let earlier = next, followed.insert(earlier).inserted,
              let before = storedPage(after: earlier, request: request, feed: feed, store: store) {
            pages.append(before)
            count += before.ids.count
            next = before.previous
        }
        return pages
    }

    /// The IDs a walk back's pages returned, newest page first, at most
    /// `maxWalkIDs`: of the page that crosses that, its last ones.
    ///
    /// The pages are only read, so asking for a page again (a retry, or two
    /// identical requests at once) finds the same IDs and gives the same
    /// page, not its posts dropped as duplicates of themselves.
    private static func returnedIDs(_ pages: [FeedStoredPage]) -> [String] {
        var ids: [String] = []
        for page in pages where ids.count < maxWalkIDs {
            ids += page.ids.suffix(maxWalkIDs - ids.count)
        }
        return ids
    }

    /// Stores the page going out under the `after` it hands out: the IDs it
    /// returned (its own only; the walk's earlier ones are found through
    /// `previous`), the session its feed calls carried, the `after` it was
    /// asked with, and the `after` of the stored page it continued. Then the
    /// feed remembers that `after` as the page it stored last, for a request
    /// whose `after` nothing is stored under.
    ///
    /// Both are plain puts of what this request made, never an update of a
    /// stored value: requests for two views of the feed can be in flight at
    /// once, and neither may write the other's walk back. When both hand
    /// out the same `after`, the page of whichever finishes second is the
    /// one kept under it. The page goes in first, so the feed never names a
    /// page that isn't stored yet.
    private static func record(_ returned: [String], under after: String, walk: FeedWalk, request: LegacyRequest,
                               feed: FeedSource, store: Store) {
        let page = FeedStoredPage(ids: returned, session: walk.session, asked: walk.after, previous: walk.previous)
        store.put(.feedWalks, account: request.account, key: pageKey(feed, after: after), value: page.json,
                  now: request.now)
        store.put(.feedWalks, account: request.account, key: lastPageKey(feed), value: after, now: request.now)
    }
}

/// A page of a walk as the store holds it, under the `after` it handed out
/// (`spec/endpoints/subreddit-listing.md` "What is stored").
private struct FeedStoredPage {
    /// The posts this page returned, in feed order: its own only, never a
    /// copy of what the walk returned before it.
    var ids: [String]
    /// The navigation session its feed calls carried, which the request
    /// that continues it carries on.
    var session: String
    /// The `after` it was asked with; nil for a first page. A request with
    /// that `after` and no page stored under it is this page asked again.
    var asked: String?
    /// The `after` of the stored page it continued; nil for a page that
    /// continued none (a first page, or one whose `after` led to no stored
    /// page). Usually `asked`, but not when nothing was stored under
    /// `asked` and the page continued the one the feed stored last.
    var previous: String?

    init(ids: [String], session: String, asked: String?, previous: String?) {
        self.ids = ids
        self.session = session
        self.asked = asked
        self.previous = previous
    }

    /// Nil for anything that isn't a stored page. A page that handed out an
    /// `after` returned at least one post, so one without IDs isn't a page.
    init?(_ stored: Any?) {
        guard let json = JSON.object(stored), let ids = json["ids"] as? [String], !ids.isEmpty,
              let session = JSON.string(json["session"])
        else { return nil }
        self.init(ids: ids, session: session, asked: JSON.string(json["asked"]),
                  previous: JSON.string(json["previous"]))
    }

    var json: JSONObject {
        ["ids": ids, "session": session, "asked": JSON.orNull(asked), "previous": JSON.orNull(previous)]
    }
}

/// A feed request's state between rounds.
private struct FeedWalk {
    static let feedPhase = "feed"
    static let detailsPhase = "details"

    /// What the last round asked for.
    var phase = FeedWalk.feedPhase
    var limit: Int
    /// Apollo's `after`: what the request was asked with, nil for a first
    /// page. The page going out is stored with it, so that the same request
    /// made again, when nothing is stored under it, is known as this page
    /// asked again.
    var after: String?
    /// The walk's navigation session, which every feed call of the request
    /// carries: the session of the stored page the request continues, a new
    /// one when it continues none.
    var session: String
    /// The `after` the stored page this request continues is stored under:
    /// Apollo's `after` when a page is stored under it; else that of the
    /// page the feed stored last, or, when the request is a stored page
    /// asked again, what that page continued; nil when the request
    /// continues no stored page. The page going out is stored with it, so
    /// the walk's later requests find the earlier pages through this one.
    var previous: String?
    /// Posts not returned yet, in feed order: leftovers, then what the feed
    /// calls added.
    var picked: [String] = []
    /// Where the next feed call continues; nil for a first call, and at the
    /// end of the feed.
    var cursor: String?
    /// Whether the feed has more after `picked`.
    var more = true
    var feedCalls = 0
    /// The posts the walk's earlier pages returned, as round 1 read them
    /// back from its stored pages: newest page first, at most
    /// `FeedPage.maxWalkIDs`.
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
        // `after` and `previous` go into the store with the page going out:
        // what the page was asked with, and which stored page it continued.
        // So each has to be there as `json` writes it: a string, or null (a
        // first page; a request that continues no stored page). Anything
        // else is malformed, not "none".
        let after = json["after"], previous = json["previous"]
        guard after is String || after is NSNull, previous is String || previous is NSNull else { return nil }
        self.phase = phase
        self.limit = limit
        self.after = JSON.string(after)
        self.session = session
        self.previous = JSON.string(previous)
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
            "previous": JSON.orNull(previous),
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
