// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The post renderer on its own, against legacy replies.
final class PostRendererTests: XCTestCase {
    private func renderer() -> PostRenderer {
        PostRenderer(store: Store(), account: "t2_account", now: 1_800_000_000)
    }

    /// Each `edge-*` scenario's post (the first listing of its
    /// `expected/comments-*.json`) rendered from its `PostInfoById` reply.
    func testEdgePosts() throws {
        var checked: [String] = []
        for name in Fixture.folders(prefix: "edge-") {
            let fixture = try Fixture(name)
            let nodes = fixture.postNodes("PostInfoById")
            for legacy in fixture.legacy where legacy.expectedFile.hasPrefix("expected/comments-") {
                let listings = try XCTUnwrap(legacy.expected as? [[String: Any]], legacy.expectedFile)
                let child = try XCTUnwrap(
                    ((listings.first?["data"] as? [String: Any])?["children"] as? [[String: Any]])?.first)
                let expected = try XCTUnwrap(child["data"] as? [String: Any])
                let id = "t3_" + (expected["id"] as! String)
                // Android scenarios have only PostComments, whose post node is partial.
                guard let node = nodes[id] else { continue }

                let rendered = try renderer().thing(node)
                XCTAssertEqual(rendered["kind"] as? String, "t3")
                var comparison = PostComparison(compareText: legacy.rawJSON, viewer: "houston_test_user")
                comparison.compare(try XCTUnwrap(rendered["data"] as? [String: Any]), expected,
                                   at: "\(name) \(legacy.expectedFile)")
                for mismatch in comparison.mismatches { XCTFail(mismatch) }
                checked.append(name)
            }
        }
        // Every iOS and replay edge scenario with a legacy thread has a post to check.
        XCTAssertGreaterThanOrEqual(Set(checked).count, 25, "checked: \(checked)")
    }

    /// A `ProfilePost` (`user-self/replay-desktop-web`, call 03) against the
    /// same post in the legacy submitted listing.
    func testProfilePost() throws {
        let fixture = try Fixture("user-self/replay-desktop-web")
        let nodes = fixture.postNodes("FeedPostDetailsByIds")
        let node = try XCTUnwrap(nodes.values.first { $0["__typename"] as? String == "ProfilePost" })
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.expectedFile.hasSuffix("-submitted.json") })
        let children = try XCTUnwrap(((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"]
            as? [[String: Any]])
        let id = String((node["id"] as! String).dropFirst(3))
        let expected = try XCTUnwrap(children.lazy.compactMap { $0["data"] as? [String: Any] }
            .first { $0["id"] as? String == id })

        let data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
        XCTAssertEqual(data["subreddit"] as? String, "u_houston_test_user")
        XCTAssertEqual(data["subreddit_type"] as? String, "user")
        XCTAssertEqual(data["permalink"] as? String, "/r/u_houston_test_user/comments/\(id)/_/")
        XCTAssertEqual(data["url"] as? String, "https://www.reddit.com/r/u_houston_test_user/comments/\(id)/_/")
        var comparison = PostComparison(compareText: legacy.rawJSON, viewer: "houston_test_user")
        comparison.compare(data, expected, at: fixture.name)
        for mismatch in comparison.mismatches { XCTFail(mismatch) }
    }

    func testUnknownTypeFails() {
        XCTAssertThrowsError(try renderer().thing(["__typename": "AdPost", "id": "t3_abc"]))
    }

    func testDeletedPostTakesStoredSubredditType() throws {
        let store = Store()
        store.put(.subreddits, account: "t2_account", key: "testsubreddit", value: ["type": "PRIVATE"],
                  now: 1_800_000_000)
        let node: [String: Any] = [
            "__typename": "DeletedSubredditPost", "id": "t3_abc", "title": "t", "permalink": NSNull(),
            "url": "https://www.reddit.com/r/TestSubreddit/comments/abc/t/", "createdAt": "2026-11-24T04:52:41.351000+0000",
            "editedAt": NSNull(), "commentCount": 0, "isSelfPost": true, "suggestedCommentSort": "BLANK",
            "subreddit": ["id": "t5_x", "name": "TestSubreddit", "modPermissions": NSNull()],
        ]
        let data = try XCTUnwrap(
            try PostRenderer(store: store, account: "t2_account", now: 1_800_000_010).thing(node)["data"] as? [String: Any])
        XCTAssertEqual(data["subreddit_type"] as? String, "private")
        // A null permalink falls back to the path of the URL.
        XCTAssertEqual(data["permalink"] as? String, "/r/TestSubreddit/comments/abc/t/")
        XCTAssertTrue(data["suggested_sort"] is NSNull)
        XCTAssertEqual(data["url"] as? String, "")
        XCTAssertEqual(data["created_utc"] as? Double, 1_795_495_961)

        // Another account's store doesn't answer.
        let other = try XCTUnwrap(
            try PostRenderer(store: store, account: "t2_other", now: 1_800_000_010).thing(node)["data"] as? [String: Any])
        XCTAssertEqual(other["subreddit_type"] as? String, "public")
    }

    func testFlairRichtextForms() {
        let list = #"[{"e":"emoji","a":":x:","u":"https://e/x"},{"e":"text","t":"hi"}]"#
        XCTAssertTrue(PostComparison.same(PostRenderer.flairRichtext(list),
                                          [["e": "emoji", "a": ":x:", "u": "https://e/x"], ["e": "text", "t": "hi"]]))
        let document = #"{"document":[{"c":[{"e":"text","t":"a","f":[[1,0,1]]}],"e":"par"}]}"#
        XCTAssertTrue(PostComparison.same(PostRenderer.flairRichtext(document), [["e": "text", "t": "a"]]))
        XCTAssertTrue(PostRenderer.flairRichtext(NSNull()).isEmpty)
        XCTAssertTrue(PostRenderer.flairRichtext("not json").isEmpty)
    }

    /// The comparison itself notices a wrong field.
    func testComparisonCatchesDifferences() throws {
        let fixture = try Fixture("edge-poll/replay-desktop-web")
        let node = try XCTUnwrap(fixture.postNodes("PostInfoById").values.first)
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.expectedFile.hasPrefix("expected/comments-") })
        let expected = try XCTUnwrap(
            (((legacy.expected as? [[String: Any]])?.first?["data"] as? [String: Any])?["children"]
                as? [[String: Any]])?.first?["data"] as? [String: Any])
        var data = try XCTUnwrap(try renderer().thing(node)["data"] as? [String: Any])
        data["title"] = "something else"
        data["locked"] = 1
        var comparison = PostComparison(compareText: true, viewer: "houston_test_user")
        comparison.compare(data, expected, at: "")
        XCTAssertEqual(comparison.mismatches.count, 2, "\(comparison.mismatches)")
    }
}

final class TimestampTests: XCTestCase {
    func testParsesGraphQLTimestamps() {
        XCTAssertEqual(Timestamp.legacySeconds("2026-11-24T04:47:09.150000+0000"), 1_795_495_629)
        XCTAssertEqual(Timestamp.milliseconds("2026-11-27T04:44:04.568000+0000"), 1_795_754_644_568)
        XCTAssertEqual(Timestamp.epochSeconds("1970-01-01T00:00:00Z"), 0)
        XCTAssertEqual(Timestamp.epochSeconds("1970-01-01T01:00:00+01:00"), 0)
        XCTAssertEqual(Timestamp.epochSeconds("2000-02-29T00:00:00-0100"), 951_786_000)
        XCTAssertNil(Timestamp.epochSeconds("2026-11-24"))
        XCTAssertNil(Timestamp.epochSeconds("2026-11-24T04:47:09.+0000"))
    }
}
