// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays each `api-info*` fixture through the entry point and compares the
/// reply with the fixture's legacy `/api/info.json` (or, for
/// `api-info-batch-size`, the legacy listing the IDs came from).
final class APIInfoFixtureTests: XCTestCase {
    /// Answers each step from the fixture's GraphQL replies:
    ///
    /// - a batch whose IDs equal a captured batch's gets that reply as is;
    /// - any other batch gets a reply put together from the captured batches'
    ///   post nodes, in the requested order, leaving out IDs no captured batch
    ///   returned (so Houston falls back to `PostInfoById` for them);
    /// - a `PostInfoById` gets the captured reply for that ID.
    private func respond(from fixture: Fixture) -> (EmittedStep) throws -> StepReply {
        let batchNodes = fixture.postNodes("FeedPostDetailsByIds")
        return { step in
            switch step.operation {
            case "FeedPostDetailsByIds":
                let ids = try XCTUnwrap(step.variables["ids"] as? [String])
                if let call = fixture.calls.first(where: {
                    $0.operation == "FeedPostDetailsByIds" && ($0.variables["ids"] as? [String]) == ids
                }) {
                    return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
                }
                let nodes = ids.compactMap { batchNodes[$0] }
                return .json(["data": ["postsInfoByIds": nodes]])
            case "PostInfoById":
                let id = try XCTUnwrap(step.variables["id"] as? String)
                let call = try XCTUnwrap(fixture.calls.first {
                    $0.operation == "PostInfoById" && $0.variables["id"] as? String == id
                }, "no PostInfoById reply for \(id) in \(fixture.name)")
                return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
            default:
                throw XCTSkip("unexpected operation \(step.operation)")
            }
        }
    }

    /// Runs the fixture's legacy request and checks the reply against `expected`.
    private func check(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Driver {
        let fixture = try Fixture(name)
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.path == "/api/info.json" })
        var driver = Driver()
        let output = try driver.run(query: legacy.query, respond: respond(from: fixture))
        XCTAssertEqual(output.kind, "reply", "\(name): \(output)", file: file, line: line)
        XCTAssertEqual(output["status"] as? NSNumber, 200, file: file, line: line)

        let actual = try XCTUnwrap(output.replyBody as? [String: Any])
        let expected = try XCTUnwrap(legacy.expected as? [String: Any])
        XCTAssertEqual(actual["kind"] as? String, "Listing", file: file, line: line)
        let actualData = try XCTUnwrap(actual["data"] as? [String: Any])
        XCTAssertTrue(actualData["after"] is NSNull, file: file, line: line)
        XCTAssertTrue(actualData["before"] is NSNull, file: file, line: line)

        let actualChildren = try XCTUnwrap(actualData["children"] as? [[String: Any]])
        let expectedChildren = try XCTUnwrap((expected["data"] as? [String: Any])?["children"] as? [[String: Any]])
        XCTAssertEqual(actualData["dist"] as? Int, actualChildren.count, file: file, line: line)
        XCTAssertEqual(actualChildren.map { ($0["data"] as? [String: Any])?["id"] as? String },
                       expectedChildren.map { ($0["data"] as? [String: Any])?["id"] as? String },
                       "\(name): children differ from legacy's, or their order does", file: file, line: line)

        var comparison = PostComparison(compareText: legacy.rawJSON, viewer: driver.username)
        for (actualChild, expectedChild) in zip(actualChildren, expectedChildren) {
            XCTAssertEqual(actualChild["kind"] as? String, "t3", file: file, line: line)
            comparison.compare(try XCTUnwrap(actualChild["data"] as? [String: Any]),
                               try XCTUnwrap(expectedChild["data"] as? [String: Any]), at: name)
        }
        for mismatch in comparison.mismatches { XCTFail(mismatch, file: file, line: line) }
        return driver
    }

    func testReplayDesktopWeb() throws {
        let driver = try check("api-info/replay-desktop-web")
        // One batch of 10, which the fixture captured, answers everything.
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["FeedPostDetailsByIds"]])
    }

    func testIOSCapture() throws {
        // Apollo asked for 9 posts in its own order; the captured batches hold
        // 8 of them, so the ninth comes from its PostInfoById.
        let driver = try check("api-info/ios-2026.46.0-2026-11-24")
        XCTAssertEqual(driver.rounds.count, 2)
        XCTAssertEqual(driver.rounds[0].map(\.operation), ["FeedPostDetailsByIds"])
        XCTAssertEqual(driver.rounds[1].map(\.operation), ["PostInfoById"])
        XCTAssertEqual(driver.rounds[1].first?.variables["id"] as? String, "t3_000000m")
    }

    func testDeletedRemovedVideoReplay() throws {
        // No batch was captured: the batch reply here holds no posts, so all
        // three come from PostInfoById, the deleted one included.
        let driver = try check("api-info-deleted-removed-video/replay-desktop-web")
        XCTAssertEqual(driver.rounds.last?.count, 3)
    }

    func testDeletedRemovedVideoIOS() throws {
        _ = try check("api-info-deleted-removed-video/ios-2026.46.0-2026-11-24")
    }

    /// `subreddit-lookup/replay-android-web`: legacy `?id=t5_…`
    /// (`expected/api-info-2.json`) from `SubredditsInfoByIds` (call 01),
    /// field by field as `spec/endpoints/api-info.md` "Subreddit IDs" lists.
    func testSubredditLookup() throws {
        let fixture = try Fixture("subreddit-lookup/replay-android-web")
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.expectedFile == "expected/api-info-2.json" })
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsInfoByIds" })
        var driver = Driver()
        let output = driver.run(query: legacy.query) { step in
            XCTAssertEqual(step.operation, "SubredditsInfoByIds")
            XCTAssertTrue(PostComparison.same(step.variables, call.variables), "\(step.variables)")
            return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
        }
        XCTAssertEqual(output.kind, "reply", "\(output)")
        XCTAssertEqual(driver.rounds.count, 1)

        let actualData = try XCTUnwrap((output.replyBody as? [String: Any])?["data"] as? [String: Any])
        XCTAssertTrue(actualData["after"] is NSNull)
        let actual = try XCTUnwrap(actualData["children"] as? [[String: Any]])
        let expected = try XCTUnwrap(((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"]
            as? [[String: Any]])
        XCTAssertEqual(actualData["dist"] as? Int, actual.count)
        XCTAssertEqual(actual.count, expected.count)

        // Equal to legacy's, colours included once legacy's lowercase is matched.
        let equalFields = ["name", "id", "display_name", "display_name_prefixed", "url", "icon_img",
                           "primary_color", "key_color", "subscribers", "user_is_subscriber"]
        // GraphQL's `styles.icon` by subreddit ID, which `community_icon` must equal exactly.
        var graphQLIcons: [String: Any] = [:]
        for node in (((call.body as? [String: Any])?["data"] as? [String: Any])?["subredditsInfoByIds"] as? [[String: Any]]) ?? [] {
            graphQLIcons[node["id"] as! String] = (node["styles"] as? [String: Any])?["icon"] ?? NSNull()
        }
        XCTAssertEqual(graphQLIcons.count, expected.count)
        for (actualChild, expectedChild) in zip(actual, expected) {
            XCTAssertEqual(actualChild["kind"] as? String, "t5")
            let a = try XCTUnwrap(actualChild["data"] as? [String: Any])
            let e = try XCTUnwrap(expectedChild["data"] as? [String: Any])
            let at = "\(fixture.name) \(e["name"] ?? "?")"
            // Partial: only the table's fields, nothing defaulted.
            XCTAssertEqual(Set(a.keys), Set(equalFields + ["community_icon"]), at)
            for field in equalFields {
                XCTAssertTrue(PostComparison.same(a[field], e[field]), "\(at) \(field): \(a[field] ?? "nil") vs \(e[field] ?? "nil")")
            }
            // GraphQL's URL unchanged (its query carries the image host's
            // signature), and the same image as legacy's: host and path equal.
            let ai = try XCTUnwrap(a["community_icon"] as? String), ei = try XCTUnwrap(e["community_icon"] as? String)
            let source = try XCTUnwrap(graphQLIcons[e["name"] as? String ?? ""], at)
            XCTAssertEqual(ai, source as? String ?? "", at)
            if ei.isEmpty {
                XCTAssertEqual(ai, "", at)
            } else {
                let au = try XCTUnwrap(URLComponents(string: ai)), eu = try XCTUnwrap(URLComponents(string: ei))
                XCTAssertEqual(au.host, eu.host, at)
                XCTAssertEqual(au.path, eu.path, at)
            }
        }
    }

    /// The `sr_name` form in the same fixture (`expected/api-info.json`) declines.
    func testSubredditLookupByNameDeclines() throws {
        let fixture = try Fixture("subreddit-lookup/replay-android-web")
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.expectedFile == "expected/api-info.json" })
        XCTAssertNotNil(legacy.query["sr_name"])
        var driver = Driver()
        let output = driver.run(query: legacy.query) { _ in XCTFail("no call expected"); return .json([:]) }
        XCTAssertEqual(output.code, "unsupported")
    }

    /// `subreddit-lookup-profile/replay-android-web`: two profile subreddits
    /// (`u_…`), which legacy answers (`expected/api-info-2.json`) but
    /// `SubredditsInfoByIds` returns as null, so the request declines.
    func testProfileSubredditsDecline() throws {
        let fixture = try Fixture("subreddit-lookup-profile/replay-android-web")
        let legacy = try XCTUnwrap(fixture.legacy.first { $0.expectedFile == "expected/api-info-2.json" })
        let call = try XCTUnwrap(fixture.calls.first { $0.operation == "SubredditsInfoByIds" })
        let expected = try XCTUnwrap(((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"]
            as? [[String: Any]])
        XCTAssertFalse(expected.isEmpty, "legacy answers the profiles")
        var driver = Driver()
        let output = driver.run(query: legacy.query) { step in
            XCTAssertEqual(step.operation, "SubredditsInfoByIds")
            XCTAssertTrue(PostComparison.same(step.variables, call.variables), "\(step.variables)")
            return StepReply(status: call.status, headers: call.headers, body: call.bodyData)
        }
        XCTAssertEqual(output.code, "unsupported", "\(output)")
        XCTAssertEqual(driver.rounds.count, 1)
    }

    func testBatchOf100() throws {
        let fixture = try Fixture("api-info-batch-size/replay-desktop-web")
        let batch = try XCTUnwrap(fixture.calls.first { ($0.variables["ids"] as? [String])?.count == 100 })
        let ids = batch.variables["ids"] as! [String]
        var driver = Driver()
        let output = try driver.run(query: ["id": ids.joined(separator: ","), "raw_json": "1"],
                                    respond: respond(from: fixture))
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(driver.rounds.count, 1)
        XCTAssertEqual(driver.rounds[0].first?.variables["ids"] as? [String], ids)

        let children = try XCTUnwrap(((output.replyBody as? [String: Any])?["data"] as? [String: Any])?["children"]
            as? [[String: Any]])
        XCTAssertEqual(children.map { ($0["data"] as! [String: Any])["id"] as? String }, ids.map { String($0.dropFirst(3)) })

        // The legacy listing the IDs came from holds the same posts.
        let legacy = try XCTUnwrap(fixture.legacy.first)
        let expectedChildren = try XCTUnwrap(((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"]
            as? [[String: Any]])
        var expectedByID: [String: [String: Any]] = [:]
        for child in expectedChildren {
            let data = child["data"] as! [String: Any]
            expectedByID[data["id"] as! String] = data
        }
        var comparison = PostComparison(compareText: legacy.rawJSON, viewer: driver.username)
        var compared = 0
        for child in children {
            let data = child["data"] as! [String: Any]
            guard let expected = expectedByID[data["id"] as! String] else { continue }
            comparison.compare(data, expected, at: fixture.name)
            compared += 1
        }
        XCTAssertGreaterThanOrEqual(compared, 90, "most of the batch should pair with the legacy listing")
        for mismatch in comparison.mismatches { XCTFail(mismatch) }
    }
}
