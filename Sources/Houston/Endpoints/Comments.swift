// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// `GET /comments/<post>.json`, a post and its comment tree, and the
/// single-thread form `GET /comments/<post>/_/<comment>.json?context=<n>`
/// (`spec/endpoints/comments.md`).
///
/// Thread:
/// 1. Round 1: `PostInfoById` for the post, unless it's fresh in the store,
///    and Android's `PostComments`, which is always fetched.
/// 2. The reply is two listings: the post, and the comments as a tree with a
///    `more` stub (and a stored key) per `MoreComments` entry.
///
/// Single thread:
/// 1. Round 1: the same two calls, `PostComments` with
///    `focusedCommentContext`, `count: 200` and `maxDepth: 10`.
/// 2. The focused comment's `context` nearest ancestors, the comment and its
///    replies are kept and renumbered from depth 0.
/// 3. Round 2, only when the focused comment has a reply stub: one load-more
///    on it, whose comments replace the stub. If that call fails, the stub
///    stays.
///
/// A null post declines `not-found`, as does a single-thread read whose
/// focused comment isn't in the reply. A sort outside the spec's table, an
/// unknown parameter and any other path form decline `unsupported`.
enum Comments: Endpoint {
    static let name = "comments"

    static func handles(method: String, path: String) -> Bool {
        method == "GET" && path.hasPrefix(pathPrefix) && path.hasSuffix(pathSuffix)
    }

    private static let pathPrefix = "/comments/"
    private static let pathSuffix = ".json"

    /// Legacy `sort` to `sortType`. `live` and `random` aren't here: no legacy
    /// counterpart Apollo uses, and a refused enum value fails the whole call.
    static let sortTypes: [String: String] = [
        "best": "CONFIDENCE", "confidence": "CONFIDENCE", "top": "TOP", "new": "NEW",
        "controversial": "CONTROVERSIAL", "old": "OLD", "qa": "QA",
    ]
    static let defaultSortType = "CONFIDENCE"

    /// The parameters Apollo sends (`sort`, `limit`, `raw_json`, `api_type`,
    /// and `context` with a comment). Any other may change legacy's reply in a
    /// way this endpoint doesn't follow (`comment`, `depth`, `truncate`, …).
    static let parameters: Set<String> = ["sort", "limit", "raw_json", "api_type", "context"]

    /// The server caps `count` here; a larger `limit` leaves it unset.
    static let maxCount = 200
    /// The ancestors a single-thread read shows when the request names none.
    static let defaultContext = 3
    /// Legacy's largest `context`, and the largest one captured.
    static let maxContext = 8

    // State keys.
    private static let phaseKey = "phase"
    private static let postKey = "post"
    private static let sortKey = "sort"
    private static let postThingKey = "postThing"
    private static let focusKey = "focus"
    private static let contextKey = "context"
    private static let entriesKey = "entries"
    private static let focusIndexKey = "focusIndex"
    private static let stubIndexKey = "stubIndex"
    // Call keys, and the phases named after the calls they wait for.
    private static let commentsCall = "comments"
    private static let postCall = "post"
    private static let repliesCall = "replies"

    // MARK: - Request

    /// The post's ID and, in the single-thread form, the comment's, both
    /// without prefix. Only `/comments/<post>.json` and
    /// `/comments/<post>/_/<comment>.json` with lowercase base-36 IDs are
    /// answered.
    static func target(_ path: String) throws -> (post: String, comment: String?) {
        let inner = path.dropFirst(pathPrefix.count).dropLast(pathSuffix.count)
        let parts = inner.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1 where isPlainID(parts[0]):
            return (parts[0], nil)
        case 3 where isPlainID(parts[0]) && parts[1] == "_" && isPlainID(parts[2]):
            return (parts[0], parts[2])
        default:
            throw Decline(.unsupported, "comments: \(path) isn't /comments/<post>.json or /comments/<post>/_/<comment>.json")
        }
    }

    /// Lowercase base 36, as Reddit's IDs are.
    static func isPlainID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122) }
    }

    /// `sortType` for the request's `sort`; `CONFIDENCE` without one.
    static func sortType(_ query: [String: String]) throws -> String {
        guard let sort = query["sort"] else { return defaultSortType }
        guard let type = sortTypes[sort] else {
            throw Decline(.unsupported, "comments: sort=\(sort) isn't covered")
        }
        return type
    }

    /// `count` for the request's `limit`: the limit up to 200, unset (nil)
    /// above that or without one. A `limit` that isn't a positive integer
    /// declines.
    static func count(_ query: [String: String]) throws -> Int? {
        guard let text = query["limit"] else { return nil }
        guard let limit = Int(text), limit > 0 else {
            throw Decline(.unsupported, "comments: limit=\(text) isn't a positive number")
        }
        return limit > maxCount ? nil : limit
    }

    /// The ancestors to show: `context`, 3 without one. Outside 0…8 declines.
    static func context(_ query: [String: String]) throws -> Int {
        guard let text = query["context"] else { return defaultContext }
        guard let context = Int(text), (0...maxContext).contains(context) else {
            throw Decline(.unsupported, "comments: context=\(text) isn't 0 to \(maxContext)")
        }
        return context
    }

    // MARK: - Rounds

    static func start(_ request: LegacyRequest, store: Store) throws -> EndpointResult {
        let target = try self.target(request.path)
        if let parameter = request.query.keys.sorted().first(where: { !parameters.contains($0) }) {
            throw Decline(.unsupported, "comments: the parameter \(parameter) isn't covered")
        }
        let sort = try sortType(request.query)
        let count = try self.count(request.query)
        let post = "t3_" + target.post

        var state: JSONObject = [phaseKey: commentsCall, postKey: post, sortKey: sort]
        var calls: [PlannedCall] = []
        if let node = store.fresh(.posts, account: request.account, key: post, now: request.now) as? JSONObject {
            state[postThingKey] = try renderPost(node, request: request, store: store)
        } else {
            calls.append(PlannedCall(key: postCall, operation: Operations.postInfoById, variables: ["id": post]))
        }

        var variables: JSONObject = ["id": post, "sortType": sort]
        if let comment = target.comment {
            // The focused form fails without both `count` and `maxDepth`.
            variables["focusedCommentContext"] = ["commentId": "t1_" + comment]
            variables["numParents"] = 3
            variables["count"] = maxCount
            variables["maxDepth"] = CommentForest.depthLimit
            state[focusKey] = "t1_" + comment
            state[contextKey] = try context(request.query)
        } else if let count = count {
            variables["count"] = count
        }
        // Always fetched: no thread is answered from the store.
        calls.append(PlannedCall(key: commentsCall, operation: Operations.postComments, variables: variables))
        return .calls(calls, state: state)
    }

    static func resume(_ request: LegacyRequest, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult {
        guard let phase = JSON.string(state[phaseKey]), let post = JSON.string(state[postKey]),
              let sort = JSON.string(state[sortKey])
        else { throw Decline(.failed, "comments: malformed state") }

        do {
            if phase == repliesCall {
                return try finishFocus(request, store: store, state: state, post: post, sort: sort, results: results)
            }

            // The post: from the store at round 1, or from `PostInfoById` now.
            let postThing: JSONObject
            if let stored = JSON.object(state[postThingKey]) {
                postThing = stored
            } else {
                guard let root = results[postCall] else { throw Decline(.failed, "comments: no PostInfoById result") }
                if root is NSNull { throw Decline(.notFound, "PostInfoById: postInfoById is null") }
                guard let node = JSON.object(root) else {
                    throw Decline(.failed, "PostInfoById: postInfoById isn't an object")
                }
                postThing = try renderPost(node, request: request, store: store)
                store.put(.posts, account: request.account, key: post, value: node, now: request.now)
            }

            guard let root = results[commentsCall] else { throw Decline(.failed, "comments: no PostComments result") }
            if root is NSNull { throw Decline(.notFound, "PostComments: postInfoById is null") }
            guard let trees = JSON.array(JSON.path(root, "commentForest", "trees")) else {
                throw Decline(.failed, "PostComments: no commentForest.trees")
            }
            var entries = try CommentForest.parse(trees)
            try CommentForest.resolveDepths(&entries, post: post)

            guard let focusID = JSON.string(state[focusKey]) else {
                let renderer = self.renderer(request, store: store, postThing: postThing, post: post, sort: sort)
                return reply(postThing, try renderer.nested(CommentForest.pruned(entries)))
            }

            // Single thread.
            guard let context = JSON.int(state[contextKey]) else { throw Decline(.failed, "comments: malformed state") }
            guard let found = CommentForest.focus(&entries, comment: focusID) else {
                throw Decline(.notFound, "comments: \(focusID) isn't in the focused reply")
            }
            let crop = CommentForest.cropped(entries, focus: found, context: context)
            // The focus's replies come as a stub: load them in one more round.
            if let stub = crop.entries.firstIndex(where: { $0.kind == .more && $0.parentID == focusID }),
               let cursor = JSON.string(crop.entries[stub].payload["cursor"]), !cursor.isEmpty {
                var next = state
                next[phaseKey] = repliesCall
                next[postThingKey] = postThing
                next[entriesKey] = crop.entries.map(\.json)
                next[focusIndexKey] = crop.focus
                next[stubIndexKey] = stub
                let variables: JSONObject = ["id": post, "sortType": sort, "after": cursor, "count": maxCount,
                                             "maxDepth": CommentForest.depthLimit]
                return .calls([PlannedCall(key: repliesCall, operation: Operations.postComments, variables: variables,
                                           optional: true)], state: next)
            }
            let renderer = self.renderer(request, store: store, postThing: postThing, post: post, sort: sort)
            return reply(postThing, try renderer.nested(CommentForest.pruned(crop.entries, focus: crop.focus)))
        } catch let error as CommentForest.Failure {
            throw Decline(.failed, "comments: \(error.reason)")
        } catch let error as CommentRenderer.Failure {
            throw Decline(.failed, "comments: \(error.reason)")
        }
    }

    /// The last round of a single-thread read: the focused comment's replies
    /// take the place of its reply stub. When the load-more failed or its
    /// reply can't be placed under the focus, the stub stays, so Apollo can
    /// still load the replies through `/api/morechildren`.
    private static func finishFocus(_ request: LegacyRequest, store: Store, state: JSONObject, post: String,
                                    sort: String, results: [String: Any]) throws -> EndpointResult {
        guard let postThing = JSON.object(state[postThingKey]), let rawEntries = JSON.array(state[entriesKey]),
              let focus = JSON.int(state[focusIndexKey]), let stub = JSON.int(state[stubIndexKey])
        else { throw Decline(.failed, "comments: malformed state") }
        var entries: [CommentForest.Entry] = []
        for raw in rawEntries {
            guard let entry = CommentForest.Entry(json: raw) else { throw Decline(.failed, "comments: malformed state") }
            entries.append(entry)
        }
        guard entries.indices.contains(focus), entries.indices.contains(stub), let focusID = entries[focus].id else {
            throw Decline(.failed, "comments: malformed state")
        }

        if let replies = focusReplies(results[repliesCall], post: post, focusID: focusID, depth: entries[stub].depth) {
            entries.replaceSubrange(stub...stub, with: replies)
        }
        let renderer = self.renderer(request, store: store, postThing: postThing, post: post, sort: sort)
        // The stub comes after the focus, so the focus keeps its index.
        return reply(postThing, try renderer.nested(CommentForest.pruned(entries, focus: focus)))
    }

    /// The load-more's entries, placed under the focus at the stub's depth.
    /// Nil when the call failed (no result), or when its reply is unusable or
    /// holds an entry that isn't under the focus.
    private static func focusReplies(_ root: Any?, post: String, focusID: String, depth: Int) -> [CommentForest.Entry]? {
        guard let trees = JSON.array(JSON.path(root, "commentForest", "trees")),
              var entries = try? CommentForest.parse(trees),
              (try? CommentForest.resolveDepths(&entries, post: "", base: CommentForest.Base(parent: focusID, depth: depth))) != nil,
              // An entry with no `parentId` would hang under the post.
              entries.allSatisfy({ $0.parentID != nil })
        else { return nil }
        return entries
    }

    // MARK: - Rendering

    private static func renderPost(_ node: JSONObject, request: LegacyRequest, store: Store) throws -> JSONObject {
        do {
            return try PostRenderer(store: store, account: request.account, now: request.now).thing(node)
        } catch let error as PostRenderer.Failure {
            throw Decline(.failed, "comments: \(error.reason)")
        }
    }

    /// A comment renderer for the post in `postThing`: its subreddit for
    /// every comment, and its author as `link_author`.
    private static func renderer(_ request: LegacyRequest, store: Store, postThing: JSONObject, post: String,
                                 sort: String) -> CommentRenderer {
        let data = JSON.object(postThing["data"]) ?? [:]
        let author = JSON.string(data["author"])
        let context = CommentRenderer.PostContext(
            fullname: post,
            subreddit: JSON.string(data["subreddit"]),
            subredditID: JSON.string(data["subreddit_id"]),
            linkAuthor: author == "[deleted]" ? nil : author,
            createdUTC: JSON.double(data["created_utc"]))
        return CommentRenderer(store: store, account: request.account, now: request.now, post: context, sort: sort)
    }

    /// The two listings: the post, then the comments.
    private static func reply(_ postThing: JSONObject, _ comments: [JSONObject]) -> EndpointResult {
        .reply(status: 200, body: [CommentRenderer.listing([postThing], dist: 1), CommentRenderer.listing(comments)])
    }
}
