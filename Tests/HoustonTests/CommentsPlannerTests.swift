// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The `/comments/<post>.json` planner and renderer with hand-made replies:
/// the rules of `spec/endpoints/comments.md` that the fixtures don't cover.
final class CommentsPlannerTests: XCTestCase {
    private let path = "/comments/post1.json"
    private let post = "t3_post1"

    /// A thread of two top-level comments, one with a reply.
    private var smallTrees: [[String: Any]] {
        [CommentTrees.comment("t1_a", depth: 0), CommentTrees.comment("t1_b", parent: "t1_a", depth: 1),
         CommentTrees.comment("t1_c", depth: 0)]
    }

    /// Runs a thread read of `trees` and returns the rendered thread.
    private func read(_ trees: [[String: Any]], path: String? = nil, query: [String: String] = [:],
                      driver: inout CommentsDriver, file: StaticString = #filePath, line: UInt = #line) throws -> CommentThread {
        let output = driver.run(path: path ?? self.path, query: query, respond: CommentTrees.respond(trees))
        XCTAssertEqual(output.kind, "reply", "\(output)", file: file, line: line)
        return try CommentThread(thread: output.replyBody, file: file, line: line)
    }

    private func read(_ trees: [[String: Any]], path: String? = nil, query: [String: String] = [:],
                      file: StaticString = #filePath, line: UInt = #line) throws -> CommentThread {
        var driver = CommentsDriver()
        return try read(trees, path: path, query: query, driver: &driver, file: file, line: line)
    }

    /// The first round's `PostComments` variables for `query`, or the decline's code.
    private func plan(_ path: String, _ query: [String: String], method: String = "GET") -> (variables: [String: Any]?, code: String?) {
        let driver = CommentsDriver()
        let output = driver.engine.run(driver.input(method: method, path: path, query: query) as NSDictionary).dictionary
        guard output.kind == "steps" else { return (nil, output.code) }
        let steps = (output["steps"] as! [NSDictionary]).map(Driver.parse)
        return (steps.first { $0.operation == "PostComments" }?.variables, nil)
    }

    // MARK: - The request

    func testRoundOneSendsThePostAndTheCommentsTogether() throws {
        var driver = CommentsDriver()
        _ = try read(smallTrees, query: ["api_type": "json", "raw_json": "1", "sort": "best"], driver: &driver)
        XCTAssertEqual(driver.rounds.count, 1)
        XCTAssertEqual(driver.rounds[0].map(\.operation), ["PostInfoById", "PostComments"])
        XCTAssertEqual(driver.rounds[0].map(\.id), ["1-1", "1-2"])
        XCTAssertEqual(driver.rounds[0][0].variables["id"] as? String, post)
        // The template's variables, and nothing else: no `count`, `maxDepth` or `truncate`.
        XCTAssertTrue(PostComparison.same(driver.rounds[0][1].variables, [
            "id": post, "sortType": "CONFIDENCE", "includePremiumAvatarTreatment": false,
            "includeConsistencyToken": false, "includeCommentsHtmlField": false,
        ] as [String: Any]), "\(driver.rounds[0][1].variables)")
    }

    func testSortMapping() {
        let table = ["best": "CONFIDENCE", "confidence": "CONFIDENCE", "top": "TOP", "new": "NEW",
                     "controversial": "CONTROVERSIAL", "old": "OLD", "qa": "QA"]
        for (sort, sortType) in table {
            XCTAssertEqual(plan(path, ["sort": sort]).variables?["sortType"] as? String, sortType, sort)
        }
        XCTAssertEqual(plan(path, [:]).variables?["sortType"] as? String, "CONFIDENCE", "no sort")
        XCTAssertEqual(plan(path, ["raw_json": "1", "limit": "100"]).variables?["sortType"] as? String, "CONFIDENCE")
        // The single-thread form maps the same way.
        XCTAssertEqual(plan("/comments/post1/_/abc.json", ["sort": "old"]).variables?["sortType"] as? String, "OLD")
    }

    /// `live` and `random` aren't sent (a refused enum value fails the whole
    /// call), nor is any sort outside the table.
    func testOtherSortsDecline() {
        for sort in ["live", "random", "hot", "", "Top", "BEST", "confidence "] {
            let result = plan(path, ["sort": sort])
            XCTAssertNil(result.variables, sort)
            XCTAssertEqual(result.code, "unsupported", sort)
        }
    }

    /// `count` is Apollo's `limit` up to 200, and unset above that or without one.
    func testCountFromLimit() {
        for (limit, count) in [("1", 1), ("25", 25), ("100", 100), ("200", 200)] {
            XCTAssertEqual(plan(path, ["limit": limit]).variables?["count"] as? Int, count, limit)
        }
        for limit in ["201", "300", "500", "100000"] {
            let variables = plan(path, ["limit": limit]).variables
            XCTAssertNotNil(variables, limit)
            XCTAssertNil(variables?["count"], limit)
        }
        let none = plan(path, ["sort": "top"]).variables
        XCTAssertNotNil(none)
        XCTAssertNil(none?["count"])
        for limit in ["0", "-5", "abc", "", "1.5", "10 "] {
            XCTAssertEqual(plan(path, ["limit": limit]).code, "unsupported", limit)
        }
        // Never `maxDepth` or `truncate` on a thread read.
        let variables = plan(path, ["limit": "100"]).variables ?? [:]
        XCTAssertEqual(Set(variables.keys), ["id", "sortType", "count", "includePremiumAvatarTreatment",
                                             "includeConsistencyToken", "includeCommentsHtmlField"])
    }

    /// The focused form needs `count: 200` and `maxDepth: 10`, whatever the
    /// request's `limit`; `numParents: 3` as the app sends; no
    /// `includeCommentTombstone`.
    func testFocusedCallVariables() {
        for query in [["context": "3"], ["context": "8", "limit": "25", "sort": "new"], [:]] as [[String: String]] {
            let variables = plan("/comments/post1/_/abc123.json", query).variables ?? [:]
            XCTAssertTrue(PostComparison.same(variables, [
                "id": post, "sortType": query["sort"] == "new" ? "NEW" : "CONFIDENCE",
                "focusedCommentContext": ["commentId": "t1_abc123"], "numParents": 3, "count": 200, "maxDepth": 10,
                "includePremiumAvatarTreatment": false, "includeConsistencyToken": false,
                "includeCommentsHtmlField": false,
            ] as [String: Any]), "\(query): \(variables)")
        }
    }

    func testContextOutsideZeroToEightDeclines() {
        for context in ["9", "-1", "x", "", "3.0"] {
            XCTAssertEqual(plan("/comments/post1/_/abc.json", ["context": context]).code, "unsupported", context)
        }
        for context in ["0", "3", "8"] {
            XCTAssertNotNil(plan("/comments/post1/_/abc.json", ["context": context]).variables, context)
        }
        // A thread read ignores `context`, as legacy does.
        XCTAssertNotNil(plan(path, ["context": "banana"]).variables)
    }

    /// Only `GET /comments/<post>.json` and `GET /comments/<post>/_/<comment>.json`
    /// with lowercase base-36 IDs.
    func testOtherPathsAndMethodsAreUnsupported() {
        let paths = ["/comments/ABC.json", "/comments/t3_abc.json", "/comments/.json", "/comments/a/b.json",
                     "/comments/a/slug/b.json", "/comments/a/_/B.json", "/comments/a/_/.json", "/comments/a/_/b/c.json",
                     "/comments/a", "/comments/a.xml", "/Comments/a.json", "/r/pics/comments/a.json",
                     "/comments/a b.json", "/comments/a/_/t1_b.json", "/comments//_/b.json"]
        for path in paths {
            let result = plan(path, [:])
            XCTAssertNil(result.variables, path)
            XCTAssertEqual(result.code, "unsupported", path)
        }
        XCTAssertEqual(plan(path, [:], method: "POST").code, "unsupported")
        XCTAssertNotNil(plan("/comments/0a9z.json", [:]).variables)
        XCTAssertNotNil(plan("/comments/0a9z/_/1b8y.json", [:]).variables)
    }

    /// A parameter Apollo doesn't send may change legacy's reply in a way
    /// Houston doesn't follow, so it goes to `.json`.
    func testUnknownParametersDecline() {
        for parameter in ["comment", "depth", "truncate", "showmore", "threaded", "after", "sr_detail"] {
            XCTAssertEqual(plan(path, [parameter: "1"]).code, "unsupported", parameter)
            XCTAssertEqual(plan("/comments/post1/_/abc.json", [parameter: "1", "context": "3"]).code, "unsupported", parameter)
        }
        XCTAssertNotNil(plan(path, ["api_type": "json", "limit": "100", "raw_json": "1", "sort": "best"]).variables)
    }

    // MARK: - The post, the store and failures

    /// The post is stored for 30 s and then skips `PostInfoById`; the comments
    /// are fetched every time.
    func testStoredPostSkipsItsCallButCommentsAreAlwaysFetched() throws {
        var driver = CommentsDriver()
        _ = try read(smallTrees, driver: &driver)
        XCTAssertEqual(driver.rounds[0].map(\.operation), ["PostInfoById", "PostComments"])

        driver.now += 29
        let again = try read(smallTrees, driver: &driver)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostComments"]])
        XCTAssertEqual(driver.rounds[0][0].id, "1-1")
        XCTAssertEqual(again.post?["name"] as? String, post)
        XCTAssertEqual(again.commentIDs, ["a", "b", "c"])

        driver.now += 2
        _ = try read(smallTrees, driver: &driver)
        XCTAssertEqual(driver.rounds[0].map(\.operation), ["PostInfoById", "PostComments"])

        // Another account's stored post isn't this one's.
        var other = CommentsDriver(store: driver.store)
        other.account = "t2_other"
        other.now = driver.now
        _ = try read(smallTrees, driver: &other)
        XCTAssertEqual(other.rounds[0].map(\.operation), ["PostInfoById", "PostComments"])
    }

    /// A post that `/api/info.json` stored answers the post half too.
    func testPostStoredByAnotherEndpointIsUsed() throws {
        var driver = CommentsDriver()
        CommentFixtures.seed(CommentTrees.postNode(post), into: driver)
        let thread = try read(smallTrees, driver: &driver)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostComments"]])
        XCTAssertEqual(thread.post?["id"] as? String, "post1")
        XCTAssertEqual(thread.post?["author"] as? String, "op_user")
    }

    func testNullPostDeclinesNotFound() {
        let good = CommentTrees.reply(smallTrees)
        let null = StepReply.json(["data": ["postInfoById": NSNull()]])
        for (postReply, commentsReply) in [(null, good), (CommentTrees.postReply(), null), (null, null)] {
            var driver = CommentsDriver()
            let output = driver.run(path: path) { $0.operation == "PostInfoById" ? postReply : commentsReply }
            XCTAssertEqual(output.kind, "decline")
            XCTAssertEqual(output.code, "not-found")
        }
        // With the post stored, a null comments root still means the post is gone.
        var driver = CommentsDriver()
        CommentFixtures.seed(CommentTrees.postNode(post), into: driver)
        XCTAssertEqual(driver.run(path: path) { _ in null }.code, "not-found")
    }

    func testUnusableRepliesFail() {
        func forest(_ value: Any) -> StepReply {
            .json(["data": ["postInfoById": ["__typename": "SubredditPost", "id": "t3_post1", "commentForest": value]]])
        }
        let orphan = CommentTrees.comment("t1_x", parent: "t1_missing", depth: 3)
        var unknown = CommentTrees.comment("t1_x", depth: 0)
        unknown["node"] = ["__typename": "AdComment", "id": "t1_x"]
        var neither = CommentTrees.comment("t1_x", depth: 0)
        neither["node"] = NSNull()
        var noID = CommentTrees.comment("t1_x", depth: 0, ["id": NSNull()])
        noID["depth"] = 0
        let noCursor = ["depth": 0, "parentId": NSNull(), "node": NSNull(), "more": ["count": 3]] as [String: Any]
        let badTime = CommentTrees.comment("t1_x", depth: 0, ["createdAt": "yesterday"])
        let replies: [StepReply] = [
            forest(NSNull()), forest(["trees": NSNull()]), forest(["trees": "x"]),
            CommentTrees.reply([orphan]), CommentTrees.reply([unknown]), CommentTrees.reply([neither]),
            CommentTrees.reply([noID]), CommentTrees.reply([noCursor]), CommentTrees.reply([badTime]),
            CommentTrees.reply([["parentId": NSNull(), "node": NSNull(), "more": NSNull()]]),
        ]
        for (index, reply) in replies.enumerated() {
            var driver = CommentsDriver()
            let output = driver.run(path: path) { $0.operation == "PostInfoById" ? CommentTrees.postReply() : reply }
            XCTAssertEqual(output.code, "failed", "reply \(index): \(output)")
        }
        // A post node of an unknown type fails too.
        var driver = CommentsDriver()
        let output = driver.run(path: path) { step in
            step.operation == "PostInfoById"
                ? .json(["data": ["postInfoById": ["__typename": "AdPost", "id": "t3_post1"]]]) : CommentTrees.reply(self.smallTrees)
        }
        XCTAssertEqual(output.code, "failed")
    }

    /// The engine's failure rules apply to both calls of round 1.
    func testCallFailures() {
        let cases: [(StepReply, String)] = [
            (StepReply(status: 429, body: Data()), "rate-limited"),
            (StepReply(status: 500, body: Data()), "failed"),
            (StepReply(status: 0, body: Data()), "failed"),
            (.json(["errors": [["message": "PersistedQueryNotFound"]]]), "stale-hash"),
            (.json(["errors": [["message": "Dependency failure"]], "data": ["postInfoById": ["commentForest": NSNull()]]]), "failed"),
        ]
        for (reply, code) in cases {
            for failing in ["PostInfoById", "PostComments"] {
                var driver = CommentsDriver()
                let output = driver.run(path: path) { step in
                    step.operation == failing ? reply : CommentTrees.respond(self.smallTrees)(step)
                }
                XCTAssertEqual(output.code, code, "\(failing) \(reply.status)")
                if code == "stale-hash" { XCTAssertTrue((output["reason"] as? String)?.contains(failing) ?? false) }
            }
        }
    }

    /// A 401 on one of the two calls sends only that one again; the other's
    /// reply is kept.
    func testOnlyThe401CallIsRetried() throws {
        var driver = CommentsDriver()
        let output = driver.run(path: path) { step in
            if step.operation == "PostComments", !step.retry { return StepReply(status: 401, body: Data()) }
            return CommentTrees.respond(self.smallTrees)(step)
        }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostInfoById", "PostComments"], ["PostComments"]])
        XCTAssertEqual(driver.rounds[1].map(\.id), ["1-2"])
        XCTAssertEqual(driver.rounds[1].map(\.retry), [true])
        XCTAssertEqual(try CommentThread(thread: output.replyBody).commentIDs, ["a", "b", "c"])

        var twice = CommentsDriver()
        let declined = twice.run(path: path) { step in
            step.operation == "PostComments" ? StepReply(status: 401, body: Data()) : CommentTrees.postReply()
        }
        XCTAssertEqual(declined.code, "failed")
    }

    // MARK: - The reply

    func testReplyIsTwoListings() throws {
        var driver = CommentsDriver()
        let output = driver.run(path: path, respond: CommentTrees.respond(smallTrees))
        XCTAssertEqual(output["status"] as? NSNumber, 200)
        let listings = try XCTUnwrap(output.replyBody as? [[String: Any]])
        XCTAssertEqual(listings.count, 2)
        XCTAssertEqual(listings.map { $0["kind"] as? String }, ["Listing", "Listing"])
        let thread = try CommentThread(thread: output.replyBody)
        thread.checkShape(post: post, at: "small thread")
        XCTAssertEqual(thread.post?["name"] as? String, post)
        XCTAssertEqual(thread.items.map(\.kind), ["t1", "t1", "t1"])
        XCTAssertEqual(thread.comments.map(\.nesting), [0, 1, 0])

        // `replies` is a listing of the children, or "" without any.
        let a = try XCTUnwrap(thread.byID["a"]), b = try XCTUnwrap(thread.byID["b"])
        XCTAssertNotNil(a["replies"] as? [String: Any])
        XCTAssertEqual(b["replies"] as? String, "")
        XCTAssertEqual(thread.byID["c"]?["replies"] as? String, "")
        XCTAssertEqual(a["parent_id"] as? String, post)
        XCTAssertEqual(b["parent_id"] as? String, "t1_a")

        // An empty thread is an empty listing.
        let empty = try read([])
        XCTAssertTrue(empty.items.isEmpty)
    }

    /// Every field of `spec/things.md` "Comment" for a live Android comment.
    func testLiveCommentFields() throws {
        let flair: [String: Any] = ["text": "Flair :a:", "textColor": "DARK", "template": ["id": "tmpl", "backgroundColor": "#FF0000"],
                                    "richtext": #"[{"e":"text","t":"Flair "},{"e":"emoji","a":":a:","u":"https://emoji.example/a.png"}]"#]
        let image: [String: Any] = [
            "__typename": "ImageAsset", "id": "img1", "mimetype": "image/png", "status": "VALID", "width": 800, "height": 600,
            "url": "https://i.redd.it/img1.png",
            "small": ["url": "https://preview.redd.it/img1.png?width=108", "dimensions": ["width": 108, "height": 81]],
            "medium": ["url": "https://preview.redd.it/img1.png?width=216", "dimensions": ["width": 216, "height": 162]],
        ]
        let gif: [String: Any] = ["__typename": "ImageAsset", "id": "giphy|abc", "mimetype": "image/gif", "status": "VALID",
                                  "width": 240, "height": 200, "url": "https://external-preview.redd.it/x.gif?auto=webp"]
        let video: [String: Any] = ["__typename": "VideoAsset", "id": "vid1", "mimetype": "video/mp4", "status": "VALID"]
        let tree = CommentTrees.comment("t1_a", depth: 0, author: "alice", [
            "authorInfo": ["__typename": "Redditor", "id": "t2_alice", "name": "alice", "isCakeDayNow": true],
            "authorFlair": flair,
            "content": ["markdown": "**Hello** [there](https://example.com) ![img](img1) ![gif](giphy|abc)",
                        "richtextMedia": [image, gif, video]],
            "createdAt": "2026-11-24T04:47:09.150000+0000", "editedAt": "2026-11-24T05:00:00.999000+0000",
            "distinguishedAs": "MODERATOR", "initiallyCollapsedReason": "LOW_SCORE", "isInitiallyCollapsed": true,
            "isArchived": true, "isLocked": true, "isSaved": true, "isScoreHidden": true, "isStickied": true,
            "score": -12, "voteState": "DOWN", "languageCode": "en",
        ])
        let comment = try XCTUnwrap(try read([tree]).byID["a"])
        let expected: [String: Any] = [
            "id": "a", "name": "t1_a", "created_utc": 1_795_495_629.0, "author": "alice", "author_fullname": "t2_alice",
            "author_flair_text": "Flair :a:",
            "author_flair_richtext": [["e": "text", "t": "Flair "], ["e": "emoji", "a": ":a:", "u": "https://emoji.example/a.png"]],
            // The uploaded image's embed is its URL; the Giphy embed stays
            // (`spec/things.md` "Inline media in comments").
            "author_cakeday": true,
            "body": "**Hello** [there](https://example.com) https://i.redd.it/img1.png ![gif](giphy|abc)",
            "depth": 0, "body_html": NSNull(),
            "score": -12, "ups": -12, "downs": 0, "score_hidden": true, "likes": false, "saved": true, "stickied": true,
            "locked": true, "archived": true, "distinguished": "moderator", "edited": 1_795_496_400.0,
            "send_replies": true, "collapsed_reason_code": "LOW_SCORE", "gilded": 0, "all_awardings": [Any](),
            "parent_id": post, "link_id": post, "link_author": "op_user", "subreddit": "testsub", "subreddit_id": "t5_sub1",
            "replies": "", "removed": false, "spam": false, "approved": false, "ignore_reports": false,
            "approved_by": NSNull(), "banned_by": NSNull(), "banned_at_utc": NSNull(), "mod_note": NSNull(),
            "mod_reason_by": NSNull(), "mod_reason_title": NSNull(), "user_reports": [Any](), "mod_reports": [Any](),
        ]
        for (key, value) in expected {
            XCTAssertTrue(PostComparison.same(comment[key], value), "\(key): \(comment[key] ?? "<absent>") vs \(value)")
        }
        // Nothing the table doesn't list: no `link_title` in a thread, no
        // `removed_by_category` on a live comment, no flair colours.
        XCTAssertEqual(Set(comment.keys), Set(expected.keys).union(["media_metadata"]))

        // Inline media (`spec/things.md` "Inline media in comments"): the
        // still image; Android's GIF `ImageAsset` as an `AnimatedImage` with
        // `s.gif` and no `s.mp4` (GraphQL has no source for it); the unknown
        // asset type is left out.
        let media = try XCTUnwrap(comment["media_metadata"] as? [String: [String: Any]])
        XCTAssertEqual(Set(media.keys), ["img1", "giphy|abc"])
        XCTAssertEqual(media["img1"]?["e"] as? String, "Image")
        XCTAssertEqual(media["img1"]?["status"] as? String, "valid")
        XCTAssertEqual(media["img1"]?["m"] as? String, "image/png")
        XCTAssertEqual(media["img1"]?["id"] as? String, "img1")
        XCTAssertTrue(PostComparison.same(media["img1"]?["s"], ["x": 800, "y": 600, "u": "https://i.redd.it/img1.png"] as [String: Any]))
        XCTAssertEqual((media["img1"]?["p"] as? [[String: Any]])?.map { $0["x"] as? Int }, [108, 216])
        XCTAssertEqual(media["giphy|abc"]?["e"] as? String, "AnimatedImage")
        XCTAssertEqual(media["giphy|abc"]?["status"] as? String, "valid")
        XCTAssertEqual(media["giphy|abc"]?["m"] as? String, "image/gif")
        XCTAssertEqual(media["giphy|abc"]?["id"] as? String, "giphy|abc")
        XCTAssertTrue(PostComparison.same(media["giphy|abc"]?["s"], [
            "x": 240, "y": 200, "gif": "https://external-preview.redd.it/x.gif?auto=webp",
        ] as [String: Any]))
    }

    func testAuthorsAndOtherNodeForms() throws {
        let trees = [
            // A deleted account: `[deleted]` and no fullname.
            CommentTrees.comment("t1_a", depth: 0, ["authorInfo": ["__typename": "DeletedRedditor", "id": "t2_0", "name": "[deleted]"]]),
            // A suspended account keeps its name.
            CommentTrees.comment("t1_b", depth: 0, ["authorInfo": ["__typename": "UnavailableRedditor", "id": "t2_sus", "name": "gone_user"]]),
            // iOS's node: `displayName`, and the viewer's reply setting.
            CommentTrees.comment("t1_c", depth: 0, [
                "authorInfo": ["__typename": "Redditor", "id": "t2_ios", "displayName": "ios_user"],
                "commentPrivateInfo": ["isSendRepliesEnabled": false], "voteState": "UP",
                "authorFlair": ["text": "plain", "richtext": #"{"document":[{"e":"par","c":[{"e":"text","t":"plain"}]}]}"#],
                "initiallyCollapsedReason": "MOD_REMOVED",
            ]),
            // A live comment with no author node at all.
            CommentTrees.comment("t1_d", depth: 0, ["authorInfo": NSNull(), "content": NSNull()]),
        ]
        let thread = try read(trees)
        let a = try XCTUnwrap(thread.byID["a"]), b = try XCTUnwrap(thread.byID["b"]), c = try XCTUnwrap(thread.byID["c"])
        let d = try XCTUnwrap(thread.byID["d"])
        XCTAssertEqual(a["author"] as? String, "[deleted]")
        XCTAssertNil(a["author_fullname"])
        XCTAssertEqual(a["body"] as? String, "Body of t1_a", "a deleted account's comment keeps its text")
        XCTAssertEqual(b["author"] as? String, "gone_user")
        XCTAssertEqual(b["author_fullname"] as? String, "t2_sus")
        XCTAssertEqual(c["author"] as? String, "ios_user")
        XCTAssertEqual(c["author_fullname"] as? String, "t2_ios")
        XCTAssertEqual(c["send_replies"] as? Bool, false)
        XCTAssertEqual(c["likes"] as? Bool, true)
        XCTAssertEqual(c["collapsed_reason_code"] as? String, "DELETED", "legacy reports MOD_REMOVED as DELETED")
        XCTAssertTrue(PostComparison.same(c["author_flair_richtext"], [["e": "text", "t": "plain"]]))
        XCTAssertEqual(d["author"] as? String, "[deleted]")
        XCTAssertNil(d["author_fullname"])
        XCTAssertEqual(d["body"] as? String, "")
        XCTAssertTrue(a["likes"] is NSNull)
        XCTAssertEqual(a["edited"] as? Bool, false)
        XCTAssertTrue(a["distinguished"] is NSNull)
        XCTAssertTrue(a["collapsed_reason_code"] is NSNull)
        XCTAssertNil(a["media_metadata"])
        XCTAssertTrue(PostComparison.same(a["author_flair_richtext"], [Any]()))
        XCTAssertTrue(a["author_flair_text"] is NSNull)
    }

    /// `link_author` only where the post has an author; the comments' subreddit is the post's.
    func testLinkAuthorAndSubredditComeFromThePost() throws {
        var driver = CommentsDriver()
        CommentFixtures.seed(CommentTrees.postNode(post, author: nil), into: driver)
        let thread = try read(smallTrees, driver: &driver)
        XCTAssertEqual(thread.post?["author"] as? String, "[deleted]")
        XCTAssertTrue(thread.comments.allSatisfy { $0.data["link_author"] == nil })
        XCTAssertTrue(thread.comments.allSatisfy { $0.data["subreddit"] as? String == "testsub" })
        XCTAssertTrue(thread.comments.allSatisfy { $0.data["subreddit_id"] as? String == "t5_sub1" })
        XCTAssertTrue(thread.comments.allSatisfy { $0.data["link_title"] == nil })
    }

    // MARK: - The tree

    /// Depths come from the parent chain; the reply's own `depth` is ignored.
    func testDepthsComeFromParents() throws {
        let trees = [CommentTrees.comment("t1_a", depth: 5), CommentTrees.comment("t1_b", parent: "t1_a", depth: 0),
                     CommentTrees.comment("t1_c", parent: "t1_b", depth: 7), CommentTrees.comment("t1_d", parent: "t1_a", depth: 2),
                     CommentTrees.comment("t1_e", parent: post, depth: 3)]
        let thread = try read(trees)
        thread.checkShape(post: post, at: "odd depths")
        XCTAssertEqual(thread.comments.map { $0.data["depth"] as? Int }, [0, 1, 2, 1, 0])
        XCTAssertEqual(thread.comments.map { $0.data["parent_id"] as? String }, [post, "t1_a", "t1_b", "t1_a", post])
    }

    /// A `more` becomes a stub where it sits in the list, after its siblings,
    /// with a stored key holding everything its load-more needs.
    func testStubsAndTheirKeys() throws {
        let trees = [
            CommentTrees.comment("t1_a", depth: 0), CommentTrees.comment("t1_b", parent: "t1_a", depth: 1),
            CommentTrees.more(parent: "t1_b", depth: 2, count: 1, cursor: "commenttree:x,::2:d1:t1_b"),
            CommentTrees.more(parent: "t1_a", depth: 1, count: 4, cursor: "commenttree:x,::1:ex:abc"),
            CommentTrees.comment("t1_c", depth: 0),
            // No usable count: Apollo would show "Continue thread…" for 0, so 1.
            CommentTrees.more(parent: "t1_c", depth: 1, count: 0, cursor: "commenttree:x,::1:d1:t1_c"),
            CommentTrees.comment("t1_d", depth: 0),
            CommentTrees.more(parent: "t1_d", depth: 1, count: 9, cursor: "commenttree:x,::1:d1:t1_d", tooDeep: true),
            CommentTrees.more(depth: 0, count: 122, cursor: "commenttree:x,::0:ex:tail"),
        ]
        var driver = CommentsDriver()
        let thread = try read(trees, query: ["sort": "top"], driver: &driver)
        thread.checkShape(post: post, at: "stubs")
        XCTAssertEqual(thread.items.map(\.kind), ["t1", "t1", "more", "more", "t1", "more", "t1", "more", "more"])
        XCTAssertEqual(thread.items.map(\.nesting), [0, 1, 2, 1, 0, 1, 0, 1, 0])
        XCTAssertEqual(thread.stubs.map { $0.data["count"] as? Int }, [1, 4, 1, 1, 122])
        XCTAssertEqual(thread.stubs.map { $0.data["parent_id"] as? String }, ["t1_b", "t1_a", "t1_c", "t1_d", post])
        XCTAssertEqual(Set(thread.stubs.compactMap { $0.data["id"] as? String }).count, 5, "every stub has its own key")
        XCTAssertEqual(driver.store.count(.keys), 5)

        let keys = try thread.stubs.map { try XCTUnwrap(driver.key(of: $0.data)) }
        XCTAssertEqual(keys.map(\.cursor), ["commenttree:x,::2:d1:t1_b", "commenttree:x,::1:ex:abc",
                                            "commenttree:x,::1:d1:t1_c", "commenttree:x,::1:d1:t1_d", "commenttree:x,::0:ex:tail"])
        XCTAssertEqual(keys.map(\.depth), [2, 1, 1, 1, 0])
        XCTAssertEqual(keys.map(\.parent), ["t1_b", "t1_a", "t1_c", "t1_d", post])
        XCTAssertTrue(keys.allSatisfy { $0.post == post && $0.sort == "TOP" })
    }

    /// Comments stop at depth 9. A stub at depth 10 is legacy's "continue
    /// this thread" stub, and so is whatever else is at depth 10 or more:
    /// one per depth-9 comment, with no key.
    func testDepthLimit() throws {
        var trees: [[String: Any]] = []
        for depth in 0...9 {
            trees.append(CommentTrees.comment("t1_c\(depth)", parent: depth == 0 ? nil : "t1_c\(depth - 1)", depth: depth))
        }
        trees.append(CommentTrees.more(parent: "t1_c9", depth: 10, count: 2, cursor: "commenttree:x,::10:d1:t1_c9"))
        // A second chain whose depth-9 comment has comments below it.
        for depth in 0...9 {
            trees.append(CommentTrees.comment("t1_d\(depth)", parent: depth == 0 ? nil : "t1_d\(depth - 1)", depth: depth))
        }
        trees.append(CommentTrees.comment("t1_d10", parent: "t1_d9", depth: 10))
        trees.append(CommentTrees.comment("t1_d11", parent: "t1_d10", depth: 11))
        trees.append(CommentTrees.more(parent: "t1_d11", depth: 12, cursor: "commenttree:x,::12:d1:t1_d11"))
        trees.append(CommentTrees.comment("t1_d10b", parent: "t1_d9", depth: 10))
        trees.append(CommentTrees.more(parent: "t1_d9", depth: 10, cursor: "commenttree:x,::10:ex:rest"))

        var driver = CommentsDriver()
        let thread = try read(trees, driver: &driver)
        thread.checkShape(post: post, at: "deep chains")
        XCTAssertEqual(thread.comments.count, 20)
        XCTAssertEqual(thread.comments.map(\.nesting).max(), 9)
        XCTAssertEqual(thread.stubs.count, 2)
        XCTAssertEqual(thread.deepStubs.count, 2)
        for (stub, parent) in zip(thread.deepStubs, ["t1_c9", "t1_d9"]) {
            XCTAssertTrue(PostComparison.same(stub, ["count": 0, "name": "t1__", "id": "_", "parent_id": parent, "depth": 10,
                                                      "children": [Any]()] as [String: Any]), "\(stub)")
        }
        XCTAssertEqual(driver.store.count(.keys), 0, "a deep stub gets no key")
        XCTAssertNotNil(thread.byID["c9"]?["replies"] as? [String: Any])
    }

    /// A reply-less tombstone is left out; one with replies is kept as legacy's placeholder.
    func testTombstones() throws {
        let trees = [
            // Kept: its first child gives it its ID.
            CommentTrees.deleted(depth: 0),
            CommentTrees.comment("t1_reply", parent: "t1_gone", depth: 1),
            // Dropped: the next entry isn't one level deeper.
            CommentTrees.deleted(depth: 0),
            // Kept: a removed comment with a reply.
            CommentTrees.removed("t1_rem", depth: 0),
            CommentTrees.comment("t1_reply2", parent: "t1_rem", depth: 1),
            // Dropped: a removed comment with none.
            CommentTrees.removed("t1_rem2", depth: 0),
            // Kept: the first child is the reply stub, whose `parentId` is the tombstone.
            CommentTrees.deleted(depth: 0, collapsed: false),
            CommentTrees.more(parent: "t1_stubbed", depth: 1, count: 2, cursor: "commenttree:x,::1:d1:t1_stubbed"),
            CommentTrees.comment("t1_live", depth: 0),
            // Dropped: reply-less, at the end of the list and under a comment.
            CommentTrees.deleted(parent: "t1_live", depth: 1),
        ]
        let thread = try read(trees)
        thread.checkShape(post: post, at: "tombstones")
        XCTAssertEqual(thread.commentIDs, ["gone", "reply", "rem", "reply2", "stubbed", "live"])
        XCTAssertEqual(thread.byID["live"]?["replies"] as? String, "")

        let gone = try XCTUnwrap(thread.byID["gone"])
        let placeholder: [String: Any] = [
            "id": "gone", "name": "t1_gone", "author": "[deleted]", "body": "[deleted]",
            "created_utc": Timestamp.legacySeconds("2026-11-19T08:30:00.900000+0000")!, "score": 0, "ups": 0, "downs": 0,
            "likes": NSNull(), "collapsed_reason_code": "DELETED", "edited": false, "distinguished": NSNull(),
            "removed_by_category": NSNull(), "score_hidden": false, "saved": false, "stickied": false, "locked": false,
            "archived": false, "send_replies": true, "gilded": 0, "parent_id": post, "link_id": post, "depth": 0,
            "subreddit": "testsub", "subreddit_id": "t5_sub1", "author_flair_text": NSNull(),
            "author_flair_richtext": [Any](), "body_html": NSNull(),
        ]
        for (key, value) in placeholder {
            XCTAssertTrue(PostComparison.same(gone[key], value), "\(key): \(gone[key] ?? "<absent>")")
        }
        XCTAssertNil(gone["author_fullname"])
        XCTAssertNotNil(gone["replies"] as? [String: Any])
        XCTAssertEqual(thread.byID["reply"]?["parent_id"] as? String, "t1_gone", "its replies keep a parent")

        // Android only says whether a deleted comment is collapsed.
        XCTAssertTrue(thread.byID["stubbed"]?["collapsed_reason_code"] is NSNull)
        XCTAssertEqual(thread.stubs.first?.data["parent_id"] as? String, "t1_stubbed")

        let removed = try XCTUnwrap(thread.byID["rem"])
        XCTAssertEqual(removed["author"] as? String, "[deleted]")
        XCTAssertEqual(removed["body"] as? String, "[removed]")
        XCTAssertEqual(removed["removed_by_category"] as? String, "moderator")
        XCTAssertEqual(removed["collapsed_reason_code"] as? String, "DELETED")
        XCTAssertEqual(removed["score"] as? Int, 12, "a removed comment keeps its own score")
        XCTAssertNil(removed["author_fullname"])
        XCTAssertNil(removed["media_metadata"])
        // Live comments never carry the key.
        XCTAssertNil(thread.byID["reply"]?["removed_by_category"])
    }

    /// A tombstone whose only reply is itself a reply-less tombstone has
    /// nothing left under it, and goes too.
    func testTombstoneWithOnlyDroppedRepliesIsDropped() throws {
        let trees = [
            CommentTrees.removed("t1_outer", depth: 0),
            CommentTrees.removed("t1_inner", parent: "t1_outer", depth: 1),
            CommentTrees.comment("t1_live", depth: 0),
            // An iOS `DeletedComment` (it has an `id`) under a live comment, with a deleted child that has a reply.
            ["depth": 1, "parentId": "t1_live", "more": NSNull(),
             "node": ["__typename": "DeletedComment", "id": "t1_ios", "removedByCategory": "DELETED",
                      "initiallyCollapsedReason": "DELETED", "isInitiallyCollapsed": true] as [String: Any]],
            CommentTrees.deleted(parent: "t1_ios", depth: 2),
            CommentTrees.comment("t1_leaf", parent: "t1_mid", depth: 3),
        ]
        let thread = try read(trees)
        thread.checkShape(post: post, at: "tombstone chains")
        XCTAssertEqual(thread.commentIDs, ["live", "ios", "mid", "leaf"])
        // iOS has no `createdAt` on a `DeletedComment`: the post's time.
        XCTAssertTrue(PostComparison.same(thread.byID["ios"]?["created_utc"], thread.post?["created_utc"]))
        XCTAssertEqual(thread.byID["ios"]?["collapsed_reason_code"] as? String, "DELETED")
    }

    /// Every rendered comment is stored as an entity for 5 minutes, on its
    /// own; nothing reads a thread from them.
    func testCommentsAreStoredAsEntities() throws {
        var driver = CommentsDriver()
        let trees = smallTrees + [CommentTrees.more(depth: 0, cursor: "commenttree:x,::0:ex:tail")]
        let thread = try read(trees, driver: &driver)
        XCTAssertEqual(driver.store.count(.comments), 3)
        let stored = try XCTUnwrap(driver.store.fresh(.comments, account: driver.account, key: "t1_b", now: driver.now) as? [String: Any])
        XCTAssertEqual(stored["parent_id"] as? String, "t1_a")
        XCTAssertEqual(stored["link_id"] as? String, post)
        XCTAssertEqual(stored["body"] as? String, "Body of t1_b")
        let a = try XCTUnwrap(driver.store.fresh(.comments, account: driver.account, key: "t1_a", now: driver.now + 299) as? [String: Any])
        XCTAssertEqual(a["replies"] as? String, "", "no tree in the store")
        XCTAssertNil(driver.store.fresh(.comments, account: driver.account, key: "t1_a", now: driver.now + 300))
        XCTAssertNil(driver.store.fresh(.comments, account: "t2_other", key: "t1_b", now: driver.now))

        // Forgetting a comment evicts the entity and leaves stub keys alone.
        let stub = try XCTUnwrap(thread.stubs.first?.data)
        driver.store.forget(["t1_b", stub["name"] as? String ?? ""], account: driver.account)
        XCTAssertNil(driver.store.fresh(.comments, account: driver.account, key: "t1_b", now: driver.now))
        XCTAssertNotNil(driver.key(of: stub))

        // The next read fetches the thread again all the same.
        _ = try read(trees, driver: &driver)
        XCTAssertEqual(driver.rounds.last?.last?.operation, "PostComments")
    }

    // MARK: - Single thread

    /// A chain `a > b > c > d > e` with the focus on `d`: side branches and
    /// the rest of the thread follow the chain block, as on Android.
    private var focusTrees: [[String: Any]] {
        [
            CommentTrees.comment("t1_a", depth: 0), CommentTrees.comment("t1_b", parent: "t1_a", depth: 1),
            CommentTrees.comment("t1_c", parent: "t1_b", depth: 2), CommentTrees.comment("t1_d", parent: "t1_c", depth: 3),
            // Replies that come inline under the focus are kept as they are.
            CommentTrees.comment("t1_e", parent: "t1_d", depth: 4),
            CommentTrees.more(parent: "t1_e", depth: 5, count: 2, cursor: "commenttree:x,::5:d1:t1_e"),
            // Side-branch stubs of the chain, and the rest of the thread.
            CommentTrees.more(parent: "t1_c", depth: 3, count: 1, cursor: "commenttree:x,::3:ex:c"),
            CommentTrees.more(parent: "t1_a", depth: 1, count: 5, cursor: "commenttree:x,::1:ex:a"),
            CommentTrees.comment("t1_other", depth: 0), CommentTrees.comment("t1_other2", parent: "t1_other", depth: 1),
            CommentTrees.more(depth: 0, count: 50, cursor: "commenttree:x,::0:ex:tail"),
        ]
    }

    func testFocusKeepsTheNearestAncestorsAndRenumbers() throws {
        for (context, ids, top) in [("3", ["a", "b", "c", "d", "e"], post), (nil, ["a", "b", "c", "d", "e"], post),
                                    ("8", ["a", "b", "c", "d", "e"], post), ("2", ["b", "c", "d", "e"], "t1_a"),
                                    ("1", ["c", "d", "e"], "t1_b"), ("0", ["d", "e"], "t1_c")] as [(String?, [String], String)] {
            var driver = CommentsDriver()
            let thread = try read(focusTrees, path: "/comments/post1/_/d.json", query: context.map { ["context": $0] } ?? [:],
                                  driver: &driver)
            thread.checkShape(post: post, renumbered: true, at: "context=\(context ?? "none")")
            XCTAssertEqual(driver.rounds.count, 1, "no reply stub on the focus: no second round")
            XCTAssertEqual(thread.commentIDs, ids, "context=\(context ?? "none")")
            XCTAssertEqual(thread.comments.map(\.nesting), Array(0..<ids.count))
            // The top ancestor shown keeps its real parent.
            XCTAssertEqual(thread.comments.first?.data["parent_id"] as? String, top)
            // Only the stub inside the focused subtree is kept, with a key at its renumbered depth.
            XCTAssertEqual(thread.stubs.count, 1)
            let stub = try XCTUnwrap(thread.stubs.first)
            XCTAssertEqual(stub.data["parent_id"] as? String, "t1_e")
            XCTAssertEqual(stub.nesting, ids.count)
            let key = try XCTUnwrap(driver.key(of: stub.data))
            XCTAssertEqual(key.depth, ids.count)
            XCTAssertEqual(key.cursor, "commenttree:x,::5:d1:t1_e")
            XCTAssertEqual(driver.store.count(.keys), 1, "dropped stubs get no key")
        }
    }

    func testFocusThatIsNotInTheReplyDeclinesNotFound() {
        var driver = CommentsDriver()
        let output = driver.run(path: "/comments/post1/_/zzz.json", respond: CommentTrees.respond(focusTrees))
        XCTAssertEqual(output.kind, "decline")
        XCTAssertEqual(output.code, "not-found")
        XCTAssertEqual(driver.store.count(.keys), 0)

        // A reply-less tombstone that isn't entry 0 can't be matched: its ID can't be recovered.
        let deeper = [CommentTrees.comment("t1_a", depth: 0), CommentTrees.deleted(parent: "t1_a", depth: 1),
                      CommentTrees.comment("t1_other", depth: 0)]
        XCTAssertEqual(driver.run(path: "/comments/post1/_/zzz.json", respond: CommentTrees.respond(deeper)).code, "not-found")
        // Nor is one at entry 0 that isn't at depth 0, or an empty reply.
        let nested = [CommentTrees.deleted(parent: "t1_up", depth: 1)]
        XCTAssertEqual(driver.run(path: "/comments/post1/_/zzz.json", respond: CommentTrees.respond(nested)).code, "failed",
                       "its parent isn't in the reply at all")
        XCTAssertEqual(driver.run(path: "/comments/post1/_/zzz.json", respond: CommentTrees.respond([])).code, "not-found")
    }

    /// Focused tombstones: a deleted one with replies is found by its
    /// recovered ID; a reply-less one is kept when it's the focus.
    func testFocusedTombstones() throws {
        // A deleted focus with replies, under a live parent.
        let withReplies = [CommentTrees.comment("t1_a", depth: 0), CommentTrees.deleted(parent: "t1_a", depth: 1),
                           CommentTrees.comment("t1_child", parent: "t1_del", depth: 2), CommentTrees.comment("t1_other", depth: 0)]
        var thread = try read(withReplies, path: "/comments/post1/_/del.json")
        XCTAssertEqual(thread.commentIDs, ["a", "del", "child"])
        XCTAssertEqual(thread.byID["del"]?["body"] as? String, "[deleted]")

        // A removed comment keeps its `id`: focused and reply-less, it's still shown.
        let removedFocus = [CommentTrees.removed("t1_rem", depth: 0), CommentTrees.comment("t1_other", depth: 0)]
        thread = try read(removedFocus, path: "/comments/post1/_/rem.json")
        XCTAssertEqual(thread.commentIDs, ["rem"])
        XCTAssertEqual(thread.byID["rem"]?["body"] as? String, "[removed]")
        XCTAssertEqual(thread.byID["rem"]?["removed_by_category"] as? String, "moderator")
        XCTAssertEqual(thread.byID["rem"]?["replies"] as? String, "")

        // The same tombstones in a plain thread read are left out.
        thread = try read(removedFocus)
        XCTAssertEqual(thread.commentIDs, ["other"])

        // A reply-less deleted comment first and at depth 0 is the focus by
        // position, unless another entry is the requested comment.
        let positional = [CommentTrees.deleted(depth: 0), CommentTrees.comment("t1_other", depth: 0)]
        thread = try read(positional, path: "/comments/post1/_/wanted.json")
        XCTAssertEqual(thread.commentIDs, ["wanted"])
        thread = try read(positional, path: "/comments/post1/_/other.json")
        XCTAssertEqual(thread.commentIDs, ["other"])
    }

    /// The focus's reply stub is replaced by its replies, loaded in round 2.
    func testFocusReplyStubIsLoadedInRoundTwo() throws {
        let trees = [
            CommentTrees.comment("t1_a", depth: 0), CommentTrees.comment("t1_b", parent: "t1_a", depth: 1),
            CommentTrees.comment("t1_c", parent: "t1_b", depth: 2),
            CommentTrees.more(parent: "t1_c", depth: 3, count: 3, cursor: "commenttree:x,::3:d1:t1_c"),
            CommentTrees.more(parent: "t1_a", depth: 1, count: 5, cursor: "commenttree:x,::1:ex:a"),
            CommentTrees.comment("t1_other", depth: 0),
        ]
        // Load-more depths restart at 0 below the stub.
        let replies = [
            CommentTrees.comment("t1_r1", parent: "t1_c", depth: 0), CommentTrees.comment("t1_r2", parent: "t1_r1", depth: 1),
            CommentTrees.more(parent: "t1_r2", depth: 2, count: 4, cursor: "commenttree:x,::5:d1:t1_r2"),
            CommentTrees.comment("t1_r3", parent: "t1_c", depth: 0),
        ]
        var driver = CommentsDriver()
        let output = driver.run(path: "/comments/post1/_/c.json", query: ["context": "1", "sort": "qa"]) { step in
            if step.operation == "PostInfoById" { return CommentTrees.postReply() }
            return CommentTrees.reply(step.variables["after"] == nil ? trees : replies)
        }
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PostInfoById", "PostComments"], ["PostComments"]])
        XCTAssertEqual(driver.rounds[1][0].id, "2-1")
        XCTAssertTrue(PostComparison.same(driver.rounds[1][0].variables, [
            "id": post, "sortType": "QA", "after": "commenttree:x,::3:d1:t1_c", "count": 200, "maxDepth": 10,
            "includePremiumAvatarTreatment": false, "includeConsistencyToken": false, "includeCommentsHtmlField": false,
        ] as [String: Any]), "\(driver.rounds[1][0].variables)")

        let thread = try CommentThread(thread: output.replyBody)
        thread.checkShape(post: post, renumbered: true, at: "focus with replies")
        XCTAssertEqual(thread.items.map(\.kind), ["t1", "t1", "t1", "t1", "more", "t1"])
        XCTAssertEqual(thread.items.map(\.nesting), [0, 1, 2, 3, 4, 2])
        XCTAssertEqual(thread.commentIDs, ["b", "c", "r1", "r2", "r3"])
        // The stub inside the loaded replies stores its renumbered depth.
        let key = try XCTUnwrap(driver.key(of: try XCTUnwrap(thread.stubs.first?.data)))
        XCTAssertEqual(key.depth, 4)
        XCTAssertEqual(key.parent, "t1_r2")
        XCTAssertEqual(key.sort, "QA")
        XCTAssertEqual(driver.store.count(.keys), 1)
    }

    /// When the load-more fails, the thread goes out with the reply stub kept
    /// (the safe partial reply `spec/transport.md` names), so Apollo can load
    /// the replies through `morechildren`.
    func testFailedFocusLoadMoreKeepsTheStub() throws {
        let trees = [CommentTrees.comment("t1_a", depth: 0),
                     CommentTrees.more(parent: "t1_a", depth: 1, count: 3, cursor: "commenttree:x,::1:d1:t1_a"),
                     CommentTrees.comment("t1_other", depth: 0)]
        let orphan = CommentTrees.reply([CommentTrees.comment("t1_r", parent: "t1_elsewhere", depth: 0)])
        let underPost = CommentTrees.reply([CommentTrees.comment("t1_r", depth: 0)])
        let failures: [StepReply] = [
            StepReply(status: 500, body: Data()), StepReply(status: 429, body: Data()), StepReply(status: 0, body: Data()),
            StepReply(status: 403, body: Data()), .json(["errors": [["message": "boom"]]]),
            .json(["errors": [["message": "PersistedQueryNotFound"]]]), .json(["data": ["postInfoById": NSNull()]]),
            .json(["data": ["postInfoById": ["commentForest": NSNull()]]]), StepReply(status: 200, body: Data("nope".utf8)),
            orphan, underPost,
        ]
        for (index, failure) in failures.enumerated() {
            var driver = CommentsDriver()
            let output = driver.run(path: "/comments/post1/_/a.json") { step in
                step.variables["after"] == nil ? CommentTrees.respond(trees)(step) : failure
            }
            XCTAssertEqual(output.kind, "reply", "failure \(index): \(output)")
            XCTAssertEqual(driver.rounds.count, 2, "failure \(index)")
            let thread = try CommentThread(thread: output.replyBody)
            thread.checkShape(post: post, renumbered: true, at: "failure \(index)")
            XCTAssertEqual(thread.items.map(\.kind), ["t1", "more"], "failure \(index)")
            let stub = try XCTUnwrap(thread.stubs.first?.data)
            XCTAssertEqual(stub["count"] as? Int, 3)
            XCTAssertEqual(stub["parent_id"] as? String, "t1_a")
            XCTAssertEqual(driver.key(of: stub)?.cursor, "commenttree:x,::1:d1:t1_a")
        }
    }

    /// A 401 on the load-more is retried once with a new token, like any
    /// step; a second 401 leaves the stub.
    func testFocusLoadMore401() throws {
        let trees = [CommentTrees.comment("t1_a", depth: 0),
                     CommentTrees.more(parent: "t1_a", depth: 1, count: 1, cursor: "commenttree:x,::1:d1:t1_a")]
        let replies = [CommentTrees.comment("t1_r", parent: "t1_a", depth: 0)]
        var driver = CommentsDriver()
        var output = driver.run(path: "/comments/post1/_/a.json") { step in
            if step.variables["after"] == nil { return CommentTrees.respond(trees)(step) }
            return step.retry ? CommentTrees.reply(replies) : StepReply(status: 401, body: Data())
        }
        XCTAssertEqual(driver.rounds.count, 3)
        XCTAssertEqual(driver.rounds[2].map(\.id), ["2-1"])
        XCTAssertEqual(driver.rounds[2].map(\.retry), [true])
        XCTAssertEqual(try CommentThread(thread: output.replyBody).commentIDs, ["a", "r"])

        output = driver.run(path: "/comments/post1/_/a.json") { step in
            step.variables["after"] == nil ? CommentTrees.respond(trees)(step) : StepReply(status: 401, body: Data())
        }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.count, 3)
        XCTAssertEqual(try CommentThread(thread: output.replyBody).items.map(\.kind), ["t1", "more"])
    }

    /// A load-more step the tweak hands back no response for counts as
    /// failed, like any step: the stub stays.
    func testMissingLoadMoreResponseKeepsTheStub() throws {
        let trees = [CommentTrees.comment("t1_a", depth: 0),
                     CommentTrees.more(parent: "t1_a", depth: 1, count: 1, cursor: "commenttree:x,::1:d1:t1_a")]
        let driver = CommentsDriver()
        var input = driver.input(path: "/comments/post1/_/a.json")
        let first = driver.engine.run(input as NSDictionary).dictionary
        input["state"] = first["state"]
        input["responses"] = (first["steps"] as! [NSDictionary]).map(Driver.parse).map { step -> NSDictionary in
            let reply = CommentTrees.respond(trees)(step)
            return ["id": step.id, "status": NSNumber(value: reply.status), "headers": reply.headers, "body": reply.body]
        }
        let second = driver.engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(second.kind, "steps")
        XCTAssertEqual((second["steps"] as? [NSDictionary])?.count, 1)

        input["state"] = second["state"]
        input["responses"] = [NSDictionary]()
        let last = driver.engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(last.kind, "reply", "\(last)")
        XCTAssertEqual(try CommentThread(thread: last.replyBody).items.map(\.kind), ["t1", "more"])

        // A required step without a response still fails the request.
        input["state"] = first["state"]
        XCTAssertEqual(driver.engine.run(input as NSDictionary).dictionary.code, "failed")
    }

    /// A load-more that returns nothing (the replies were deleted meanwhile) removes the stub.
    func testEmptyFocusLoadMoreRemovesTheStub() throws {
        let trees = [CommentTrees.comment("t1_a", depth: 0),
                     CommentTrees.more(parent: "t1_a", depth: 1, count: 1, cursor: "commenttree:x,::1:d1:t1_a")]
        var driver = CommentsDriver()
        let output = driver.run(path: "/comments/post1/_/a.json") { step in
            step.variables["after"] == nil ? CommentTrees.respond(trees)(step) : CommentTrees.reply([])
        }
        let thread = try CommentThread(thread: output.replyBody)
        XCTAssertEqual(thread.items.map(\.kind), ["t1"])
        XCTAssertEqual(thread.comments.first?.data["replies"] as? String, "")
        XCTAssertEqual(driver.store.count(.keys), 0)
    }

    /// The depth limit applies to the renumbered depths: the reply of a
    /// depth-9 focus (absolute depth 10) is shown, and with `context=8` its
    /// own reply lands on renumbered depth 10 and becomes a deep stub.
    func testDepthLimitAppliesAfterRenumbering() throws {
        var trees: [[String: Any]] = []
        for depth in 0...9 {
            trees.append(CommentTrees.comment("t1_c\(depth)", parent: depth == 0 ? nil : "t1_c\(depth - 1)", depth: depth))
        }
        trees.append(CommentTrees.more(parent: "t1_c9", depth: 10, count: 2, cursor: "commenttree:x,::10:d1:t1_c9"))
        let replies = [CommentTrees.comment("t1_r1", parent: "t1_c9", depth: 0), CommentTrees.comment("t1_r2", parent: "t1_r1", depth: 1),
                       CommentTrees.comment("t1_r3", parent: "t1_r2", depth: 2)]
        for (context, ids, deep) in [("3", ["c6", "c7", "c8", "c9", "r1", "r2", "r3"], 0),
                                     ("8", ["c1", "c2", "c3", "c4", "c5", "c6", "c7", "c8", "c9", "r1"], 1)] {
            var driver = CommentsDriver()
            let output = driver.run(path: "/comments/post1/_/c9.json", query: ["context": context]) { step in
                if step.operation == "PostInfoById" { return CommentTrees.postReply() }
                return CommentTrees.reply(step.variables["after"] == nil ? trees : replies)
            }
            let thread = try CommentThread(thread: output.replyBody)
            thread.checkShape(post: post, renumbered: true, at: "context=\(context)")
            XCTAssertEqual(thread.commentIDs, ids, context)
            XCTAssertEqual(thread.deepStubs.count, deep, context)
            if deep == 1 {
                XCTAssertEqual(thread.deepStubs.first?["parent_id"] as? String, "t1_r1")
                XCTAssertEqual(thread.byID["r1"]?["depth"] as? Int, 9)
            }
            XCTAssertEqual(driver.store.count(.keys), 0)
        }
    }

    // MARK: - Rounds

    /// A request already at 8 rounds can't send the load-more as a 9th: the
    /// engine declines `failed`.
    func testRoundCap() throws {
        let trees = [CommentTrees.comment("t1_a", depth: 0),
                     CommentTrees.more(parent: "t1_a", depth: 1, count: 1, cursor: "commenttree:x,::1:d1:t1_a")]
        let driver = CommentsDriver()
        var input = driver.input(path: "/comments/post1/_/a.json")
        let first = driver.engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(first.kind, "steps")
        var state = try XCTUnwrap(JSONSerialization.jsonObject(with: first["state"] as! Data) as? [String: Any])
        let responses: [NSDictionary] = (first["steps"] as! [NSDictionary]).map(Driver.parse).map { step in
            let reply = CommentTrees.respond(trees)(step)
            return ["id": step.id, "status": NSNumber(value: reply.status), "headers": reply.headers, "body": reply.body]
        }
        input["responses"] = responses

        // As round 7, the load-more still goes out, as round 8.
        state["round"] = Engine.maxRounds - 1
        input["state"] = try JSONSerialization.data(withJSONObject: state)
        let next = driver.engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(next.kind, "steps")
        XCTAssertEqual(((next["steps"] as? [NSDictionary])?.first)?["id"] as? String, "8-1")

        state["round"] = Engine.maxRounds
        input["state"] = try JSONSerialization.data(withJSONObject: state)
        let capped = driver.engine.run(input as NSDictionary).dictionary
        XCTAssertEqual(capped.code, "failed")
        XCTAssertTrue((capped["reason"] as? String)?.contains("rounds") ?? false)
    }

    /// The longest a single-thread read runs: both first calls retried after
    /// a 401, then the load-more, retried too. Four rounds.
    func testLongestSingleThreadRead() throws {
        let trees = [CommentTrees.comment("t1_a", depth: 0),
                     CommentTrees.more(parent: "t1_a", depth: 1, count: 1, cursor: "commenttree:x,::1:d1:t1_a")]
        var driver = CommentsDriver()
        let output = driver.run(path: "/comments/post1/_/a.json") { step in
            if !step.retry { return StepReply(status: 401, body: Data()) }
            if step.variables["after"] != nil { return CommentTrees.reply([CommentTrees.comment("t1_r", parent: "t1_a", depth: 0)]) }
            return CommentTrees.respond(trees)(step)
        }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.map { $0.map(\.id) }, [["1-1", "1-2"], ["1-1", "1-2"], ["3-1"], ["3-1"]])
        XCTAssertEqual(try CommentThread(thread: output.replyBody).commentIDs, ["a", "r"])
    }
}

/// The `PostComments` operation against the template and the captured
/// requests it's copied from.
final class CommentOperationTests: XCTestCase {
    func testPostCommentsMatchesItsTemplate() throws {
        let url = Fixture.root.deletingLastPathComponent()
            .appendingPathComponent("catalog/android-2026.46.0/PostComments.request.json")
        let template = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(template["operationName"] as? String, Operations.postComments.name)
        let hash = ((template["extensions"] as? [String: Any])?["persistedQuery"] as? [String: Any])?["sha256Hash"]
        XCTAssertEqual(hash as? String, Operations.postComments.hash)
        let variables = try XCTUnwrap(template["variables"] as? [String: Any])
        let body = Operations.postComments.body(setting: ["id": variables["id"]!, "sortType": variables["sortType"]!])
        XCTAssertTrue(PostComparison.same(body["variables"], variables))
        XCTAssertNotNil(Engine.operations["PostComments"])
        XCTAssertEqual(Operations.postComments.root, "postInfoById")
    }

    /// Each request form Houston sends equals a captured request, variable
    /// for variable: the thread (`count` unset and set), the focused read,
    /// a `morechildren` load-more, and the focused read's reply load-more.
    func testRequestFormsMatchCapturedRequests() throws {
        let forms: [(String, Int, [String])] = [
            ("post-detail-android/replay-android-web", 0, ["id", "sortType"]),
            ("count-check-android/replay-android-web", 0, ["id", "sortType", "count"]),
            ("count-check-android/replay-android-web", 2, ["id", "sortType", "count", "maxDepth", "focusedCommentContext", "numParents"]),
            ("post-detail-android/replay-android-web", 1, ["id", "sortType", "after"]),
            ("count-check-android/replay-android-web", 3, ["id", "sortType", "after", "count", "maxDepth"]),
        ]
        for (folder, index, set) in forms {
            let call = try Fixture(folder).calls[index]
            XCTAssertEqual(call.operation, "PostComments")
            var variables: [String: Any] = [:]
            for key in set { variables[key] = try XCTUnwrap(call.variables[key], "\(folder) \(index) \(key)") }
            let body = Operations.postComments.body(setting: variables)
            XCTAssertTrue(PostComparison.same(body["variables"], call.variables), "\(folder) call \(index + 1)")
            let hash = (body["extensions"] as? [String: Any]).flatMap { $0["persistedQuery"] as? [String: Any] }
            XCTAssertEqual(hash?["sha256Hash"] as? String, Operations.postComments.hash)
        }
    }
}
