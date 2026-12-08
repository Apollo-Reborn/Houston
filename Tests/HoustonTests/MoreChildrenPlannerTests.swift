// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// `/api/morechildren.json` with hand-made replies: the stub's key, the
/// declines, and the depth and parent rules of
/// `spec/endpoints/morechildren.md`.
final class MoreChildrenPlannerTests: XCTestCase {
    private let post = "t3_post1"

    /// A thread whose stubs the tests load: a reply-chain stub at depth 2
    /// under `t1_b`, a sibling stub at depth 1 under `t1_a`, and the trailing
    /// top-level stub.
    private var threadTrees: [[String: Any]] {
        [CommentTrees.comment("t1_a", depth: 0), CommentTrees.comment("t1_b", parent: "t1_a", depth: 1),
         CommentTrees.more(parent: "t1_b", depth: 2, count: 2, cursor: "cursor-chain"),
         CommentTrees.more(parent: "t1_a", depth: 1, count: 4, cursor: "cursor-siblings"),
         CommentTrees.more(depth: 0, count: 30, cursor: "cursor-top")]
    }

    /// Reads the thread and returns its three stubs: chain, siblings, top.
    private func stubs(_ driver: inout CommentsDriver, sort: String? = nil, file: StaticString = #filePath,
                       line: UInt = #line) throws -> [[String: Any]] {
        let output = driver.run(path: "/comments/post1.json", query: sort.map { ["sort": $0] } ?? [:],
                                respond: CommentTrees.respond(threadTrees))
        let stubs = try CommentThread(thread: output.replyBody, file: file, line: line).stubs.map(\.data)
        XCTAssertEqual(stubs.count, 3, file: file, line: line)
        return stubs
    }

    private func form(_ stub: [String: Any], link: String? = "t3_post1") -> [String: String] {
        var form = ["id": stub["name"] as? String ?? "", "children": ((stub["children"] as? [String]) ?? []).joined(separator: ","),
                    "sort": "best", "limit_children": "0", "api_type": "json", "raw_json": "1"]
        if let link = link { form["link_id"] = link }
        return form
    }

    private func noCall(_ step: EmittedStep) -> StepReply {
        XCTFail("no call expected")
        return .json([:])
    }

    // MARK: - The request and the key

    /// The load-more cursor travels from the `/comments` reply into the
    /// `morechildren` call through the stub alone: Apollo sends back only the
    /// stub's `name` and `children`.
    func testCursorRoundTrip() throws {
        var driver = CommentsDriver()
        let stubs = try stubs(&driver, sort: "top")
        for (stub, cursor) in zip(stubs, ["cursor-chain", "cursor-siblings", "cursor-top"]) {
            let output = driver.loadMore(stub, post: post) { _ in CommentTrees.reply([]) }
            XCTAssertEqual(output.kind, "reply", "\(output)")
            // One call: the post, the stored cursor, the stored sort, and no `count`.
            XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostComments"]])
            XCTAssertEqual(driver.rounds[0][0].id, "1-1")
            XCTAssertTrue(PostComparison.same(driver.rounds[0][0].variables, [
                "id": post, "after": cursor, "sortType": "TOP", "includePremiumAvatarTreatment": false,
                "includeConsistencyToken": false, "includeCommentsHtmlField": false,
            ] as [String: Any]), "\(driver.rounds[0][0].variables)")
        }
    }

    /// The sort stored with the stub is used, not the form's: it's what the cursor was made with.
    func testStoredSortWinsOverTheForms() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver, sort: "controversial")[0]
        var fields = form(stub)
        for sort in ["new", "best", "garbage"] {
            fields["sort"] = sort
            _ = driver.run(method: "POST", path: "/api/morechildren.json", form: fields) { _ in CommentTrees.reply([]) }
            XCTAssertEqual(driver.rounds[0][0].variables["sortType"] as? String, "CONTROVERSIAL", sort)
        }
        fields.removeValue(forKey: "sort")
        XCTAssertEqual(driver.run(method: "POST", path: "/api/morechildren.json", form: fields) { _ in CommentTrees.reply([]) }.kind, "reply")
    }

    /// A stub that isn't Houston's (no `hz-`) is a real legacy one, from a `.json` page.
    func testLegacyStubsDeclineUnsupported() {
        let forms: [[String: String]] = [
            ["link_id": post, "id": "t1_abc123", "children": "abc123", "sort": "best", "limit_children": "0", "api_type": "json", "raw_json": "1"],
            ["link_id": post, "id": "t1_abc123", "children": "abc123,def456,ghi789", "sort": "best"],
            ["link_id": post, "id": "t1__", "children": ""],
            ["link_id": post],
            [:],
        ]
        for form in forms {
            var driver = CommentsDriver()
            let output = driver.run(method: "POST", path: "/api/morechildren.json", form: form, respond: noCall)
            XCTAssertEqual(output.kind, "decline", "\(form)")
            XCTAssertEqual(output.code, "unsupported", "\(form)")
        }
    }

    /// A key that isn't stored (expired, or the app restarted) can't be recovered.
    func testMissingKeyDeclinesFailed() throws {
        var driver = CommentsDriver()
        let output = driver.run(method: "POST", path: "/api/morechildren.json", form: [
            "link_id": post, "id": "t1_hz-1a2b", "children": "hz-1a2b", "sort": "best", "limit_children": "0",
            "api_type": "json", "raw_json": "1",
        ], respond: noCall)
        XCTAssertEqual(output.code, "failed")

        // A key cleared with its account is gone too.
        let stub = try stubs(&driver)[0]
        driver.store.clear(account: driver.account)
        XCTAssertEqual(driver.loadMore(stub, post: post, respond: noCall).code, "failed")
    }

    func testWrongOrMissingLinkDeclinesUnsupported() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[0]
        XCTAssertEqual(driver.loadMore(stub, post: "t3_other", respond: noCall).code, "unsupported")
        XCTAssertEqual(driver.run(method: "POST", path: "/api/morechildren.json", form: form(stub, link: nil), respond: noCall).code,
                       "unsupported")
        XCTAssertEqual(driver.run(method: "POST", path: "/api/morechildren.json", form: form(stub, link: ""), respond: noCall).code,
                       "unsupported")
        // The key survives all of that.
        XCTAssertEqual(driver.loadMore(stub, post: post) { _ in CommentTrees.reply([]) }.kind, "reply")
    }

    /// Apollo sends one stub, exactly as Houston rendered it; anything else isn't answered.
    func testMalformedRequestsDecline() throws {
        var driver = CommentsDriver()
        let stubs = try stubs(&driver)
        let good = form(stubs[0])
        let id = stubs[0]["id"] as! String, other = stubs[1]["id"] as! String
        var bad: [[String: String]] = []
        for (key, value) in [("children", "abc123"), ("children", "\(id),\(other)"), ("children", other), ("children", ""),
                             ("id", id), ("id", "t3_" + id), ("id", "t1_abc123"), ("id", "t1_hz-"),
                             ("limit_children", "1"), ("limit_children", "true"), ("depth", "3"), ("after", "x")] {
            var form = good
            form[key] = value
            if key == "id", value == "t1_hz-" { form["children"] = "hz-" }
            bad.append(form)
        }
        for form in bad {
            let output = driver.run(method: "POST", path: "/api/morechildren.json", form: form, respond: noCall)
            XCTAssertEqual(output.code, "unsupported", "\(form)")
        }
        // An unknown query parameter, and the wrong method or path.
        XCTAssertEqual(driver.run(method: "POST", path: "/api/morechildren.json", query: ["depth": "2"], form: good, respond: noCall).code,
                       "unsupported")
        XCTAssertEqual(driver.run(method: "GET", path: "/api/morechildren.json", query: good, respond: noCall).code, "unsupported")
        XCTAssertEqual(driver.run(method: "POST", path: "/api/morechildren", form: good, respond: noCall).code, "unsupported")
        XCTAssertEqual(driver.run(method: "POST", path: "/api/MoreChildren.json", form: good, respond: noCall).code, "unsupported")
        // RedditKit's two parameters may arrive in the URL.
        XCTAssertEqual(driver.run(method: "POST", path: "/api/morechildren.json", query: ["raw_json": "1", "api_type": "json"],
                                  form: good) { _ in CommentTrees.reply([]) }.kind, "reply")
    }

    /// A key lives 30 minutes from its creation or last use, stays valid
    /// after a use, and belongs to one account.
    func testKeyLifetime() throws {
        var driver = CommentsDriver()
        let stubs = try stubs(&driver)
        let start = driver.now
        let empty: (EmittedStep) -> StepReply = { _ in CommentTrees.reply([]) }

        // Used twice in a row: Apollo may send the same stub again after a failed load.
        XCTAssertEqual(driver.loadMore(stubs[0], post: post, respond: empty).kind, "reply")
        XCTAssertEqual(driver.loadMore(stubs[0], post: post) { _ in StepReply(status: 500, body: Data()) }.code, "failed")
        XCTAssertEqual(driver.loadMore(stubs[0], post: post, respond: empty).kind, "reply")

        // Each key on its own: 29 minutes later both are alive; the use restarts the first one's clock.
        driver.now = start + 29 * 60
        XCTAssertEqual(driver.loadMore(stubs[0], post: post, respond: empty).kind, "reply")
        driver.now = start + 31 * 60
        XCTAssertEqual(driver.loadMore(stubs[1], post: post, respond: noCall).code, "failed", "unused for 31 minutes")
        XCTAssertEqual(driver.loadMore(stubs[0], post: post, respond: empty).kind, "reply", "used 2 minutes ago")
        driver.now = start + 60 * 60
        XCTAssertEqual(driver.loadMore(stubs[0], post: post, respond: empty).kind, "reply", "used 29 minutes ago")
        driver.now = start + 91 * 60
        XCTAssertEqual(driver.loadMore(stubs[0], post: post, respond: noCall).code, "failed", "used 31 minutes ago")

        // Another account can't use this one's key.
        var mine = CommentsDriver()
        let fresh = try self.stubs(&mine)
        var other = CommentsDriver(store: mine.store)
        other.account = "t2_other"
        XCTAssertEqual(other.loadMore(fresh[0], post: post, respond: noCall).code, "failed")
        XCTAssertEqual(mine.loadMore(fresh[0], post: post, respond: empty).kind, "reply")
    }

    /// A thread read again mints new keys; the old stubs stay loadable.
    func testReadingAgainKeepsOldKeysValid() throws {
        var driver = CommentsDriver()
        let first = try stubs(&driver)
        let second = try stubs(&driver)
        XCTAssertTrue(Set(first.map { $0["id"] as! String }).isDisjoint(with: second.map { $0["id"] as! String }))
        XCTAssertEqual(driver.store.count(.keys), 6)
        for stub in first + second {
            XCTAssertEqual(driver.loadMore(stub, post: post) { _ in CommentTrees.reply([]) }.kind, "reply")
        }
    }

    // MARK: - The reply

    func testEmptyReplyIsAnEmptyList() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[0]
        let output = driver.loadMore(stub, post: post) { _ in CommentTrees.reply([]) }
        XCTAssertEqual(output["status"] as? NSNumber, 200)
        let body = try XCTUnwrap(output.replyBody as? [String: Any])
        XCTAssertTrue(PostComparison.same(body, ["json": ["errors": [Any](), "data": ["things": [Any]()]]] as [String: Any]), "\(body)")
    }

    /// Depths come from the parents: the same reply-chain load-more renders
    /// alike whether its own depths are absolute or restart at 0 below the
    /// stub. The chain stub is at depth 2 under `t1_b`.
    func testDepthsComeFromParents() throws {
        for offset in [0, 2, 7] {
            var driver = CommentsDriver()
            let stub = try stubs(&driver)[0]
            let trees = [
                CommentTrees.comment("t1_r1", parent: "t1_b", depth: offset), CommentTrees.comment("t1_r2", parent: "t1_r1", depth: offset + 1),
                CommentTrees.more(parent: "t1_r2", depth: offset + 2, count: 6, cursor: "cursor-next"),
                CommentTrees.comment("t1_r3", parent: "t1_b", depth: offset),
                CommentTrees.more(parent: "t1_b", depth: offset, count: 1, cursor: "cursor-rest"),
            ]
            let output = driver.loadMore(stub, post: post) { _ in CommentTrees.reply(trees) }
            let things = try CommentThread(things: output.replyBody)
            things.checkShape(post: post, flat: true, at: "offset \(offset)")
            // A flat list: every comment on its own, stubs where they sit.
            XCTAssertEqual(things.items.map(\.kind), ["t1", "t1", "more", "t1", "more"])
            XCTAssertEqual(things.items.map { $0.data["depth"] as? Int }, [2, 3, 4, 2, 2], "offset \(offset)")
            XCTAssertEqual(things.items.map { $0.data["parent_id"] as? String }, ["t1_b", "t1_r1", "t1_r2", "t1_b", "t1_b"])
            XCTAssertTrue(things.comments.allSatisfy { $0.data["replies"] as? String == "" })
            XCTAssertTrue(things.comments.allSatisfy { $0.data["link_id"] as? String == post })
            XCTAssertTrue(things.comments.allSatisfy { $0.data["subreddit"] as? String == "testsub" })

            // New stubs get fresh keys, with their absolute depths.
            let keys = try things.stubs.map { try XCTUnwrap(driver.key(of: $0.data)) }
            XCTAssertEqual(keys.map(\.cursor), ["cursor-next", "cursor-rest"])
            XCTAssertEqual(keys.map(\.depth), [4, 2])
            XCTAssertEqual(keys.map(\.parent), ["t1_r2", "t1_b"])
            XCTAssertFalse(things.stubs.contains { $0.data["id"] as? String == stub["id"] as? String })
            XCTAssertEqual(driver.store.count(.keys), 5)
        }
    }

    /// The trailing top-level stub: entries with no `parentId` are under the
    /// post, at depth 0, and the reply's new top-level stub is too.
    func testTopLevelStub() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[2]
        XCTAssertEqual(stub["parent_id"] as? String, post)
        let trees = [
            CommentTrees.comment("t1_n1", depth: 0), CommentTrees.comment("t1_n2", parent: "t1_n1", depth: 1),
            CommentTrees.comment("t1_n3", depth: 0), CommentTrees.more(depth: 0, count: 20, cursor: "cursor-top-2"),
        ]
        let output = driver.loadMore(stub, post: post) { _ in CommentTrees.reply(trees) }
        let things = try CommentThread(things: output.replyBody)
        things.checkShape(post: post, flat: true, at: "top-level")
        XCTAssertEqual(things.items.map { $0.data["depth"] as? Int }, [0, 1, 0, 0])
        XCTAssertEqual(things.items.map { $0.data["parent_id"] as? String }, [post, "t1_n1", post, post])
        let next = try XCTUnwrap(things.stubs.first?.data)
        XCTAssertEqual(next["count"] as? Int, 20)
        XCTAssertEqual(driver.key(of: next)?.cursor, "cursor-top-2")
        // And the new stub loads the next page.
        _ = driver.loadMore(next, post: post) { _ in CommentTrees.reply([]) }
        XCTAssertEqual(driver.rounds[0][0].variables["after"] as? String, "cursor-top-2")
    }

    /// An entry whose parent is neither an earlier entry nor the stub's parent can't be placed.
    func testUnknownParentFails() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[0]
        // `t1_a` is in the thread, but it isn't this stub's parent.
        for parent in ["t1_a", "t1_nowhere"] {
            let trees = [CommentTrees.comment("t1_r1", parent: "t1_b", depth: 0), CommentTrees.comment("t1_r2", parent: parent, depth: 0)]
            XCTAssertEqual(driver.loadMore(stub, post: post) { _ in CommentTrees.reply(trees) }.code, "failed", parent)
        }
    }

    /// Comments at depth 10 or more collapse into one deep-thread stub under
    /// their depth-9 ancestor, and a stub at 10 is one too.
    func testDepthLimit() throws {
        // A thread whose stub sits at depth 8, under a depth-7 comment.
        var chain: [[String: Any]] = []
        for depth in 0...7 {
            chain.append(CommentTrees.comment("t1_c\(depth)", parent: depth == 0 ? nil : "t1_c\(depth - 1)", depth: depth))
        }
        chain.append(CommentTrees.more(parent: "t1_c7", depth: 8, count: 5, cursor: "cursor-deep"))
        var driver = CommentsDriver()
        let page = try CommentThread(thread: driver.run(path: "/comments/post1.json", respond: CommentTrees.respond(chain)).replyBody)
        let stub = try XCTUnwrap(page.stubs.first?.data)
        XCTAssertEqual(stub["depth"] as? Int, 8)

        let trees = [
            CommentTrees.comment("t1_r8", parent: "t1_c7", depth: 0), CommentTrees.comment("t1_r9", parent: "t1_r8", depth: 1),
            CommentTrees.comment("t1_r10", parent: "t1_r9", depth: 2), CommentTrees.comment("t1_r11", parent: "t1_r10", depth: 3),
            CommentTrees.comment("t1_r10b", parent: "t1_r9", depth: 2),
            CommentTrees.comment("t1_s8", parent: "t1_c7", depth: 0), CommentTrees.comment("t1_s9", parent: "t1_s8", depth: 1),
            CommentTrees.more(parent: "t1_s9", depth: 2, count: 1, cursor: "commenttree:x,::10:d1:t1_s9"),
            CommentTrees.more(parent: "t1_s8", depth: 1, count: 2, cursor: "cursor-nine"),
        ]
        let keysBefore = driver.store.count(.keys)
        let output = driver.loadMore(stub, post: post) { _ in CommentTrees.reply(trees) }
        let things = try CommentThread(things: output.replyBody)
        things.checkShape(post: post, flat: true, at: "deep load-more")
        XCTAssertEqual(things.items.map { item -> String in
            let id = item.data["id"] as? String ?? "?"
            return id.hasPrefix("hz-") ? "stub" : id
        }, ["r8", "r9", "_", "s8", "s9", "_", "stub"])
        XCTAssertEqual(things.items.map { $0.data["depth"] as? Int }, [8, 9, 10, 8, 9, 10, 9])
        XCTAssertEqual(things.deepStubs.map { $0["parent_id"] as? String }, ["t1_r9", "t1_s9"])
        XCTAssertEqual(driver.store.count(.keys), keysBefore + 1, "only the depth-9 stub gets a key")
    }

    /// Tombstones in a load-more follow the same rule as in a thread.
    func testTombstones() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[1]  // the sibling stub at depth 1 under t1_a
        let trees = [
            CommentTrees.deleted(parent: "t1_a", depth: 0), CommentTrees.comment("t1_kid", parent: "t1_del", depth: 1),
            CommentTrees.deleted(parent: "t1_a", depth: 0),
            CommentTrees.removed("t1_rem", parent: "t1_a", depth: 0),
            CommentTrees.comment("t1_live", parent: "t1_a", depth: 0),
        ]
        let output = driver.loadMore(stub, post: post) { _ in CommentTrees.reply(trees) }
        let things = try CommentThread(things: output.replyBody)
        things.checkShape(post: post, flat: true, at: "tombstones")
        XCTAssertEqual(things.commentIDs, ["del", "kid", "live"])
        XCTAssertEqual(things.byID["del"]?["body"] as? String, "[deleted]")
        XCTAssertEqual(things.byID["del"]?["depth"] as? Int, 1)
        XCTAssertEqual(things.byID["kid"]?["depth"] as? Int, 2)
        XCTAssertEqual(things.byID["del"]?["replies"] as? String, "", "flat even for a kept tombstone")
    }

    /// The reply's own post node names the subreddit; when it has none, the
    /// stub's key remembers the thread's.
    func testSubredditOfTheComments() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[0]
        let trees = [CommentTrees.comment("t1_r1", parent: "t1_b", depth: 0)]
        var output = driver.loadMore(stub, post: post) { _ in
            .json(["data": ["postInfoById": CommentTrees.root(trees, subreddit: ["id": "t5_other", "name": "othersub"])]])
        }
        var comment = try XCTUnwrap(try CommentThread(things: output.replyBody).comments.first?.data)
        XCTAssertEqual(comment["subreddit"] as? String, "othersub")
        XCTAssertEqual(comment["subreddit_id"] as? String, "t5_other")

        output = driver.loadMore(stub, post: post) { _ in
            .json(["data": ["postInfoById": CommentTrees.root(trees, subreddit: nil)]])
        }
        comment = try XCTUnwrap(try CommentThread(things: output.replyBody).comments.first?.data)
        XCTAssertEqual(comment["subreddit"] as? String, "testsub")
        XCTAssertEqual(comment["subreddit_id"] as? String, "t5_sub1")
        XCTAssertNil(comment["link_author"])
        XCTAssertNil(comment["link_title"])
    }

    /// A stub kept in a single-thread read stores its renumbered depth, and
    /// its load-more renders at that depth, so the depth limit falls at
    /// legacy's renumbered 9.
    func testSingleThreadStubLoadsAtItsRenumberedDepth() throws {
        var chain: [[String: Any]] = []
        for depth in 0...9 {
            chain.append(CommentTrees.comment("t1_c\(depth)", parent: depth == 0 ? nil : "t1_c\(depth - 1)", depth: depth))
        }
        chain.append(CommentTrees.more(parent: "t1_c9", depth: 10, count: 2, cursor: "commenttree:x,::10:d1:t1_c9"))
        var driver = CommentsDriver()
        // The focus's own load-more fails, so its stub stays, at renumbered depth 4.
        let read = driver.run(path: "/comments/post1/_/c9.json", query: ["context": "3"]) { step in
            step.variables["after"] == nil ? CommentTrees.respond(chain)(step) : StepReply(status: 503, body: Data())
        }
        let stub = try XCTUnwrap(try CommentThread(thread: read.replyBody).stubs.first?.data)
        XCTAssertEqual(stub["depth"] as? Int, 4)
        XCTAssertEqual(stub["count"] as? Int, 2)

        var replies: [[String: Any]] = [CommentTrees.comment("t1_r4", parent: "t1_c9", depth: 0)]
        for depth in 5...11 {
            replies.append(CommentTrees.comment("t1_r\(depth)", parent: "t1_r\(depth - 1)", depth: depth - 4))
        }
        let output = driver.loadMore(stub, post: post) { step in
            // A plain `morechildren` load-more: no `count`, unlike the focused read's own.
            XCTAssertNil(step.variables["count"])
            XCTAssertNil(step.variables["maxDepth"])
            XCTAssertEqual(step.variables["after"] as? String, "commenttree:x,::10:d1:t1_c9")
            return CommentTrees.reply(replies)
        }
        let things = try CommentThread(things: output.replyBody)
        things.checkShape(post: post, flat: true, at: "single-thread stub")
        XCTAssertEqual(things.commentIDs, ["r4", "r5", "r6", "r7", "r8", "r9"])
        XCTAssertEqual(things.comments.map { $0.data["depth"] as? Int }, [4, 5, 6, 7, 8, 9])
        XCTAssertEqual(things.deepStubs.map { $0["parent_id"] as? String }, ["t1_r9"])
    }

    // MARK: - Failures

    func testFailures() throws {
        let cases: [(StepReply, String)] = [
            (.json(["data": ["postInfoById": NSNull()]]), "not-found"),
            (.json(["data": ["postInfoById": ["commentForest": NSNull()]]]), "failed"),
            (.json(["data": ["postInfoById": ["commentForest": ["trees": NSNull()]]]]), "failed"),
            (.json(["errors": [["message": "Dependency failure"]], "data": ["postInfoById": ["commentForest": NSNull()]]]), "failed"),
            (.json(["errors": [["message": "PersistedQueryNotFound"]]]), "stale-hash"),
            (StepReply(status: 429, body: Data()), "rate-limited"),
            (StepReply(status: 403, body: Data()), "failed"),
            (StepReply(status: 0, body: Data()), "failed"),
            (CommentTrees.reply([["depth": 0, "parentId": "t1_b", "node": ["__typename": "Mystery", "id": "t1_x"], "more": NSNull()]]), "failed"),
        ]
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[0]
        for (reply, code) in cases {
            let output = driver.loadMore(stub, post: post) { _ in reply }
            XCTAssertEqual(output.kind, "decline")
            XCTAssertEqual(output.code, code, "\(reply.status) \(String(decoding: reply.body, as: UTF8.self).prefix(80))")
        }
        XCTAssertTrue((driver.loadMore(stub, post: post) { _ in cases[4].0 }["reason"] as? String)?.contains("PostComments") ?? false)

        // A 401 is retried once with a new token; the key is still there for it.
        let output = driver.loadMore(stub, post: post) { step in
            step.retry ? CommentTrees.reply([CommentTrees.comment("t1_r1", parent: "t1_b", depth: 0)]) : StepReply(status: 401, body: Data())
        }
        XCTAssertEqual(driver.rounds.count, 2)
        XCTAssertEqual(driver.rounds[1].map(\.id), ["1-1"])
        XCTAssertEqual(try CommentThread(things: output.replyBody).commentIDs, ["r1"])
        XCTAssertEqual(driver.loadMore(stub, post: post) { _ in StepReply(status: 401, body: Data()) }.code, "failed")
    }

    /// Comments of a load-more are stored as entities too.
    func testLoadedCommentsAreStored() throws {
        var driver = CommentsDriver()
        let stub = try stubs(&driver)[0]
        _ = driver.loadMore(stub, post: post) { _ in CommentTrees.reply([CommentTrees.comment("t1_r1", parent: "t1_b", depth: 0)]) }
        let stored = try XCTUnwrap(driver.store.fresh(.comments, account: driver.account, key: "t1_r1", now: driver.now) as? [String: Any])
        XCTAssertEqual(stored["parent_id"] as? String, "t1_b")
        XCTAssertEqual(stored["link_id"] as? String, post)
        XCTAssertNil(stored["depth"], "a depth belongs to the reply it was rendered in")
    }
}
