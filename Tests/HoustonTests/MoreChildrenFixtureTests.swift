// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays the fixtures `spec/endpoints/morechildren.md` names: a thread read
/// renders the stub, and `/api/morechildren` for that stub sends the captured
/// load-more and renders its reply.
///
/// Legacy's stubs and GraphQL's aren't the same stubs, so the replies cover
/// different comments (the spec's "Test notes"): the depth and parent rules
/// are checked on the GraphQL side, and fields are compared per comment ID
/// with whichever legacy reply of the folder holds the comment (the thread or
/// a `morechildren`), whose depths are all absolute.
final class MoreChildrenFixtureTests: XCTestCase {
    /// Every comment of the folder's legacy replies, by ID.
    private func legacyComments(_ fixture: Fixture) throws -> [String: [String: Any]] {
        var comments: [String: [String: Any]] = [:]
        for legacy in fixture.legacy {
            let thread: CommentThread
            if legacy.path == "/api/morechildren.json" {
                thread = try CommentThread(things: legacy.expected)
            } else if legacy.path.hasPrefix("/comments/"), !legacy.path.contains("/_/") {
                thread = try CommentThread(thread: legacy.expected)
            } else {
                continue
            }
            for (id, data) in thread.byID where comments[id] == nil { comments[id] = data }
        }
        return comments
    }

    /// Reads the thread at `page` (a captured first page) and returns the
    /// driver and the rendered thread. The post is seeded from the folder's
    /// legacy thread when it has one.
    private func thread(_ fixture: Fixture, page: Fixture.Call, post: String, query: [String: String] = [:]) throws
        -> (CommentsDriver, CommentThread) {
        var driver = CommentsDriver()
        var legacyPost: [String: Any] = ["id": String(post.dropFirst(3)), "title": "t", "created_utc": 1_792_000_000,
                                         "author": "user_x", "author_fullname": "t2_00000x",
                                         "subreddit": "placeholder", "subreddit_id": "t5_00000p"]
        if let legacy = fixture.legacy.first(where: { $0.path == "/comments/\(post.dropFirst(3)).json" }),
           let captured = try CommentThread(thread: legacy.expected).post {
            legacyPost = captured
        }
        CommentFixtures.seed(CommentFixtures.postNode(from: legacyPost), into: driver)
        let output = driver.run(path: "/comments/\(post.dropFirst(3)).json", query: query) { _ in CommentFixtures.reply(page) }
        XCTAssertEqual(output.kind, "reply", "\(fixture.name): \(output)")
        let rendered = try CommentThread(thread: output.replyBody)
        rendered.checkShape(post: post, at: fixture.name)
        return (driver, rendered)
    }

    /// The rendered stub whose stored cursor is `cursor`.
    private func stub(_ thread: CommentThread, cursor: String, driver: CommentsDriver) throws -> [String: Any] {
        try XCTUnwrap(thread.loadableStubs.first { driver.key(of: $0)?.cursor == cursor }, "no stub for \(cursor.prefix(50))")
    }

    /// Compares every rendered comment legacy also has, depth and parent included.
    private func compare(_ things: CommentThread, with legacy: [String: [String: Any]], android: Bool, at: String,
                         file: StaticString = #filePath, line: UInt = #line) -> Int {
        var comparison = CommentComparison(android: android)
        for item in things.comments {
            guard let id = item.data["id"] as? String, let theirs = legacy[id] else { continue }
            comparison.compare(item.data, theirs, at: at)
        }
        for mismatch in comparison.mismatches.prefix(30) { XCTFail(mismatch, file: file, line: line) }
        return comparison.compared
    }

    // MARK: - Reply chains (Android)

    /// `post-detail-android` call 02 and `android-comments-shape` call 03: the
    /// load-more of a depth-1 stub returns its comment at depth 0 below the
    /// stub. Houston renders it at depth 1 under the stub's parent, which is
    /// legacy's `expected/api-morechildren.json` for the same stub.
    func testReplyChainAtDepth1() throws {
        for (name, pageIndex, moreIndex) in [("post-detail-android/replay-android-web", 0, 1),
                                             ("android-comments-shape/replay-android-web", 0, 2)] {
            let fixture = try Fixture(name)
            let more = fixture.calls[moreIndex]
            let cursor = try XCTUnwrap(more.variables["after"] as? String)
            XCTAssertEqual(CommentFixtures.trees(more).map { $0["depth"] as? Int }, [0], "depths restart below the stub")

            let (prepared, page) = try thread(fixture, page: fixture.calls[pageIndex], post: "t3_0000004")
            var driver = prepared
            let stub = try stub(page, cursor: cursor, driver: driver)
            XCTAssertEqual(stub["depth"] as? Int, 1)
            XCTAssertEqual(stub["count"] as? Int, 1)
            XCTAssertEqual(stub["parent_id"] as? String, "t1_0000000000007")

            let output = try driver.loadMore(stub, post: "t3_0000004", respond: CommentFixtures.respond(from: fixture))
            // One call, with exactly the captured load-more's variables: `count` unset.
            XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostComments"]], name)
            XCTAssertTrue(PostComparison.same(driver.rounds[0][0].variables, more.variables), name)
            XCTAssertNil(driver.rounds[0][0].variables["count"])

            let things = try CommentThread(things: output.replyBody)
            things.checkShape(post: "t3_0000004", flat: true, at: name)
            XCTAssertEqual(things.items.map(\.kind), ["t1"], name)
            let comment = try XCTUnwrap(things.comments.first?.data)
            XCTAssertEqual(comment["depth"] as? Int, 1, name)
            XCTAssertEqual(comment["parent_id"] as? String, "t1_0000000000007", name)
            XCTAssertEqual(comment["subreddit"] as? String, "ApolloReborn", "from the reply's own post node")
            XCTAssertNil(comment["link_author"], "no post is fetched for a load-more")

            let legacy = try legacyComments(fixture)
            if name.hasPrefix("post-detail-android") {
                let expected = try CommentThread(things: try CommentFixtures.legacy(fixture, "api-morechildren.json").expected)
                XCTAssertEqual(things.commentIDs, expected.commentIDs)
                XCTAssertEqual(compare(things, with: legacy, android: true, at: name), 1)
            }
        }
    }

    /// `deep-thread-android` call 02: a depth-5 chain stub on the 2,745-comment
    /// thread. Its comment comes back at depth 0 and renders at depth 5.
    /// (Legacy's `expected/api-morechildren.json` for its own stub is empty.)
    func testReplyChainAtDepth5() throws {
        let fixture = try Fixture("deep-thread-android/replay-android-web")
        let more = fixture.calls[1]
        let cursor = try XCTUnwrap(more.variables["after"] as? String)
        let (prepared, page) = try thread(fixture, page: fixture.calls[0], post: "t3_000004")
        var driver = prepared
        let stub = try stub(page, cursor: cursor, driver: driver)
        XCTAssertEqual(stub["depth"] as? Int, 5)
        XCTAssertEqual(stub["parent_id"] as? String, "t1_000000s")

        let output = try driver.loadMore(stub, post: "t3_000004", respond: CommentFixtures.respond(from: fixture))
        XCTAssertTrue(PostComparison.same(driver.rounds[0][0].variables, more.variables))
        let things = try CommentThread(things: output.replyBody)
        things.checkShape(post: "t3_000004", flat: true, at: fixture.name)
        XCTAssertEqual(things.items.map(\.kind), ["t1"])
        XCTAssertEqual(CommentFixtures.trees(more).first?["depth"] as? Int, 0)
        XCTAssertEqual(things.comments.first?.data["depth"] as? Int, 5)
        XCTAssertEqual(things.comments.first?.data["parent_id"] as? String, "t1_000000s")
        XCTAssertEqual(things.comments.first?.data["replies"] as? String, "")

        let expected = try CommentThread(things: try CommentFixtures.legacy(fixture, "api-morechildren.json").expected)
        XCTAssertTrue(expected.items.isEmpty)
    }

    // MARK: - Top-level paging (Android)

    /// `big-thread-android`: five pages of the 2,745-comment thread. Each
    /// reply ends with a new top-level stub, and that stub's `morechildren`
    /// sends exactly the next captured request: the cursor travels from one
    /// reply into the next request through the stored key alone.
    func testTopLevelPaging() throws {
        let fixture = try Fixture("big-thread-android/replay-android-web")
        XCTAssertEqual(fixture.calls.count, 5)
        let (prepared, page) = try thread(fixture, page: fixture.calls[0], post: "t3_000004")
        var driver = prepared
        XCTAssertEqual(page.comments.count, 929)

        var seen = Set(page.commentIDs)
        var trailing = try XCTUnwrap(page.items.last)
        XCTAssertEqual(trailing.kind, "more")
        XCTAssertEqual(trailing.data["count"] as? Int, 1207)
        XCTAssertEqual(trailing.data["parent_id"] as? String, "t3_000004")

        for (index, expectedCount) in zip(1...4, [139, 124, 111, 99]) {
            let call = fixture.calls[index]
            XCTAssertEqual(driver.key(of: trailing.data)?.cursor, call.variables["after"] as? String, "page \(index + 1)")
            let output = try driver.loadMore(trailing.data, post: "t3_000004", respond: CommentFixtures.respond(from: fixture))
            XCTAssertEqual(output.kind, "reply", "\(output)")
            XCTAssertEqual(driver.rounds.count, 1)
            XCTAssertTrue(PostComparison.same(driver.rounds[0][0].variables, call.variables), "page \(index + 1)")

            let things = try CommentThread(things: output.replyBody)
            things.checkShape(post: "t3_000004", flat: true, at: "\(fixture.name) page \(index + 1)")
            XCTAssertEqual(things.comments.count, expectedCount, "page \(index + 1)")
            // No repeats, within the page or across pages.
            XCTAssertTrue(seen.isDisjoint(with: things.commentIDs), "page \(index + 1) repeats a comment")
            seen.formUnion(things.commentIDs)
            // Every comment hangs under the post or under an earlier comment of this reply.
            var placed: Set<String> = ["t3_000004"]
            for item in things.items {
                XCTAssertTrue(placed.contains(item.data["parent_id"] as? String ?? ""), "page \(index + 1)")
                if item.kind == "t1" { placed.insert(item.data["name"] as? String ?? "") }
            }
            // A top-level stub's entries are under the post, so the reply's own depths agree here.
            XCTAssertEqual(things.items.map(\.nesting), CommentFixtures.trees(call).map { $0["depth"] as? Int ?? -1 })

            trailing = try XCTUnwrap(things.items.last)
            XCTAssertEqual(trailing.kind, "more", "each reply ends with the new top-level stub")
            XCTAssertEqual(trailing.data["depth"] as? Int, 0)
            XCTAssertEqual(trailing.data["parent_id"] as? String, "t3_000004")
        }
        XCTAssertEqual(seen.count, 929 + 139 + 124 + 111 + 99)
    }

    // MARK: - The iOS operation's load-mores

    /// `post-detail/ios-…` and `post-detail/replay-desktop-web`, call 05: the
    /// same reply-chain load-more (a `::1:ex:` stub at depth 1) answered with
    /// both depth conventions: the app's token gave absolute depths 1–4, the
    /// web token depths 0–3 restarting below the stub. Derived from the
    /// parents, both render at depths 1–4, legacy's.
    func testBothDepthConventionsRenderAlike() throws {
        var rendered: [[Int]] = []
        for (name, replyDepths) in [("post-detail/ios-2026.46.0-2026-11-24", [1, 2, 3, 4, 2, 3, 4]),
                                    ("post-detail/replay-desktop-web", [0, 1, 2, 3, 1, 2, 3])] {
            let fixture = try Fixture(name)
            let more = fixture.calls[4]
            XCTAssertEqual(CommentFixtures.trees(more).map { $0["depth"] as? Int ?? -1 }, replyDepths, name)
            let cursor = try XCTUnwrap(more.variables["after"] as? String)
            let (prepared, page) = try thread(fixture, page: fixture.calls[2], post: "t3_0000004")
            var driver = prepared
            let stub = try stub(page, cursor: cursor, driver: driver)
            XCTAssertEqual(stub["depth"] as? Int, 1)
            XCTAssertEqual(stub["parent_id"] as? String, "t1_000000000000b")

            let output = driver.loadMore(stub, post: "t3_0000004") { step in
                XCTAssertEqual(step.variables["after"] as? String, cursor)
                return CommentFixtures.reply(more)
            }
            let things = try CommentThread(things: output.replyBody)
            things.checkShape(post: "t3_0000004", flat: true, at: name)
            XCTAssertEqual(things.items.map(\.kind), Array(repeating: "t1", count: 7), name)
            XCTAssertEqual(things.comments.map(\.nesting), [1, 2, 3, 4, 2, 3, 4], name)
            XCTAssertEqual(things.comments.first?.data["parent_id"] as? String, "t1_000000000000b", name)
            rendered.append(things.comments.map(\.nesting))

            // Legacy has these comments: in its `morechildren` reply (the iOS
            // capture, where Apollo loaded the same stub) or elsewhere.
            let shared = compare(things, with: try legacyComments(fixture), android: false, at: name)
            if name.hasPrefix("post-detail/ios") {
                let expected = try CommentThread(things: try CommentFixtures.legacy(fixture, "api-morechildren.json").expected)
                XCTAssertEqual(things.commentIDs, expected.commentIDs)
                XCTAssertEqual(things.comments.map { $0.data["parent_id"] as? String },
                               expected.comments.map { $0.data["parent_id"] as? String })
                XCTAssertEqual(shared, 7)
            }
        }
        XCTAssertEqual(rendered[0], rendered[1])
    }

    /// Call 06 of the same two folders: the top-level load-more. The web
    /// token's reply (189 comments) reaches depth 10 with a
    /// `commenttree:…::10:d1:…` stub, which becomes a deep-thread stub; its
    /// other three stubs get keys, the last the new top-level one.
    func testTopLevelLoadMoreOfTheIOSOperation() throws {
        for (name, comments, stubs) in [("post-detail/ios-2026.46.0-2026-11-24", 59, 0),
                                        ("post-detail/replay-desktop-web", 189, 4)] {
            let fixture = try Fixture(name)
            let more = fixture.calls[5]
            let cursor = try XCTUnwrap(more.variables["after"] as? String)
            let (prepared, page) = try thread(fixture, page: fixture.calls[2], post: "t3_0000004")
            var driver = prepared
            // The page's trailing top-level stub. In the web-token replay its
            // cursor is the captured request's `after`; the app's own capture
            // paged from a cursor the scrubber numbered differently.
            let stub = try XCTUnwrap(page.items.last?.data)
            XCTAssertEqual(page.items.last?.kind, "more")
            XCTAssertEqual(stub["depth"] as? Int, 0)
            XCTAssertEqual(stub["parent_id"] as? String, "t3_0000004")
            if stubs > 0 { XCTAssertEqual(driver.key(of: stub)?.cursor, cursor) }
            XCTAssertTrue(driver.key(of: stub)?.cursor.contains("::0:ex:") ?? false)

            let output = driver.loadMore(stub, post: "t3_0000004") { _ in CommentFixtures.reply(more) }
            let things = try CommentThread(things: output.replyBody)
            things.checkShape(post: "t3_0000004", flat: true, at: name)
            XCTAssertEqual(things.comments.count, comments, name)
            XCTAssertEqual(things.stubs.count, stubs, name)
            XCTAssertTrue(Set(things.commentIDs).isDisjoint(with: page.commentIDs), name)

            let legacy = try legacyComments(fixture)
            let shared = compare(things, with: legacy, android: false, at: name)
            XCTAssertGreaterThan(shared, 40, name)

            if stubs > 0 {
                XCTAssertEqual(things.deepStubs.count, 1)
                let deep = try XCTUnwrap(things.deepStubs.first)
                XCTAssertEqual(deep["parent_id"] as? String, "t1_000000000006g")
                XCTAssertEqual(deep["depth"] as? Int, 10)
                // The depth-9 comment it hangs under is in this reply.
                XCTAssertEqual(things.byID["000000000006g"]?["depth"] as? Int, 9)
                XCTAssertEqual(things.loadableStubs.map { $0["depth"] as? Int }, [2, 3, 0])
                XCTAssertEqual(things.loadableStubs.map { $0["count"] as? Int }, [5, 2, 14])
                XCTAssertEqual(things.items.last?.data["parent_id"] as? String, "t3_0000004")
            }
        }
    }
}
