// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays the fixtures `spec/endpoints/comments.md` names through the entry
/// point and compares the reply with the fixture's legacy `expected/` thread,
/// the way the spec's "Test notes" say:
///
/// - comment fields per ID, for the comments both replies hold (Android's page
///   usually holds many more than legacy's);
/// - the post comes from the store, built from the `expected/` file's post
///   (no `replay-android-web` folder fetches it);
/// - siblings of near-equal score may swap; scores are compared loosely.
///
/// Each replay answers a step only with a captured call that sent exactly the
/// step's variables, so the request forms are checked against the captures too.
final class CommentsFixtureTests: XCTestCase {
    private struct Replay {
        var actual: CommentThread
        var expected: CommentThread
        var driver: CommentsDriver
        var shared: Int
    }

    /// Runs `legacyFile`'s request (with `query` in place of its own, when
    /// given) against the fixture and compares every shared comment.
    private func replay(_ fixture: Fixture, _ legacyFile: String, query: [String: String]? = nil,
                        renumbered: Bool = false, respond: ((EmittedStep) throws -> StepReply)? = nil,
                        file: StaticString = #filePath, line: UInt = #line) throws -> Replay {
        let legacy = try CommentFixtures.legacy(fixture, legacyFile)
        let expected = try CommentThread(thread: legacy.expected, file: file, line: line)
        var driver = CommentsDriver()
        let node = CommentFixtures.postNode(from: try XCTUnwrap(expected.post))
        CommentFixtures.seed(node, into: driver)
        let output = try driver.run(path: legacy.path, query: query ?? legacy.query,
                                    respond: respond ?? CommentFixtures.respond(from: fixture, file: file, line: line))
        XCTAssertEqual(output.kind, "reply", "\(fixture.name) \(legacyFile): \(output)", file: file, line: line)
        XCTAssertEqual(output["status"] as? NSNumber, 200, file: file, line: line)
        let actual = try CommentThread(thread: output.replyBody, file: file, line: line)
        let post = try XCTUnwrap(node["id"] as? String)
        XCTAssertEqual(actual.post?["name"] as? String, post, file: file, line: line)
        actual.checkShape(post: post, renumbered: renumbered, at: "\(fixture.name) \(legacyFile)", file: file, line: line)

        var comparison = CommentComparison(compareText: legacy.rawJSON, viewer: driver.username)
        comparison.singleThread = renumbered
        let rendered = actual.byID
        var shared = 0
        for item in expected.comments {
            guard let id = item.data["id"] as? String, let mine = rendered[id] else { continue }
            comparison.compare(mine, item.data, at: "\(fixture.name) \(legacyFile)")
            shared += 1
        }
        for mismatch in comparison.mismatches.prefix(40) { XCTFail(mismatch, file: file, line: line) }
        return Replay(actual: actual, expected: expected, driver: driver, shared: shared)
    }

    /// `query` without `limit`, for captures made with `count` unset.
    private func unlimited(_ fixture: Fixture, _ legacyFile: String) throws -> [String: String] {
        var query = try CommentFixtures.legacy(fixture, legacyFile).query
        query.removeValue(forKey: "limit")
        return query
    }

    private func topLevelIDs(_ thread: CommentThread) -> [String] {
        thread.comments.filter { $0.nesting == 0 }.compactMap { $0.data["id"] as? String }
    }

    // MARK: - Threads

    /// `post-detail-android`: the long thread, `count` unset (call 01), against
    /// legacy's `limit=100` thread. Legacy holds 96 of Android's 268 comments.
    func testPostDetailAndroid() throws {
        let fixture = try Fixture("post-detail-android/replay-android-web")
        let result = try replay(fixture, "comments-0000004.json", query: unlimited(fixture, "comments-0000004.json"))
        // The post is stored, so the one call is `PostComments`, with the capture's variables.
        XCTAssertEqual(result.driver.rounds.map { $0.map(\.operation) }, [["PostComments"]])
        XCTAssertEqual(result.actual.comments.count, 268)
        XCTAssertEqual(result.actual.stubs.count, 2)
        XCTAssertEqual(result.expected.comments.count, 96)
        XCTAssertEqual(result.shared, 96)
        XCTAssertEqual(Array(topLevelIDs(result.actual).prefix(10)), Array(topLevelIDs(result.expected).prefix(10)))
        let order = CommentFixtures.siblingOrderDifferences(result.actual, result.expected)
        XCTAssertLessThanOrEqual(order.differing, 2, "sibling groups in another order, of \(order.groups)")
        // No trailing top-level stub: the page held the whole thread.
        XCTAssertFalse(result.actual.stubs.contains { $0.nesting == 0 })
    }

    /// `android-comments-shape` calls 01 and 02 (no legacy steps): `count`
    /// unset for a `limit` above 200 or none, and `count: 200` for `limit=200`.
    func testCountUnsetAnd200() throws {
        let fixture = try Fixture("android-comments-shape/replay-android-web")
        let partial = try XCTUnwrap(((fixture.calls[0].body as? [String: Any])?["data"] as? [String: Any])?["postInfoById"]
            as? [String: Any])
        let subreddit = try XCTUnwrap(partial["subreddit"] as? [String: Any])
        let node = CommentFixtures.postNode(from: [
            "id": "0000004", "title": "Placeholder title", "created_utc": 1_792_000_000, "author": "user_x",
            "author_fullname": "t2_00000x", "subreddit": subreddit["name"]!, "subreddit_id": subreddit["id"]!,
        ])
        for (query, comments, stubs) in [([:], 268, 2), (["limit": "300"], 268, 2), (["limit": "200"], 200, 5)]
            as [([String: String], Int, Int)] {
            var driver = CommentsDriver()
            CommentFixtures.seed(node, into: driver)
            let output = try driver.run(path: "/comments/0000004.json", query: query,
                                        respond: CommentFixtures.respond(from: fixture))
            let thread = try CommentThread(thread: output.replyBody)
            thread.checkShape(post: "t3_0000004", at: "\(fixture.name) \(query)")
            XCTAssertEqual(thread.comments.count, comments, "\(query)")
            XCTAssertEqual(thread.stubs.count, stubs, "\(query)")
            // Every comment carries the post's subreddit and, with the post at hand, its author.
            XCTAssertTrue(thread.comments.allSatisfy { $0.data["subreddit"] as? String == subreddit["name"] as? String })
            XCTAssertTrue(thread.comments.allSatisfy { $0.data["subreddit_id"] as? String == subreddit["id"] as? String })
            XCTAssertTrue(thread.comments.allSatisfy { $0.data["link_author"] as? String == "user_x" })
            if query["limit"] == "200" {
                // The page didn't hold the thread: it ends with a top-level stub.
                XCTAssertEqual(thread.items.last?.kind, "more")
                XCTAssertEqual(thread.items.last?.nesting, 0)
                XCTAssertEqual(thread.items.last?.data["parent_id"] as? String, "t3_0000004")
            }
        }
    }

    /// `comment-sorts-android`: each legacy sort against the `sortType` the
    /// spec maps it to. The first 10 top-level comments equal legacy's, and
    /// every comment both hold (91 to 99) is in the same depth-first order.
    func testCommentSorts() throws {
        let fixture = try Fixture("comment-sorts-android/replay-android-web")
        let sorts = [("comments-0000004.json", "best", "CONFIDENCE"), ("comments-0000004-2.json", "top", "TOP"),
                     ("comments-0000004-3.json", "new", "NEW"),
                     ("comments-0000004-4.json", "controversial", "CONTROVERSIAL"),
                     ("comments-0000004-5.json", "old", "OLD"), ("comments-0000004-6.json", "qa", "QA")]
        for (file, sort, sortType) in sorts {
            XCTAssertEqual(try CommentFixtures.legacy(fixture, file).query["sort"], sort)
            let result = try replay(fixture, file, query: unlimited(fixture, file))
            XCTAssertEqual(result.driver.rounds.first?.first?.variables["sortType"] as? String, sortType)
            XCTAssertEqual(result.actual.comments.count, 268, sort)
            XCTAssertTrue((91...99).contains(result.shared), "\(sort): \(result.shared) shared")
            XCTAssertEqual(Array(topLevelIDs(result.actual).prefix(10)), Array(topLevelIDs(result.expected).prefix(10)), sort)
            let shared = Set(result.actual.commentIDs).intersection(result.expected.commentIDs)
            XCTAssertEqual(result.actual.commentIDs.filter(shared.contains), result.expected.commentIDs.filter(shared.contains),
                           "\(sort): shared comments in another order")
        }
    }

    /// `count-check-android` call 01: Apollo's own `limit=100` becomes
    /// `count: 100`, a page of 100 comments and 12 stubs, the last a top-level
    /// stub of 122. It shares 72 of legacy's 96 comments.
    func testCount100() throws {
        let fixture = try Fixture("count-check-android/replay-android-web")
        let result = try replay(fixture, "comments-0000004.json")
        XCTAssertEqual(result.driver.rounds.first?.first?.variables["count"] as? Int, 100)
        XCTAssertEqual(result.actual.comments.count, 100)
        XCTAssertEqual(result.actual.stubs.count, 12)
        XCTAssertEqual(result.expected.comments.count, 96)
        XCTAssertEqual(result.shared, 72)
        XCTAssertEqual(Array(topLevelIDs(result.actual).prefix(10)), Array(topLevelIDs(result.expected).prefix(10)))
        let last = try XCTUnwrap(result.actual.items.last)
        XCTAssertEqual(last.kind, "more")
        XCTAssertEqual(last.data["count"] as? Int, 122)
        XCTAssertEqual(last.data["parent_id"] as? String, "t3_0000004")
        XCTAssertEqual(last.data["depth"] as? Int, 0)
    }

    /// `deep-thread-android` call 01: the 2,745-comment thread, `count` unset.
    /// 929 comments (41 of them kept tombstones, each with its ID recovered
    /// from its first child), 13 deep-thread stubs at depth 10, and 99
    /// comments shared with legacy, its 8 visible tombstones among them.
    func testDeepThread() throws {
        let fixture = try Fixture("deep-thread-android/replay-android-web")
        let result = try replay(fixture, "comments-000004.json", query: unlimited(fixture, "comments-000004.json"))
        XCTAssertEqual(result.actual.comments.count, 929)
        XCTAssertEqual(result.actual.stubs.count, 217)
        XCTAssertEqual(result.actual.deepStubs.count, 13)
        XCTAssertEqual(result.actual.comments.map(\.nesting).max(), 9)
        XCTAssertEqual(result.shared, 99)

        // Every `DeletedComment` of the capture is rendered, as a placeholder.
        let deleted = CommentFixtures.trees(fixture.calls[0]).filter {
            ($0["node"] as? [String: Any])?["__typename"] as? String == "DeletedComment"
        }
        XCTAssertEqual(deleted.count, 41)
        let placeholders = result.actual.comments.filter { $0.data["removed_by_category"] is NSNull }
        XCTAssertEqual(placeholders.count, 41)
        for placeholder in placeholders {
            XCTAssertEqual(placeholder.data["author"] as? String, "[deleted]")
            XCTAssertEqual(placeholder.data["body"] as? String, "[deleted]")
            XCTAssertNil(placeholder.data["author_fullname"])
            XCTAssertNotNil(placeholder.data["replies"] as? [String: Any], "a kept tombstone has replies")
        }
        // Legacy's 8 visible tombstones are all among Houston's.
        let legacyTombstones = result.expected.comments.filter {
            $0.data["author"] as? String == "[deleted]" && ["[deleted]", "[removed]"].contains($0.data["body"] as? String ?? "")
        }
        XCTAssertEqual(legacyTombstones.count, 8)
        let rendered = result.actual.byID
        for tombstone in legacyTombstones {
            let mine = try XCTUnwrap(rendered[tombstone.data["id"] as? String ?? ""])
            XCTAssertEqual(mine["body"] as? String, tombstone.data["body"] as? String)
            XCTAssertEqual(mine["author"] as? String, "[deleted]")
        }
        // Legacy's own deep stubs sit under comments Houston also ends at depth 9.
        let deepParents = Set(result.actual.deepStubs.compactMap { $0["parent_id"] as? String })
        for stub in result.expected.deepStubs {
            if let parent = stub["parent_id"] as? String, rendered[String(parent.dropFirst(3))] != nil {
                XCTAssertTrue(deepParents.contains(parent), "legacy's deep stub under \(parent)")
            }
        }
        // On a busy thread a few sibling groups swap as votes move between the calls.
        let order = CommentFixtures.siblingOrderDifferences(result.actual, result.expected)
        XCTAssertLessThanOrEqual(order.differing, 3, "sibling groups in another order, of \(order.groups)")
    }

    /// `edge-android`: the 14 edge posts, each with legacy's thread. 137
    /// comments are shared: 129 live, 6 `DeletedComment` and 2 removed `Comment`.
    func testEdgePosts() throws {
        let fixture = try Fixture("edge-android/replay-android-web")
        XCTAssertEqual(fixture.legacy.count, 14)
        var shared = 0, placeholders = 0, removed = 0, swapped = 0
        for legacy in fixture.legacy {
            let file = String(legacy.expectedFile.dropFirst("expected/".count))
            let result = try replay(fixture, file, query: unlimited(fixture, file))
            XCTAssertEqual(result.driver.rounds.map { $0.map(\.operation) }, [["PostComments"]], file)
            shared += result.shared
            let rendered = result.actual.byID
            for item in result.expected.comments where item.data["author"] as? String == "[deleted]"
                && ["[deleted]", "[removed]"].contains(item.data["body"] as? String ?? "") {
                guard let mine = rendered[item.data["id"] as? String ?? ""] else { continue }
                XCTAssertEqual(mine["body"] as? String, item.data["body"] as? String, file)
                if mine["removed_by_category"] is NSNull { placeholders += 1 } else { removed += 1 }
                if mine["removed_by_category"] as? String != nil {
                    XCTAssertEqual(mine["removed_by_category"] as? String, "moderator", file)
                }
            }
            if result.shared < 20 {
                // A small thread: Houston holds exactly legacy's comments.
                XCTAssertEqual(Set(result.actual.commentIDs), Set(result.expected.commentIDs), file)
            }
            swapped += CommentFixtures.siblingOrderDifferences(result.actual, result.expected).differing
        }
        XCTAssertEqual(shared, 137)
        XCTAssertEqual(placeholders, 6)
        XCTAssertEqual(removed, 2)
        // Sibling swaps on near-equal Best scores: two small threads, and the busy one.
        XCTAssertLessThanOrEqual(swapped, 6)
    }

    // MARK: - Single thread

    /// `focused-followup-android`: a depth-9 reply focused (call 01), then the
    /// load-more on its reply stub (call 04), against legacy's `context=3`
    /// and `context=8` reads. Houston's reply is exactly legacy's tree.
    func testFocusedDepth9() throws {
        let fixture = try Fixture("focused-followup-android/replay-android-web")
        for (file, context, count) in [("comments-0000004-_-0000000000005.json", "3", 5),
                                       ("comments-0000004-_-0000000000005-2.json", "8", 10)] {
            XCTAssertEqual(try CommentFixtures.legacy(fixture, file).query["context"], context)
            let result = try replay(fixture, file, renumbered: true)
            XCTAssertEqual(result.driver.rounds.map { $0.map(\.operation) }, [["PostComments"], ["PostComments"]])
            let focused = try XCTUnwrap(result.driver.rounds[0].first?.variables)
            XCTAssertTrue(PostComparison.same(focused, fixture.calls[0].variables), "\(focused)")
            let loadMore = try XCTUnwrap(result.driver.rounds[1].first?.variables)
            XCTAssertTrue(PostComparison.same(loadMore, fixture.calls[3].variables), "\(loadMore)")

            // The same comments, in the same places, and nothing else.
            XCTAssertEqual(result.actual.items.map(\.kind), Array(repeating: "t1", count: count), file)
            XCTAssertEqual(result.actual.commentIDs, result.expected.commentIDs, file)
            XCTAssertEqual(result.shared, count)
            XCTAssertEqual(result.actual.comments.map(\.nesting), Array(0..<count), file)
            XCTAssertEqual(result.actual.comments.map { $0.data["parent_id"] as? String },
                           result.expected.comments.map { $0.data["parent_id"] as? String }, file)
            // The top ancestor shown keeps its real parent, which isn't shown.
            let top = try XCTUnwrap(result.actual.comments.first?.data["parent_id"] as? String)
            XCTAssertTrue(top.hasPrefix("t1_"))
            XCTAssertFalse(result.actual.commentIDs.contains(String(top.dropFirst(3))))
        }
    }

    /// `count-check-android` calls 03 and 04: a depth-2 reply focused, then
    /// the load-more on its stub of 2. Legacy's read of the same comment is
    /// in another import (`focused-diag-maxdepth`), so the trees are paired
    /// by position and creation time.
    func testFocusedDepth2() throws {
        let fixture = try Fixture("count-check-android/replay-android-web")
        var driver = CommentsDriver()
        let legacyPost = try XCTUnwrap(try CommentThread(thread: try CommentFixtures.legacy(fixture, "comments-0000004.json").expected).post)
        CommentFixtures.seed(CommentFixtures.postNode(from: legacyPost), into: driver)
        let output = try driver.run(path: "/comments/0000004/_/00000000000aq.json",
                                    query: ["api_type": "json", "limit": "100", "raw_json": "1", "sort": "best", "context": "3"],
                                    respond: CommentFixtures.respond(from: fixture))
        XCTAssertEqual(driver.rounds.count, 2)
        XCTAssertTrue(PostComparison.same(driver.rounds[0][0].variables, fixture.calls[2].variables))
        XCTAssertTrue(PostComparison.same(driver.rounds[1][0].variables, fixture.calls[3].variables))
        let actual = try CommentThread(thread: output.replyBody)
        actual.checkShape(post: "t3_0000004", renumbered: true, at: fixture.name)

        let other = try Fixture("focused-diag-maxdepth/replay-android-web")
        let expected = try CommentThread(thread: try CommentFixtures.legacy(other, "comments-0000004-_-0000000000005.json").expected)
        XCTAssertEqual(actual.items.map(\.kind), expected.items.map(\.kind))
        XCTAssertEqual(actual.comments.map(\.nesting), [0, 1, 2, 3, 4])
        XCTAssertEqual(actual.comments.map { ($0.data["created_utc"] as? NSNumber)?.doubleValue },
                       expected.comments.map { ($0.data["created_utc"] as? NSNumber)?.doubleValue })
        // Fewer than three ancestors: the root stays at depth 0, under the post.
        XCTAssertEqual(actual.comments.first?.data["parent_id"] as? String, "t3_0000004")
        XCTAssertEqual(actual.comments[2].data["id"] as? String, "00000000000aq")
    }

    /// `focused-diag-maxdepth` call 01: the working focused form against
    /// legacy's `context=3`. The folder has no load-more for the focus's
    /// reply stub, so that step fails here and the stub stays: Houston shows
    /// the two ancestors and the focus as legacy does, and a stub of 2 where
    /// legacy shows the two replies.
    func testFocusedWithFailedLoadMoreKeepsTheStub() throws {
        let fixture = try Fixture("focused-diag-maxdepth/replay-android-web")
        var failed = 0
        let result = try replay(fixture, "comments-0000004-_-0000000000005.json", renumbered: true) { step in
            if step.variables["after"] != nil {
                failed += 1
                return StepReply(status: 503, body: Data())
            }
            return try CommentFixtures.respond(from: fixture)(step)
        }
        XCTAssertEqual(failed, 1)
        XCTAssertEqual(result.driver.rounds.count, 2)
        XCTAssertEqual(result.actual.items.map(\.kind), ["t1", "t1", "t1", "more"])
        XCTAssertEqual(result.shared, 3)
        XCTAssertEqual(result.actual.commentIDs, Array(result.expected.commentIDs.prefix(3)))
        let stub = try XCTUnwrap(result.actual.stubs.first)
        XCTAssertEqual(stub.data["count"] as? Int, 2)
        XCTAssertEqual(stub.data["parent_id"] as? String, "t1_0000000000005")
        XCTAssertEqual(stub.nesting, 3)
        // Its key loads the replies later, at the renumbered depth.
        let key = try XCTUnwrap(result.driver.key(of: stub.data))
        XCTAssertEqual(key.cursor, result.driver.rounds[1][0].variables["after"] as? String)
        XCTAssertEqual(key.depth, 3)
        XCTAssertEqual(key.parent, "t1_0000000000005")
    }

    /// `count-check-android` call 05: a top-level comment focused, against
    /// legacy's `context=3`. The load-more of its `::1:d1:` stub wasn't
    /// replayed, so it's answered here with a reply made from the focus's own
    /// node: the comment at depth 0 and its reply at depth 1, as legacy.
    func testFocusedTopLevel() throws {
        let fixture = try Fixture("count-check-android/replay-android-web")
        let focusNode = try XCTUnwrap(CommentFixtures.trees(fixture.calls[4]).first?["node"] as? [String: Any])
        var replyNode = focusNode
        replyNode["id"] = "t1_zzzzzzzzzzzzz"
        let result = try replay(fixture, "comments-0000004-_-0000000000007.json", renumbered: true) { step in
            guard let after = step.variables["after"] as? String else { return try CommentFixtures.respond(from: fixture)(step) }
            XCTAssertTrue(after.hasSuffix("::1:d1:t1_0000000000007"), after)
            XCTAssertEqual(step.variables["count"] as? Int, 200)
            XCTAssertEqual(step.variables["maxDepth"] as? Int, 10)
            return .json(["data": ["postInfoById": ["commentForest": ["trees": [
                ["depth": 0, "parentId": "t1_0000000000007", "childCount": 0, "more": NSNull(), "node": replyNode],
            ]]]]])
        }
        XCTAssertTrue(PostComparison.same(result.driver.rounds[0][0].variables, fixture.calls[4].variables))
        XCTAssertEqual(result.actual.items.map(\.kind), result.expected.items.map(\.kind))
        XCTAssertEqual(result.actual.comments.map(\.nesting), [0, 1])
        XCTAssertEqual(result.shared, 1)
        XCTAssertEqual(result.actual.commentIDs, ["0000000000007", "zzzzzzzzzzzzz"])
        XCTAssertEqual(result.actual.comments[0].data["parent_id"] as? String, "t3_0000004")
        XCTAssertEqual(result.actual.comments[1].data["parent_id"] as? String, "t1_0000000000007")
    }

    /// The reply-less deleted top-level comment, focused: `tombstone-flag-android`
    /// call 02 (the exact request Houston sends) and `count-check-android` call
    /// 06 (the same with `includeCommentTombstone`, which changed nothing).
    /// It comes back first, without `id`, and is matched by position. Houston
    /// renders the placeholder where legacy returns an empty listing
    /// (`edge-deleted-comment/replay-desktop-web/expected/`): a deliberate
    /// departure (`spec/README.md` "A focused tombstone is kept").
    func testDeletedFocusRendersThePlaceholder() throws {
        for (name, index, post, comment) in [("tombstone-flag-android/replay-android-web", 1, "0000090", "0000000000091"),
                                             ("count-check-android/replay-android-web", 5, "00000b8", "00000000000b9")] {
            let fixture = try Fixture(name)
            let call = fixture.calls[index]
            XCTAssertEqual((call.variables["focusedCommentContext"] as? [String: Any])?["commentId"] as? String, "t1_" + comment)
            var driver = CommentsDriver()
            CommentFixtures.seed(CommentFixtures.postNode(from: [
                "id": post, "title": "t", "created_utc": 1_795_000_000, "author": "houston_test_user",
                "author_fullname": "t2_000001", "subreddit": "houston_test_alt", "subreddit_id": "t5_000002",
            ]), into: driver)
            let output = driver.run(path: "/comments/\(post)/_/\(comment).json", query: ["context": "3", "raw_json": "1"]) { step in
                var sent = step.variables
                // The one difference between Houston's request and call 06's.
                if call.variables["includeCommentTombstone"] != nil { sent["includeCommentTombstone"] = true }
                XCTAssertTrue(PostComparison.same(sent, call.variables), "\(name): \(step.variables)")
                return CommentFixtures.reply(call)
            }
            XCTAssertEqual(output.kind, "reply", "\(name): \(output)")
            XCTAssertEqual(driver.rounds.count, 1, "a focus with no reply stub needs no load-more")
            let thread = try CommentThread(thread: output.replyBody)
            thread.checkShape(post: "t3_" + post, at: name)
            XCTAssertEqual(thread.items.count, 1, name)
            let placeholder = try XCTUnwrap(thread.comments.first?.data)
            XCTAssertEqual(placeholder["id"] as? String, comment)
            XCTAssertEqual(placeholder["name"] as? String, "t1_" + comment)
            XCTAssertEqual(placeholder["author"] as? String, "[deleted]")
            XCTAssertEqual(placeholder["body"] as? String, "[deleted]")
            XCTAssertNil(placeholder["author_fullname"])
            XCTAssertEqual(placeholder["parent_id"] as? String, "t3_" + post)
            XCTAssertEqual(placeholder["replies"] as? String, "")
            XCTAssertTrue(placeholder["removed_by_category"] is NSNull)
            XCTAssertTrue(placeholder["collapsed_reason_code"] is NSNull, "isInitiallyCollapsed is false here")
            XCTAssertEqual(placeholder["score"] as? Int, 0)
            XCTAssertEqual((placeholder["created_utc"] as? NSNumber)?.doubleValue,
                           Timestamp.legacySeconds("2026-11-24T15:35:30.476000+0000"))
        }
        // Legacy's reply for the same comment holds no comment.
        let legacy = try Fixture("edge-deleted-comment/replay-desktop-web")
        let expected = try CommentThread(thread: try CommentFixtures.legacy(legacy, "comments-0000004-_-0000000000006.json").expected)
        XCTAssertTrue(expected.items.isEmpty)
    }

    /// A focused reply-less *removed* comment isn't captured on Android: the
    /// deleted focus's reply doesn't hold it, nor does the plain thread
    /// (`edge-android` call 14, the same post). With no entry to match, the
    /// read declines `not-found` and `.json` answers with legacy's empty
    /// listing (`edge-removed-comment/replay-desktop-web/expected/`).
    func testRemovedFocusDeclinesNotFound() throws {
        let fixture = try Fixture("edge-android/replay-android-web")
        let call = fixture.calls[13]
        XCTAssertEqual(call.variables["id"] as? String, "t3_00002vv")
        XCTAssertEqual(CommentFixtures.trees(call).count, 5)
        var driver = CommentsDriver()
        let legacyPost = try XCTUnwrap(try CommentThread(thread: try CommentFixtures.legacy(fixture, "comments-00002vv.json").expected).post)
        CommentFixtures.seed(CommentFixtures.postNode(from: legacyPost), into: driver)
        let output = driver.run(path: "/comments/00002vv/_/0000000000rem.json", query: ["context": "3"]) { _ in
            CommentFixtures.reply(call)
        }
        XCTAssertEqual(output.kind, "decline")
        XCTAssertEqual(output.code, "not-found")

        let legacy = try Fixture("edge-removed-comment/replay-desktop-web")
        let expected = try CommentThread(thread: try CommentFixtures.legacy(legacy, "comments-0000004-_-0000000000006.json").expected)
        XCTAssertTrue(expected.items.isEmpty)
    }

    /// `focused-android` (six calls) and `focused-diag-count`: the focused
    /// forms that fail with `DEPENDENCY_FAILURE` (no `count`, or `count`
    /// without `maxDepth`). Houston never sends them; a reply like theirs to
    /// its own focused call declines `failed`, whatever `data` holds.
    func testFailingFocusedRepliesDecline() throws {
        var checked = 0
        for name in ["focused-android/replay-android-web", "focused-diag-count/replay-android-web"] {
            let fixture = try Fixture(name)
            for call in fixture.calls {
                XCTAssertNil(call.variables["maxDepth"], name)
                let comment = try XCTUnwrap((call.variables["focusedCommentContext"] as? [String: Any])?["commentId"] as? String)
                var driver = CommentsDriver()
                let output = driver.run(path: "/comments/0000004/_/\(comment.dropFirst(3)).json", query: ["context": "3"]) { step in
                    if step.operation == "PostInfoById" { return .json(["data": ["postInfoById": NSNull()]]) }
                    // Houston's own focused call always has both.
                    XCTAssertEqual(step.variables["count"] as? Int, 200)
                    XCTAssertEqual(step.variables["maxDepth"] as? Int, 10)
                    return CommentFixtures.reply(call)
                }
                XCTAssertEqual(output.code, "failed", name)
                XCTAssertTrue((output["reason"] as? String)?.contains("Dependency failure") ?? false, "\(output)")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 7)
    }

    /// `tombstone-flag-android` call 01: the depth-2 focus read with
    /// `includeCommentTombstone`, which only adds `tombstone: null` to every
    /// comment. Its entries render the same as without the flag.
    func testTombstoneFlagChangesNothing() throws {
        let fixture = try Fixture("tombstone-flag-android/replay-android-web")
        let call = fixture.calls[0]
        var driver = CommentsDriver()
        CommentFixtures.seed(CommentFixtures.postNode(from: [
            "id": "0000004", "title": "t", "created_utc": 1_792_000_000, "author": "user_x", "author_fullname": "t2_00000x",
            "subreddit": "ApolloReborn", "subreddit_id": "t5_000001",
        ]), into: driver)
        let output = driver.run(path: "/comments/0000004/_/0000000000005.json", query: ["context": "3"]) { step in
            step.variables["after"] == nil ? CommentFixtures.reply(call) : StepReply(status: 500, body: Data())
        }
        let thread = try CommentThread(thread: output.replyBody)
        thread.checkShape(post: "t3_0000004", renumbered: true, at: fixture.name)
        XCTAssertEqual(thread.items.map(\.kind), ["t1", "t1", "t1", "more"])
        XCTAssertEqual(thread.comments.map(\.nesting), [0, 1, 2])
        XCTAssertEqual(thread.comments.last?.data["id"] as? String, "0000000000005")
        XCTAssertEqual(thread.stubs.first?.data["count"] as? Int, 2)
    }

    /// `focused-count-android`: the depth-9 focus at `count` 1 and 5, which
    /// Android ignores (17 entries either way). Houston always sends 200; a
    /// short reply like these still crops to the focus's chain.
    func testFocusedShortReply() throws {
        let fixture = try Fixture("focused-count-android/replay-android-web")
        XCTAssertEqual(fixture.calls.map { CommentFixtures.trees($0).count }, [17, 17])
        for (context, ancestors) in [("3", 3), ("8", 8), ("0", 0)] {
            var driver = CommentsDriver()
            CommentFixtures.seed(CommentFixtures.postNode(from: [
                "id": "0000004", "title": "t", "created_utc": 1_792_000_000, "author": "user_x", "author_fullname": "t2_00000x",
                "subreddit": "ApolloReborn", "subreddit_id": "t5_000001",
            ]), into: driver)
            let output = driver.run(path: "/comments/0000004/_/0000000000005.json", query: ["context": context]) { step in
                step.variables["after"] == nil ? CommentFixtures.reply(fixture.calls[0]) : StepReply(status: 0, body: Data())
            }
            let thread = try CommentThread(thread: output.replyBody)
            thread.checkShape(post: "t3_0000004", renumbered: true, at: "\(fixture.name) context=\(context)")
            XCTAssertEqual(thread.comments.count, ancestors + 1, context)
            XCTAssertEqual(thread.comments.last?.data["id"] as? String, "0000000000005", context)
            XCTAssertEqual(thread.comments.last?.nesting, ancestors, context)
            // The focus is at absolute depth 9; its reply stub renders one below the renumbered focus.
            XCTAssertEqual(thread.stubs.count, 1, context)
            XCTAssertEqual(thread.stubs.first?.nesting, ancestors + 1, context)
            XCTAssertEqual(thread.stubs.first?.data["count"] as? Int, 1, context)
        }
    }

    // MARK: - Every Android capture

    /// Every `replay-android-web` first page (thread or focused, whatever its
    /// `count`, `maxDepth` or `truncate`): the depth derived from the parent
    /// chain equals the reply's own `depth` for every entry, and every
    /// `DeletedComment` recovers its ID from its first child, except the two
    /// reply-less focused ones, which have none.
    func testFirstPageDepthsAgreeAndTombstoneIDsRecover() throws {
        var pages = 0, entries = 0, deleted = 0, unrecovered = 0, deepStubs = 0
        for name in Fixture.folders(prefix: "") where name.hasSuffix("/replay-android-web") {
            let fixture = try Fixture(name)
            for call in fixture.calls where call.operation == "PostComments" && call.variables["after"] == nil {
                let trees = CommentFixtures.trees(call)
                guard !trees.isEmpty else { continue }
                pages += 1
                var parsed = try CommentForest.parse(trees)
                try CommentForest.resolveDepths(&parsed, post: try XCTUnwrap(call.variables["id"] as? String))
                XCTAssertEqual(parsed.count, trees.count)
                entries += parsed.count
                XCTAssertEqual(parsed.map(\.depth), parsed.map(\.replyDepth), "\(name): derived depths differ from the reply's")
                for (index, entry) in parsed.enumerated()
                where JSON.string(entry.payload["__typename"]) == "DeletedComment" {
                    deleted += 1
                    if entry.id == nil {
                        unrecovered += 1
                        XCTAssertEqual(index, 0, "\(name): only a focused reply-less tombstone has no ID")
                        XCTAssertNotNil(call.variables["focusedCommentContext"], name)
                    } else {
                        // The recovered ID is the next entry's parent, and nobody else's own ID.
                        XCTAssertEqual(parsed[index + 1].parentID, entry.id, name)
                        XCTAssertEqual(parsed.filter { $0.id == entry.id }.count, 1, name)
                    }
                }
                let pruned = CommentForest.pruned(parsed)
                XCTAssertFalse(pruned.contains { ($0.kind == .comment || $0.kind == .tombstone) && $0.depth >= 10 }, name)
                XCTAssertFalse(pruned.contains { $0.kind == .more && $0.depth >= 10 }, name)
                deepStubs += pruned.filter { $0.kind == .deep }.count
            }
        }
        XCTAssertGreaterThan(pages, 30)
        XCTAssertGreaterThan(entries, 9_000)
        XCTAssertEqual(deleted, 218)
        XCTAssertEqual(unrecovered, 2)
        XCTAssertGreaterThan(deepStubs, 50)
    }

    // MARK: - Inline media

    /// `spec/things.md` "Inline media in comments", "Tests": every captured
    /// pair, which is a comment's `richtextMedia` entry in a GraphQL reply
    /// and legacy's `media_metadata` entry for the same comment in one of the
    /// folder's `expected/` threads. The comment is rendered on its own from
    /// every reply that holds it (Android's `PostComments` or the iOS app's
    /// `PostInfoByIdComments`, whichever page or focused read it is), so
    /// this reaches pairs the thread replays above don't.
    ///
    /// Compared with legacy: `e`, `m`, `status`, `s.x` and `s.y`. `s.gif` (a
    /// GIF) or `s.u` (a still image) must be the entry's `url`. Not compared:
    /// legacy's URLs (signed, and for other renditions), `p`, `t`, `ext` and
    /// `s.mp4`. The spec counts 16 pairs with a still image and 6 with a
    /// Giphy GIF, 3 from each operation; no fixture has an uploaded GIF.
    func testInlineMediaPairs() throws {
        /// The folders (one entry per pair) by what the pair holds.
        var stills: [String] = [], uploadedGIFs: [String] = [], giphy: [String: [String]] = [:]
        for name in Fixture.folders(prefix: "") {
            let fixture = try Fixture(name)
            let threads = try fixture.legacy.filter { $0.path.hasPrefix("/comments/") }.map {
                (file: $0.expectedFile, comments: try CommentThread(thread: $0.expected).byID)
            }
            guard !threads.isEmpty else { continue }
            var seen = Set<String>()
            for call in fixture.calls {
                for tree in CommentFixtures.trees(call) {
                    guard let node = tree["node"] as? [String: Any], node["__typename"] as? String == "Comment",
                          let fullname = node["id"] as? String,
                          let assets = (node["content"] as? [String: Any])?["richtextMedia"] as? [[String: Any]],
                          !assets.isEmpty else { continue }
                    let legacy = threads.filter { $0.comments[String(fullname.dropFirst(3))] != nil }
                    guard !legacy.isEmpty else { continue }

                    // The node alone, as `/api/morechildren` would send it.
                    let renderer = CommentRenderer(store: Store(), account: "t2_account", now: 1_800_000_000,
                                                   post: CommentRenderer.PostContext(fullname: "t3_post1"),
                                                   sort: "CONFIDENCE")
                    let entry = CommentForest.Entry(kind: .comment, payload: node, id: fullname, parentID: nil, replyDepth: 0)
                    let rendered = try XCTUnwrap(try renderer.flat([entry]).first?["data"] as? [String: Any])
                    let ours = try XCTUnwrap(rendered["media_metadata"] as? [String: [String: Any]], "\(name) \(fullname)")
                    XCTAssertEqual(Set(ours.keys), Set(assets.compactMap { $0["id"] as? String }), "\(name) \(fullname)")

                    for asset in assets {
                        let mediaID = try XCTUnwrap(asset["id"] as? String)
                        let at = "\(name) \(call.operation) \(fullname) media_metadata.\(mediaID)"
                        let mine = try XCTUnwrap(ours[mediaID], at)
                        let source = try XCTUnwrap(mine["s"] as? [String: Any], at)
                        let isGIF = mine["e"] as? String == "AnimatedImage"
                        let url = try XCTUnwrap(asset["url"] as? String, at)

                        // The entry against its own asset: the URL, and
                        // nothing of legacy's that GraphQL has no source for.
                        XCTAssertEqual(mine["id"] as? String, mediaID, at)
                        XCTAssertEqual(source[isGIF ? "gif" : "u"] as? String, url, at)
                        var keys: Set<String> = ["x", "y", isGIF ? "gif" : "u"]
                        if let mp4 = asset["mp4Url"] as? String {
                            XCTAssertTrue(isGIF, "\(at): an mp4Url on a still image")
                            XCTAssertEqual(source["mp4"] as? String, mp4, at)
                            keys.insert("mp4")
                        }
                        XCTAssertEqual(Set(source.keys), keys, at)
                        XCTAssertNil(mine["t"], at)
                        XCTAssertNil(mine["ext"], at)

                        // The entry against legacy's, in every thread that holds the comment.
                        for thread in legacy {
                            let theirs = (thread.comments[String(fullname.dropFirst(3))]?["media_metadata"]
                                as? [String: [String: Any]])?[mediaID]
                            guard let theirs = theirs else {
                                XCTFail("\(at): rendered, \(thread.file) has none")
                                continue
                            }
                            let legacySource = theirs["s"] as? [String: Any] ?? [:]
                            for field in ["e", "m", "status"] {
                                XCTAssertTrue(PostComparison.same(mine[field], theirs[field]),
                                              "\(at) \(field): \(mine[field] ?? "<absent>") vs \(thread.file) \(theirs[field] ?? "<absent>")")
                            }
                            for field in ["x", "y"] {
                                XCTAssertTrue(PostComparison.same(source[field], legacySource[field]),
                                              "\(at) s.\(field): \(source[field] ?? "<absent>") vs \(thread.file) \(legacySource[field] ?? "<absent>")")
                            }
                        }

                        // One pair per comment and entry in a folder, however
                        // many replies and threads hold it.
                        guard seen.insert("\(fullname) \(mediaID)").inserted else { continue }
                        if !isGIF {
                            stills.append(name)
                        } else if mediaID.hasPrefix("giphy|") {
                            giphy[call.operation, default: []].append(name)
                            // Android reports a GIF as an `ImageAsset` without
                            // an `mp4Url`; only the iOS operation has one.
                            XCTAssertEqual(asset["__typename"] as? String,
                                           call.operation == "PostComments" ? "ImageAsset" : "AnimatedImageAsset", at)
                            XCTAssertEqual(source["mp4"] != nil, call.operation != "PostComments", at)
                        } else {
                            uploadedGIFs.append(name)
                        }
                    }
                }
            }
        }

        // The spec's counts, so that a walk that pairs nothing can't pass.
        func scenario(_ folder: String) -> String { String(folder.prefix { $0 != "/" }) }
        XCTAssertEqual(stills.count, 16, "\(stills)")
        XCTAssertEqual(Set(stills.map(scenario)), ["comment-sorts-android", "count-check-android", "focused-followup-android",
                                                   "post-detail-android", "edge-crosspost", "post-detail"])
        XCTAssertEqual(Set(giphy.keys), ["PostComments", "PostInfoByIdComments"])
        XCTAssertEqual(giphy["PostComments"]?.map(scenario).sorted(),
                       ["comment-sorts-android", "count-check-android", "post-detail-android"])
        XCTAssertEqual(giphy["PostInfoByIdComments"]?.map(scenario).sorted(), ["edge-crosspost", "post-detail", "post-detail"])
        XCTAssertEqual(uploadedGIFs, [], "an uploaded GIF is captured now: the spec says none is")
    }

    // MARK: - The iOS reference

    /// `post-detail/*` and `edge-*/*`: the earlier captures of the iOS
    /// operation, which Houston doesn't send but whose `trees` have the same
    /// shape. Each folder's full first page stands in for the `PostComments`
    /// reply, and its own `PostInfoById` answers the post call, so these
    /// replays cover the post half too, and the iOS node forms
    /// (`displayName`, a `DeletedComment` with `id` and no `createdAt`).
    func testIOSReferenceThreads() throws {
        var folders = 0, shared = 0, tombstones = 0
        for name in Fixture.folders(prefix: "edge-") + Fixture.folders(prefix: "post-detail") where !name.contains("android") {
            let fixture = try Fixture(name)
            for legacy in fixture.legacy where legacy.path.hasPrefix("/comments/") && !legacy.path.contains("/_/") {
                let post = "t3_" + legacy.path.dropFirst("/comments/".count).dropLast(".json".count)
                guard let page = fixture.calls.first(where: {
                    $0.operation == "PostInfoByIdComments" && $0.variables["id"] as? String == post
                        && $0.variables["truncate"] == nil && $0.variables["after"] == nil
                        && $0.variables["focusedCommentContext"] == nil
                }), let postCall = fixture.calls.first(where: {
                    $0.operation == "PostInfoById" && $0.variables["id"] as? String == post
                }) else { continue }
                folders += 1

                var driver = CommentsDriver()
                let output = driver.run(path: legacy.path, query: legacy.query) { step in
                    CommentFixtures.reply(step.operation == "PostInfoById" ? postCall : page)
                }
                XCTAssertEqual(output.kind, "reply", "\(name): \(output)")
                XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostInfoById", "PostComments"]], name)
                let actual = try CommentThread(thread: output.replyBody)
                let expected = try CommentThread(thread: legacy.expected)
                actual.checkShape(post: post, at: name)

                // The post half, rendered from the folder's own PostInfoById.
                var posts = PostComparison(compareText: legacy.rawJSON, viewer: driver.username)
                posts.compare(try XCTUnwrap(actual.post), try XCTUnwrap(expected.post), at: name)
                for mismatch in posts.mismatches { XCTFail(mismatch) }

                var comparison = CommentComparison(compareText: legacy.rawJSON, viewer: driver.username, android: false)
                let rendered = actual.byID
                for item in expected.comments {
                    guard let id = item.data["id"] as? String, let mine = rendered[id] else { continue }
                    // An iOS `DeletedComment` has no `createdAt`: Houston sends the post's.
                    var theirs = item.data
                    if mine["removed_by_category"] is NSNull { theirs["created_utc"] = mine["created_utc"] }
                    comparison.compare(mine, theirs, at: name)
                }
                shared += comparison.compared
                tombstones += comparison.tombstones
                for mismatch in comparison.mismatches.prefix(20) { XCTFail(mismatch) }

                if name == "edge-video/ios-2026.46.0-2026-11-24" {
                    // Its four `DeletedComment`s have replies: kept, with the
                    // post's creation time (they have none of their own).
                    let placeholders = actual.comments.filter { $0.data["removed_by_category"] is NSNull }
                    XCTAssertEqual(placeholders.count, 4)
                    for placeholder in placeholders {
                        XCTAssertEqual(placeholder.data["body"] as? String, "[deleted]")
                        XCTAssertEqual(placeholder.data["collapsed_reason_code"] as? String, "DELETED")
                        XCTAssertTrue(PostComparison.same(placeholder.data["created_utc"], actual.post?["created_utc"]))
                    }
                }
            }
        }
        XCTAssertEqual(folders, 29)
        XCTAssertEqual(shared, 370)
        XCTAssertEqual(tombstones, 2, "the kept tombstones legacy and Houston both show in edge-video")
    }

    /// `edge-deleted-comment/replay-desktop-web`: the same deleted comment
    /// focused with the iOS operation, which does send the tombstone's `id`.
    /// With the folder's own `PostInfoById`, Houston renders the placeholder
    /// (with the post's creation time: iOS has none for it) where legacy's
    /// `expected/` listing is empty.
    func testDeletedFocusFromTheIOSReference() throws {
        let fixture = try Fixture("edge-deleted-comment/replay-desktop-web")
        let legacy = try CommentFixtures.legacy(fixture, "comments-0000004-_-0000000000006.json")
        let postCall = try XCTUnwrap(fixture.calls.first { $0.operation == "PostInfoById" })
        let focused = try XCTUnwrap(fixture.calls.first { $0.operation == "PostInfoByIdComments" })
        var driver = CommentsDriver()
        let output = driver.run(path: legacy.path, query: legacy.query) { step in
            CommentFixtures.reply(step.operation == "PostInfoById" ? postCall : focused)
        }
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostInfoById", "PostComments"]])
        let actual = try CommentThread(thread: output.replyBody)
        let expected = try CommentThread(thread: legacy.expected)
        actual.checkShape(post: "t3_0000004", at: fixture.name)
        XCTAssertTrue(expected.items.isEmpty, "legacy shows nothing for a deleted focus")
        XCTAssertEqual(actual.commentIDs, ["0000000000006"])
        let placeholder = try XCTUnwrap(actual.comments.first?.data)
        XCTAssertEqual(placeholder["author"] as? String, "[deleted]")
        XCTAssertEqual(placeholder["body"] as? String, "[deleted]")
        XCTAssertEqual(placeholder["replies"] as? String, "")
        XCTAssertTrue(PostComparison.same(placeholder["created_utc"], actual.post?["created_utc"]))
        // The post half is the folder's own post.
        var posts = PostComparison(compareText: legacy.rawJSON, viewer: driver.username)
        posts.compare(try XCTUnwrap(actual.post), try XCTUnwrap(expected.post), at: fixture.name)
        for mismatch in posts.mismatches { XCTFail(mismatch) }
    }

    /// `focused-count-ios`: the iOS focused lookup (the inbox's, not this
    /// endpoint's) numbers depths from the focus (-2, -1, 0, 1) and returns
    /// only two ancestors, the top one under a comment that isn't in the
    /// reply. Android's focused reply always starts its chain at depth 0, so
    /// a reply of this form isn't one Houston can place: it declines `failed`
    /// rather than rendering a chain with a missing parent.
    func testIOSFocusedLookupFormDeclines() throws {
        let fixture = try Fixture("focused-count-ios/replay-desktop-web")
        for call in fixture.calls {
            XCTAssertEqual(CommentFixtures.trees(call).map { $0["depth"] as? Int }, [-2, -1, 0, 1, -1])
            var driver = CommentsDriver()
            CommentFixtures.seed(CommentTrees.postNode("t3_0000005"), into: driver)
            let output = driver.run(path: "/comments/0000005/_/0000000000004.json", query: ["context": "3"]) { _ in
                CommentFixtures.reply(call)
            }
            XCTAssertEqual(output.kind, "decline")
            XCTAssertEqual(output.code, "failed")
        }
    }
}
