// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What the load-more of one rendered `more` stub needs, stored under the
/// stub's synthetic ID (`spec/endpoints/morechildren.md` "The stub's key").
///
/// The stub goes to Apollo as `name: "t1_hz-<key>"`, `id: "hz-<key>"`,
/// `children: ["hz-<key>"]`, and comes back unchanged in `/api/morechildren`.
/// A key stands on its own (no stored tree), belongs to one account, and
/// lives 30 minutes from its creation or last use.
struct CommentStubKey {
    /// Marks a synthetic ID: `-` never occurs in a real one.
    static let marker = "hz-"

    /// The post's fullname.
    var post: String
    /// The `MoreComments` cursor.
    var cursor: String
    /// The `sortType` the cursor was made with.
    var sort: String
    /// The stub's parent: a comment's fullname, or the post's at depth 0.
    var parent: String
    /// The stub's rendered depth (the renumbered one in a single-thread read).
    var depth: Int
    /// The post's subreddit, for a load-more reply whose own post node has
    /// none. Not part of the spec's key; carried from the read that made it.
    var subreddit: String?
    var subredditID: String?

    var json: JSONObject {
        ["post": post, "cursor": cursor, "sort": sort, "parent": parent, "depth": depth,
         "subreddit": JSON.orNull(subreddit), "subredditID": JSON.orNull(subredditID)]
    }

    init(post: String, cursor: String, sort: String, parent: String, depth: Int, subreddit: String?,
         subredditID: String?) {
        self.post = post
        self.cursor = cursor
        self.sort = sort
        self.parent = parent
        self.depth = depth
        self.subreddit = subreddit
        self.subredditID = subredditID
    }

    init?(json: Any?) {
        guard let object = JSON.object(json), let post = JSON.string(object["post"]),
              let cursor = JSON.string(object["cursor"]), let sort = JSON.string(object["sort"]),
              let parent = JSON.string(object["parent"]), let depth = JSON.int(object["depth"])
        else { return nil }
        self.init(post: post, cursor: cursor, sort: sort, parent: parent, depth: depth,
                  subreddit: JSON.string(object["subreddit"]), subredditID: JSON.string(object["subredditID"]))
    }

    /// Stores the key under a new synthetic ID and returns it (`hz-<key>`).
    /// The key is random, so one from before an app restart can't name a
    /// stub made after it, and it can't meet a listing token in the
    /// account's key space.
    func mint(store: Store, account: String, now: TimeInterval) -> String {
        var id: String
        repeat {
            id = CommentStubKey.marker + String(UInt64.random(in: UInt64.min...UInt64.max), radix: 36)
        } while store.fresh(.commentStubKeys, account: account, key: id, now: now) != nil
        store.put(.commentStubKeys, account: account, key: id, value: json, now: now)
        return id
    }

    /// The key stored under a stub's `id` (`hz-<key>`), if it hasn't expired.
    static func find(_ id: String, store: Store, account: String, now: TimeInterval) -> CommentStubKey? {
        CommentStubKey(json: store.fresh(.commentStubKeys, account: account, key: id, now: now))
    }

    /// Counts a use: the key's 30 minutes start again. It stays valid, since
    /// Apollo may send the same stub again after a failed load.
    func touch(_ id: String, store: Store, account: String, now: TimeInterval) {
        store.put(.commentStubKeys, account: account, key: id, value: json, now: now)
    }
}

/// `POST /api/morechildren.json`: the comments behind one `more` stub that
/// Houston rendered (`spec/endpoints/morechildren.md`).
///
/// 1. The form's `id` names the stub. A stub that isn't Houston's (no `hz-`)
///    is a real legacy one and declines `unsupported`; a key that's no longer
///    stored declines `failed`; a `link_id` that isn't the key's post declines
///    `unsupported`.
/// 2. One `PostComments` with `after` = the stored cursor and the stored
///    sort, `count` unset.
/// 3. The reply is legacy's flat list: every comment on its own with a depth
///    derived from its parent, new stubs with fresh keys.
enum MoreChildren: Endpoint {
    static let name = "morechildren"

    static func handles(method: String, path: String) -> Bool {
        method == "POST" && path == "/api/morechildren.json"
    }

    /// The form fields Apollo sends (`spec/endpoints/morechildren.md` "How
    /// Apollo calls it"). Anything else may ask for something this endpoint
    /// doesn't do.
    static let formFields: Set<String> = ["link_id", "id", "children", "sort", "limit_children", "api_type", "raw_json"]
    /// The same two RedditKit adds to every request, should they arrive in the URL.
    static let queryParameters: Set<String> = ["api_type", "raw_json"]

    // State keys.
    private static let stubKey = "stub"
    private static let callKey = "comments"

    static func start(_ request: LegacyRequest, store: Store) throws -> EndpointResult {
        let id = request.form["id"] ?? ""
        let children = request.form["children"] ?? ""
        // A real legacy stub, from a `.json` page: the `.json` route's.
        guard id.contains(CommentStubKey.marker) || children.contains(CommentStubKey.marker) else {
            throw Decline(.unsupported, "morechildren: not a stub Houston rendered")
        }
        if let field = request.form.keys.sorted().first(where: { !formFields.contains($0) }) {
            throw Decline(.unsupported, "morechildren: the form field \(field) isn't covered")
        }
        if let parameter = request.query.keys.sorted().first(where: { !queryParameters.contains($0) }) {
            throw Decline(.unsupported, "morechildren: the query parameter \(parameter) isn't covered")
        }
        if let limit = request.form["limit_children"], !["0", "false", ""].contains(limit.lowercased()) {
            throw Decline(.unsupported, "morechildren: limit_children=\(limit) isn't covered")
        }
        // Apollo sends one stub, exactly as Houston rendered it.
        let stubID = String(id.dropFirst(3))
        guard id.hasPrefix("t1_" + CommentStubKey.marker), stubID.count > CommentStubKey.marker.count,
              children == stubID else {
            throw Decline(.unsupported, "morechildren: id and children aren't one of Houston's stubs")
        }
        guard let link = request.form["link_id"], !link.isEmpty else {
            throw Decline(.unsupported, "morechildren: no link_id")
        }

        guard let key = CommentStubKey.find(stubID, store: store, account: request.account, now: request.now) else {
            throw Decline(.failed, "morechildren: the stub's key isn't stored (expired, or the app restarted)")
        }
        guard key.post == link else {
            throw Decline(.unsupported, "morechildren: link_id isn't the stub's post")
        }
        key.touch(stubID, store: store, account: request.account, now: request.now)

        // The stored sort, not the form's: it's what the cursor was made with.
        let call = PlannedCall(key: callKey, operation: Operations.postComments,
                               variables: ["id": key.post, "after": key.cursor, "sortType": key.sort])
        return .calls([call], state: [stubKey: key.json])
    }

    static func resume(_ request: LegacyRequest, store: Store, state: JSONObject,
                       results: [String: Any]) throws -> EndpointResult {
        guard let key = CommentStubKey(json: state[stubKey]) else {
            throw Decline(.failed, "morechildren: malformed state")
        }
        guard let root = results[callKey] else { throw Decline(.failed, "morechildren: no PostComments result") }
        if root is NSNull { throw Decline(.notFound, "PostComments: postInfoById is null") }
        guard let post = JSON.object(root), let trees = JSON.array(JSON.path(post, "commentForest", "trees")) else {
            throw Decline(.failed, "PostComments: no commentForest.trees")
        }

        // The reply's own post node is partial but names the subreddit.
        let context = CommentRenderer.PostContext(
            fullname: key.post,
            subreddit: JSON.string(JSON.path(post, "subreddit", "name")) ?? key.subreddit,
            subredditID: JSON.string(JSON.path(post, "subreddit", "id")) ?? key.subredditID,
            linkAuthor: nil, createdUTC: nil)
        let renderer = CommentRenderer(store: store, account: request.account, now: request.now, post: context,
                                       sort: key.sort)
        do {
            var entries = try CommentForest.parse(trees)
            try CommentForest.resolveDepths(&entries, post: key.post,
                                            base: CommentForest.Base(parent: key.parent, depth: key.depth))
            let things = try renderer.flat(CommentForest.pruned(entries))
            return .reply(status: 200, body: [
                "json": ["errors": [Any](), "data": ["things": things] as JSONObject] as JSONObject,
            ] as JSONObject)
        } catch let error as CommentForest.Failure {
            throw Decline(.failed, "morechildren: \(error.reason)")
        } catch let error as CommentRenderer.Failure {
            throw Decline(.failed, "morechildren: \(error.reason)")
        }
    }
}
