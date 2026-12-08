// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Drives `/comments` and `/api/morechildren` requests round by round, as the
/// tweak would. Like `Driver`, with a form for `POST`s.
struct CommentsDriver {
    var engine: Engine
    let store: Store
    var account = "t2_account"
    var username = "houston_test_user"
    var now: TimeInterval = 1_800_000_000

    /// Every round's steps of the last request, in order.
    private(set) var rounds: [[EmittedStep]] = []

    init(store: Store = Store()) {
        self.store = store
        engine = Engine(store: store)
    }

    func input(method: String = "GET", path: String, query: [String: String] = [:],
               form: [String: String]? = nil) -> [String: Any] {
        var input: [String: Any] = ["account": account, "username": username, "method": method, "path": path,
                                    "query": query, "now": NSNumber(value: now)]
        if let form = form { input["form"] = form }
        return input
    }

    /// Runs the request to its reply or decline, answering each step with `respond`.
    mutating func run(method: String = "GET", path: String, query: [String: String] = [:],
                      form: [String: String]? = nil,
                      respond: (EmittedStep) throws -> StepReply) rethrows -> NSDictionary {
        rounds = []
        var request = input(method: method, path: path, query: query, form: form)
        for _ in 0..<20 {
            let output = engine.run(request as NSDictionary).dictionary
            guard output["kind"] as? String == "steps" else { return output }
            let steps = (output["steps"] as! [NSDictionary]).map(Driver.parse)
            rounds.append(steps)
            var responses: [NSDictionary] = []
            for step in steps {
                let reply = try respond(step)
                responses.append(["id": step.id, "status": NSNumber(value: reply.status),
                                  "headers": reply.headers, "body": reply.body])
            }
            request["state"] = output["state"]
            request["responses"] = responses
        }
        XCTFail("no reply after 20 rounds")
        return [:]
    }

    /// `POST /api/morechildren.json` for a rendered stub, as Apollo sends it
    /// (`spec/endpoints/morechildren.md` "How Apollo calls it").
    mutating func loadMore(_ stub: [String: Any], post: String, sort: String = "best",
                           respond: (EmittedStep) throws -> StepReply) rethrows -> NSDictionary {
        let children = (stub["children"] as? [String]) ?? []
        return try run(method: "POST", path: "/api/morechildren.json", form: [
            "link_id": post, "id": stub["name"] as? String ?? "", "children": children.joined(separator: ","),
            "sort": sort, "limit_children": "0", "api_type": "json", "raw_json": "1",
        ], respond: respond)
    }

    /// The stored key of a rendered stub.
    func key(of stub: [String: Any]) -> CommentStubKey? {
        CommentStubKey.find(stub["id"] as? String ?? "", store: store, account: account, now: now)
    }
}

/// A comment listing flattened in depth-first order: Houston's reply or
/// legacy's `expected/` file, which have the same shape.
struct CommentThread {
    struct Item {
        var kind: String
        var data: [String: Any]
        /// The depth the nesting gives (the position in the tree, not `data.depth`).
        var nesting: Int
    }

    /// The post of the first listing; nil for a `morechildren` reply.
    var post: [String: Any]?
    var items: [Item] = []

    /// `[post listing, comment listing]`.
    init(thread document: Any?, file: StaticString = #filePath, line: UInt = #line) throws {
        let listings = try XCTUnwrap(document as? [[String: Any]], "not a two-listing reply", file: file, line: line)
        XCTAssertEqual(listings.count, 2, file: file, line: line)
        for listing in listings {
            XCTAssertEqual(listing["kind"] as? String, "Listing", file: file, line: line)
            let data = try XCTUnwrap(listing["data"] as? [String: Any], file: file, line: line)
            XCTAssertTrue(data["after"] is NSNull, file: file, line: line)
            XCTAssertTrue(data["before"] is NSNull, file: file, line: line)
        }
        let postChildren = try XCTUnwrap((listings[0]["data"] as? [String: Any])?["children"] as? [[String: Any]])
        XCTAssertEqual(postChildren.count, 1, file: file, line: line)
        XCTAssertEqual(postChildren.first?["kind"] as? String, "t3", file: file, line: line)
        post = postChildren.first?["data"] as? [String: Any]
        walk((listings[1]["data"] as? [String: Any])?["children"] as? [[String: Any]] ?? [], nesting: 0)
    }

    /// `{"json": {"errors": [], "data": {"things": […]}}}`.
    init(things document: Any?, file: StaticString = #filePath, line: UInt = #line) throws {
        let json = try XCTUnwrap((document as? [String: Any])?["json"] as? [String: Any], "not a morechildren reply",
                                 file: file, line: line)
        XCTAssertEqual((json["errors"] as? [Any])?.count, 0, file: file, line: line)
        let things = try XCTUnwrap((json["data"] as? [String: Any])?["things"] as? [[String: Any]], file: file, line: line)
        for thing in things {
            let data = thing["data"] as? [String: Any] ?? [:]
            items.append(Item(kind: thing["kind"] as? String ?? "?", data: data, nesting: data["depth"] as? Int ?? -1))
        }
    }

    private mutating func walk(_ children: [[String: Any]], nesting: Int) {
        for child in children {
            let data = child["data"] as? [String: Any] ?? [:]
            items.append(Item(kind: child["kind"] as? String ?? "?", data: data, nesting: nesting))
            if let replies = data["replies"] as? [String: Any] {
                walk((replies["data"] as? [String: Any])?["children"] as? [[String: Any]] ?? [], nesting: nesting + 1)
            }
        }
    }

    var comments: [Item] { items.filter { $0.kind == "t1" } }
    var stubs: [Item] { items.filter { $0.kind == "more" } }
    var commentIDs: [String] { comments.compactMap { $0.data["id"] as? String } }
    var byID: [String: [String: Any]] {
        var result: [String: [String: Any]] = [:]
        for item in comments { result[item.data["id"] as? String ?? "?"] = item.data }
        return result
    }

    /// Stubs Apollo would load through `morechildren` (`count > 0`).
    var loadableStubs: [[String: Any]] { stubs.map(\.data).filter { ($0["count"] as? Int ?? 0) > 0 } }
    /// "Continue thread…" stubs.
    var deepStubs: [[String: Any]] { stubs.map(\.data).filter { ($0["count"] as? Int ?? 0) == 0 } }

    /// The shape every reply must have, whatever it holds: `kind`s, IDs and
    /// names, each `depth` equal to its place in the tree, each `parent_id`
    /// the thing it's under, `replies` a listing or `""`, and stubs in
    /// Houston's form.
    func checkShape(post: String, renumbered: Bool = false, flat: Bool = false, at: String,
                    file: StaticString = #filePath, line: UInt = #line) {
        var parents: [Int: String] = [:]  // nesting → the comment at that level
        var seen = Set<String>()
        for item in items {
            let data = item.data
            let where_ = "\(at) \(item.kind) \(data["id"] ?? "?")"
            XCTAssertEqual(data["depth"] as? Int, item.nesting, "\(where_): depth", file: file, line: line)
            let parent = data["parent_id"] as? String ?? ""
            if !flat {
                if item.nesting == 0 {
                    if !renumbered { XCTAssertEqual(parent, post, "\(where_): parent_id", file: file, line: line) }
                } else {
                    XCTAssertEqual(parent, parents[item.nesting - 1], "\(where_): parent_id", file: file, line: line)
                }
            }
            XCTAssertLessThanOrEqual(item.nesting, 10, "\(where_): too deep", file: file, line: line)
            switch item.kind {
            case "t1":
                let id = data["id"] as? String ?? ""
                XCTAssertTrue(seen.insert(id).inserted, "\(where_): rendered twice", file: file, line: line)
                XCTAssertEqual(data["name"] as? String, "t1_" + id, where_, file: file, line: line)
                XCTAssertEqual(data["link_id"] as? String, post, where_, file: file, line: line)
                XCTAssertLessThan(item.nesting, 10, "\(where_): a comment at depth 10", file: file, line: line)
                XCTAssertTrue(data["body_html"] is NSNull, where_, file: file, line: line)
                if flat {
                    XCTAssertEqual(data["replies"] as? String, "", "\(where_): replies", file: file, line: line)
                } else if let replies = data["replies"] as? String {
                    XCTAssertEqual(replies, "", "\(where_): replies", file: file, line: line)
                } else {
                    let listing = data["replies"] as? [String: Any]
                    XCTAssertEqual(listing?["kind"] as? String, "Listing", "\(where_): replies", file: file, line: line)
                    let children = (listing?["data"] as? [String: Any])?["children"] as? [Any]
                    XCTAssertFalse(children?.isEmpty ?? true, "\(where_): an empty replies listing", file: file, line: line)
                }
                parents[item.nesting] = "t1_" + id
            case "more":
                let count = data["count"] as? Int ?? -1
                if count == 0 {
                    // A deep-thread stub: legacy's form, under a depth-9 comment.
                    XCTAssertEqual(data["id"] as? String, "_", where_, file: file, line: line)
                    XCTAssertEqual(data["name"] as? String, "t1__", where_, file: file, line: line)
                    XCTAssertEqual((data["children"] as? [Any])?.count, 0, where_, file: file, line: line)
                    XCTAssertEqual(item.nesting, 10, "\(where_): a deep stub above depth 10", file: file, line: line)
                    XCTAssertTrue(parent.hasPrefix("t1_"), where_, file: file, line: line)
                } else {
                    let id = data["id"] as? String ?? ""
                    XCTAssertTrue(id.hasPrefix("hz-") && id.count > 3, "\(where_): not a synthetic ID", file: file, line: line)
                    XCTAssertTrue(seen.insert(id).inserted, "\(where_): a key used twice", file: file, line: line)
                    XCTAssertEqual(data["name"] as? String, "t1_" + id, where_, file: file, line: line)
                    XCTAssertEqual(data["children"] as? [String], [id], where_, file: file, line: line)
                    XCTAssertGreaterThan(count, 0, where_, file: file, line: line)
                    XCTAssertLessThan(item.nesting, 10, "\(where_): a loadable stub at depth 10", file: file, line: line)
                }
            default:
                XCTFail("\(where_): unknown kind", file: file, line: line)
            }
        }
    }
}

/// Compares a rendered comment's `data` with legacy's, field by field, per
/// `spec/things.md` "Comment" and the test notes of
/// `spec/endpoints/comments.md`:
///
/// - only the fields Apollo reads are compared, plus `name` and `depth`;
/// - scores are compared loosely, and not at all on a `DeletedComment`
///   placeholder (Houston sends 0, legacy the real score);
/// - `send_replies` is skipped on the Android route, and elsewhere on other
///   people's comments; `body_html` is null by design;
/// - `removed_by_category` is skipped on kept tombstones (legacy leaves it out);
/// - `media_metadata` is compared for the entries Houston rendered, still
///   images and GIFs (`spec/things.md` "Inline media in comments"; legacy
///   has more: media GraphQL returned no asset for);
/// - `gilded` must be 0, whatever legacy says.
struct CommentComparison {
    /// Compare text fields (false for a legacy reply fetched without `raw_json=1`).
    var compareText = true
    /// The request's `username`.
    var viewer = "houston_test_user"
    /// The Android route has no source for `send_replies`.
    var android = true
    /// Skip `depth` when pairing a single-thread reply with a thread's.
    var compareDepth = true
    /// A single-thread read: see `collapsed_reason_code` below.
    var singleThread = false

    private(set) var mismatches: [String] = []
    private(set) var compared = 0
    private(set) var tombstones = 0
    private(set) var mediaEntries = 0

    static let exactFields = [
        "id", "name", "author", "parent_id", "link_id", "subreddit", "subreddit_id", "created_utc", "edited",
        "distinguished", "stickied", "score_hidden", "locked", "archived", "saved", "likes", "all_awardings",
    ]
    /// Moderator data: compared where legacy sends the key.
    static let moderatorFields = [
        "removed", "spam", "approved", "ignore_reports", "approved_by", "banned_by", "banned_at_utc", "mod_note",
        "mod_reason_by", "mod_reason_title", "user_reports", "mod_reports",
    ]

    mutating func compare(_ actual: [String: Any], _ expected: [String: Any], at path: String) {
        compared += 1
        let at = "\(path) t1_\(expected["id"] as? String ?? "?")"
        let placeholder = expected["author"] as? String == "[deleted]"
            && ["[deleted]", "[removed]"].contains(expected["body"] as? String ?? "")
        // A `DeletedComment` placeholder has no score of its own.
        let deleted = placeholder && actual["removed_by_category"] is NSNull
        if placeholder { tombstones += 1 }

        for field in CommentComparison.exactFields { equal(actual[field], expected[field], "\(at) \(field)") }
        // `gilded` is 0 by decision (`spec/things.md` "Awards"); legacy still
        // counts old gildings (1 or 2 on 2022 comments of the video thread).
        equal(actual["gilded"], 0, "\(at) gilded")
        // A focused reply doesn't collapse the focus's chain: its ancestors
        // have no `initiallyCollapsedReason` there, where the thread read and
        // legacy say `LOW_SCORE`.
        if !(singleThread && actual["collapsed_reason_code"] is NSNull) {
            equal(actual["collapsed_reason_code"], expected["collapsed_reason_code"], "\(at) collapsed_reason_code")
        }
        if compareDepth { equal(actual["depth"], expected["depth"], "\(at) depth") }
        for field in CommentComparison.moderatorFields where expected[field] != nil {
            equal(actual[field], expected[field], "\(at) \(field)")
        }
        // Absent on both sides, or equal.
        equal(actual["author_fullname"], expected["author_fullname"], "\(at) author_fullname")
        // Legacy sends it only when true.
        equal(actual["author_cakeday"], expected["author_cakeday"] ?? false, "\(at) author_cakeday")
        equal(actual["downs"], 0, "\(at) downs")
        if !(actual["body_html"] is NSNull) { mismatches.append("\(at) body_html isn't null") }
        if !android, expected["author"] as? String == viewer {
            equal(actual["send_replies"], expected["send_replies"], "\(at) send_replies")
        }
        if compareText {
            equal(actual["body"], expected["body"], "\(at) body")
            equal(actual["author_flair_text"], expected["author_flair_text"], "\(at) author_flair_text")
            // Absent and [] are the same.
            equal(actual["author_flair_richtext"] ?? [Any](), expected["author_flair_richtext"] ?? [Any](),
                  "\(at) author_flair_richtext")
        }
        if !deleted {
            loose(actual["score"], expected["score"], "\(at) score")
            loose(actual["ups"], expected["ups"], "\(at) ups")
        }
        if !placeholder, actual["removed_by_category"] != nil {
            mismatches.append("\(at) removed_by_category rendered on a live comment")
        }
        // `replies`: a listing on both sides or "" on both, unless the two
        // pages hold different parts of the thread; checked by the callers.

        let actualMedia = actual["media_metadata"] as? [String: [String: Any]] ?? [:]
        let expectedMedia = expected["media_metadata"] as? [String: [String: Any]] ?? [:]
        for (key, rendered) in actualMedia {
            mediaEntries += 1
            guard let legacy = expectedMedia[key] else {
                mismatches.append("\(at) media_metadata.\(key) rendered, legacy has none")
                continue
            }
            for field in ["status", "e", "m", "id"] {
                equal(rendered[field], legacy[field], "\(at) media_metadata.\(key).\(field)")
            }
            let rs = rendered["s"] as? [String: Any] ?? [:], ls = legacy["s"] as? [String: Any] ?? [:]
            for field in ["x", "y"] { equal(rs[field], ls[field], "\(at) media_metadata.\(key).s.\(field)") }
            if rendered["e"] as? String == "Image", rs["u"] as? String == nil {
                mismatches.append("\(at) media_metadata.\(key).s.u is missing")
            }
            // A GIF's URL is `s.gif`, on both routes; legacy's own URLs are
            // signed, and its `s.mp4`, `t` and `ext` have no GraphQL source
            // on the Android route, so none of those is compared.
            if rendered["e"] as? String == "AnimatedImage", rs["gif"] as? String == nil {
                mismatches.append("\(at) media_metadata.\(key).s.gif is missing")
            }
            // Legacy's `p` for an animated image is one small thumbnail from
            // another host; GraphQL has the asset's own sizes.
            if rendered["e"] as? String == "AnimatedImage" { continue }
            let rp = rendered["p"] as? [[String: Any]] ?? [], lp = legacy["p"] as? [[String: Any]] ?? []
            if rp.count != lp.count {
                mismatches.append("\(at) media_metadata.\(key).p: \(rp.count) vs legacy \(lp.count)")
            } else {
                for (index, pair) in zip(rp, lp).enumerated() {
                    for field in ["x", "y"] {
                        equal(pair.0[field], pair.1[field], "\(at) media_metadata.\(key).p[\(index)].\(field)")
                    }
                }
            }
        }
    }

    private mutating func equal(_ actual: Any?, _ expected: Any?, _ what: String) {
        if !PostComparison.same(actual, expected) {
            mismatches.append("\(what): \(describe(actual)) vs legacy \(describe(expected))")
        }
    }

    private mutating func loose(_ actual: Any?, _ expected: Any?, _ what: String) {
        guard let a = (actual as? NSNumber)?.doubleValue, let e = (expected as? NSNumber)?.doubleValue else {
            return mismatches.append("\(what): \(describe(actual)) vs legacy \(describe(expected))")
        }
        if abs(a - e) > max(10, abs(e) * 0.2) { mismatches.append("\(what): \(a) vs legacy \(e)") }
    }

    private func describe(_ value: Any?) -> String {
        guard let value = value else { return "<absent>" }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text.count > 160 ? String(text.prefix(160)) + "…" : text
        }
        return "\(value)"
    }
}

/// Helpers for replaying comment fixtures.
enum CommentFixtures {
    /// A GraphQL post node built from legacy's post, to seed the store: no
    /// `replay-android-web` folder fetches the post
    /// (`spec/endpoints/comments.md` "Test notes", "The post half").
    static func postNode(from legacy: [String: Any]) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        let created = formatter.string(from: Date(timeIntervalSince1970: (legacy["created_utc"] as? NSNumber)?.doubleValue ?? 0))
        let fullname = "t3_" + (legacy["id"] as? String ?? "")
        let subreddit: [String: Any] = [
            "id": legacy["subreddit_id"] ?? NSNull(), "name": legacy["subreddit"] ?? NSNull(),
            "type": (legacy["subreddit_type"] as? String ?? "public").uppercased(), "modPermissions": NSNull(),
        ]
        let deleted = legacy["author"] as? String == "[deleted]" && legacy["selftext"] as? String == "[deleted]"
        if deleted {
            return ["__typename": "DeletedSubredditPost", "id": fullname, "title": legacy["title"] ?? "",
                    "permalink": legacy["permalink"] ?? NSNull(), "url": NSNull(), "createdAt": created,
                    "editedAt": NSNull(), "commentCount": legacy["num_comments"] ?? 0,
                    "isSelfPost": legacy["is_self"] ?? false, "suggestedCommentSort": NSNull(), "subreddit": subreddit]
        }
        var author: Any = NSNull()
        if let name = legacy["author"] as? String, name != "[deleted]" {
            author = ["__typename": "Redditor", "id": legacy["author_fullname"] ?? NSNull(), "displayName": name]
        }
        return [
            "__typename": "SubredditPost", "id": fullname, "title": legacy["title"] ?? "",
            "permalink": legacy["permalink"] ?? NSNull(), "url": legacy["url"] ?? NSNull(),
            "domain": legacy["domain"] ?? NSNull(), "createdAt": created, "editedAt": NSNull(),
            "commentCount": legacy["num_comments"] ?? 0, "score": legacy["score"] ?? 0, "voteState": "NONE",
            "isSelfPost": legacy["is_self"] ?? false, "isNsfw": legacy["over_18"] ?? false,
            "authorInfo": author, "subreddit": subreddit,
        ]
    }

    /// Stores `node` as the driver's account would have it from `PostInfoById`.
    static func seed(_ node: [String: Any], into driver: CommentsDriver) {
        driver.store.put(.posts, account: driver.account, key: node["id"] as? String ?? "", value: node, now: driver.now)
    }

    /// The fixture's captured reply as a step's answer.
    static func reply(_ call: Fixture.Call) -> StepReply {
        StepReply(status: call.status, headers: call.headers, body: call.bodyData)
    }

    /// Answers each `PostComments` step with the fixture call that sent the
    /// same variables, and fails for any other step.
    static func respond(from fixture: Fixture, file: StaticString = #filePath,
                        line: UInt = #line) -> (EmittedStep) throws -> StepReply {
        { step in
            let call = try XCTUnwrap(fixture.calls.first {
                $0.operation == step.operation && PostComparison.same($0.variables, step.variables)
            }, "\(fixture.name) has no \(step.operation) call with \(step.variables)", file: file, line: line)
            return reply(call)
        }
    }

    /// The `trees` of a captured comments reply.
    static func trees(_ call: Fixture.Call) -> [[String: Any]] {
        let data = (call.body as? [String: Any])?["data"] as? [String: Any]
        let forest = (data?["postInfoById"] as? [String: Any])?["commentForest"] as? [String: Any]
        return forest?["trees"] as? [[String: Any]] ?? []
    }

    /// The legacy call whose `expected/` file is `file`.
    static func legacy(_ fixture: Fixture, _ file: String) throws -> Fixture.Legacy {
        try XCTUnwrap(fixture.legacy.first { $0.expectedFile == "expected/" + file }, "\(fixture.name) has no \(file)")
    }

    /// The groups of siblings (by parent) whose shared comments are in a
    /// different order in the two threads, out of all groups with more than
    /// one shared comment.
    static func siblingOrderDifferences(_ actual: CommentThread, _ expected: CommentThread) -> (differing: Int, groups: Int) {
        let shared = Set(actual.commentIDs).intersection(expected.commentIDs)
        func groups(_ thread: CommentThread) -> [String: [String]] {
            var result: [String: [String]] = [:]
            for item in thread.comments {
                guard let id = item.data["id"] as? String, shared.contains(id) else { continue }
                result[item.data["parent_id"] as? String ?? "?", default: []].append(id)
            }
            return result
        }
        let a = groups(actual), e = groups(expected)
        var differing = 0, total = 0
        for (parent, ids) in e where ids.count > 1 {
            total += 1
            if a[parent] != ids { differing += 1 }
        }
        return (differing, total)
    }
}

/// Hand-made `PostComments` replies for planner tests.
enum CommentTrees {
    /// A live Android `Comment` entry. `overrides` replace node fields.
    static func comment(_ id: String, parent: String? = nil, depth: Int, author: String = "user_a",
                        _ overrides: [String: Any] = [:]) -> [String: Any] {
        var node: [String: Any] = [
            "__typename": "Comment", "id": id,
            "authorInfo": ["__typename": "Redditor", "id": "t2_" + author, "name": author, "isCakeDayNow": false],
            "authorFlair": NSNull(), "awardings": [Any](),
            "content": ["__typename": "Content", "markdown": "Body of \(id)", "richtextMedia": [Any]()],
            "createdAt": "2026-11-20T10:00:00.250000+0000", "editedAt": NSNull(), "distinguishedAs": NSNull(),
            "initiallyCollapsedReason": NSNull(), "isInitiallyCollapsed": false, "isArchived": false, "isLocked": false,
            "isRemoved": false, "isSaved": false, "isScoreHidden": false, "isStickied": false,
            "removedByCategory": NSNull(), "score": 7, "voteState": "NONE",
        ]
        for (key, value) in overrides { node[key] = value }
        return ["depth": depth, "parentId": parent ?? NSNull(), "childCount": 0, "more": NSNull(), "node": node]
    }

    /// A `Comment` a moderator removed.
    static func removed(_ id: String, parent: String? = nil, depth: Int) -> [String: Any] {
        comment(id, parent: parent, depth: depth, [
            "authorInfo": NSNull(), "content": NSNull(), "isRemoved": true, "removedByCategory": "MODERATOR",
            "initiallyCollapsedReason": "MOD_REMOVED", "isInitiallyCollapsed": true, "score": 12,
        ])
    }

    /// An Android `DeletedComment` entry: no `id`.
    static func deleted(parent: String? = nil, depth: Int, collapsed: Bool = true) -> [String: Any] {
        ["depth": depth, "parentId": parent ?? NSNull(), "childCount": 0, "more": NSNull(), "node": [
            "__typename": "DeletedComment", "createdAt": "2026-11-19T08:30:00.900000+0000",
            "isInitiallyCollapsed": collapsed, "moderationInfo": NSNull(), "removedByCategory": "DELETED",
        ] as [String: Any]]
    }

    static func more(parent: String? = nil, depth: Int, count: Int = 3, cursor: String, tooDeep: Bool = false) -> [String: Any] {
        ["depth": depth, "parentId": parent ?? NSNull(), "childCount": count, "node": NSNull(),
         "more": ["count": count, "cursor": cursor, "isTooDeepForCount": tooDeep] as [String: Any]]
    }

    /// The reply's partial post node around `trees`.
    static func root(_ trees: [[String: Any]], post: String = "t3_post1", subreddit: [String: Any]? = ["id": "t5_sub1", "name": "testsub"]) -> [String: Any] {
        var node: [String: Any] = [
            "__typename": "SubredditPost", "id": post, "title": "A post", "commentCount": trees.count, "isLocked": false,
            "isNsfw": false,
            "commentForest": ["__typename": "CommentForest", "appliedSort": "CONFIDENCE",
                              "pageInfo": ["commentCount": trees.count, "hasNextPage": false], "trees": trees] as [String: Any],
        ]
        if let subreddit = subreddit { node["subreddit"] = subreddit }
        return node
    }

    /// A good `PostComments` reply holding `trees`.
    static func reply(_ trees: [[String: Any]], post: String = "t3_post1") -> StepReply {
        .json(["data": ["postInfoById": root(trees, post: post)]])
    }

    /// A full post node, as `PostInfoById` returns it, reduced to what the renderer needs.
    static func postNode(_ post: String = "t3_post1", author: String? = "op_user") -> [String: Any] {
        var legacy: [String: Any] = ["id": String(post.dropFirst(3)), "title": "A post", "created_utc": 1_795_000_000,
                                     "subreddit": "testsub", "subreddit_id": "t5_sub1", "subreddit_type": "public",
                                     "num_comments": 3, "score": 10, "is_self": true]
        legacy["author"] = author ?? "[deleted]"
        if let author = author { legacy["author_fullname"] = "t2_" + author }
        return CommentFixtures.postNode(from: legacy)
    }

    static func postReply(_ post: String = "t3_post1") -> StepReply {
        .json(["data": ["postInfoById": postNode(post)]])
    }

    /// Answers `PostInfoById` with the post and every `PostComments` with `trees`.
    static func respond(_ trees: [[String: Any]], post: String = "t3_post1") -> (EmittedStep) -> StepReply {
        { step in step.operation == "PostInfoById" ? postReply(post) : reply(trees, post: post) }
    }
}
