// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays the `popular-feed` fixtures through `/r/popular/hot.json`.
/// Popular is ranked and moves quickly, so the replies are compared with
/// legacy's by overlap and the shared posts' fields, not by order
/// (`spec/endpoints/popular.md` "Test notes").
final class PopularFixtureTests: XCTestCase {
    private let path = "/r/popular/hot.json"

    /// Two pages from a capture's two feed calls: 25 posts out and 7 left
    /// over, then the leftovers and a call from the second reply's cursor.
    /// Returns both pages' posts.
    private func twoPages(_ replay: FeedReplay, _ driver: inout Driver, query: [String: String], ads: [Int],
                          file: StaticString = #filePath, line: UInt = #line) throws -> [[String: Any]] {
        let units = replay.calls("PopularFeedSdui").map(FeedReplay.units)
        XCTAssertEqual(units.map(\.posts.count), [7, 25], file: file, line: line)
        XCTAssertEqual(units.map(\.ads.count), ads, file: file, line: line)
        let picks = units.flatMap(\.posts)
        let adIDs = Set(units.flatMap(\.ads))

        let first = try driver.run(path: path, query: query, respond: replay.respond)
        XCTAssertEqual(first.kind, "reply", "\(first)", file: file, line: line)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["PopularFeedSdui"], ["PopularFeedSdui"], ["FeedPostDetailsByIds"]], file: file, line: line)
        XCTAssertNil(driver.rounds[0][0].variables["after"], file: file, line: line)
        XCTAssertEqual(driver.rounds[1][0].variables["after"] as? String, units[0].endCursor, file: file, line: line)
        XCTAssertEqual(driver.rounds[2][0].variables["ids"] as? [String], Array(picks.prefix(25)), file: file, line: line)
        XCTAssertTrue(replay.uncaptured.isEmpty, file: file, line: line)
        XCTAssertEqual(first.feedIDs, Array(picks.prefix(25)), file: file, line: line)
        XCTAssertEqual(first.feedAfter, picks[24], file: file, line: line)
        XCTAssertTrue(first.feedData?["before"] is NSNull, file: file, line: line)
        XCTAssertEqual(first.feedData?["dist"] as? Int, 25, file: file, line: line)

        var next = query
        next["after"] = first.feedAfter
        let second = try driver.run(path: path, query: next, respond: replay.respond)
        XCTAssertEqual(second.feedIDs, Array(picks.dropFirst(25)), "the 7 leftovers", file: file, line: line)
        XCTAssertEqual(replay.uncaptured.map { $0.variables["after"] as? String }, [units[1].endCursor],
                       "then on from the server's cursor", file: file, line: line)
        XCTAssertTrue(adIDs.isDisjoint(with: first.feedIDs + second.feedIDs), file: file, line: line)
        for step in replay.steps where step.operation == "FeedPostDetailsByIds" {
            XCTAssertTrue(adIDs.isDisjoint(with: step.variables["ids"] as? [String] ?? []), file: file, line: line)
        }
        return first.feedPosts + second.feedPosts
    }

    /// `popular-feed/replay-desktop-web`: 7 posts and 2 ads, then 25 and 5;
    /// legacy's two pages in `expected/r-popular-hot.json` and `-hot-2.json`.
    func testReplayTwoPages() throws {
        let replay = try FeedReplay("popular-feed/replay-desktop-web")
        let legacy = try XCTUnwrap(replay.fixture.legacy.first { $0.expectedFile == "expected/r-popular-hot.json" })
        XCTAssertEqual(legacy.path, path)
        var driver = Driver()
        let posts = try twoPages(replay, &driver, query: legacy.query, ads: [2, 5])

        let expected = FeedComparison.legacyPosts(replay.fixture, files: [
            "expected/r-popular-hot.json", "expected/r-popular-hot-2.json",
        ])
        XCTAssertEqual(expected.count, 50)
        let shared = FeedComparison.compareShared(posts, with: expected, at: replay.fixture.name, viewer: driver.username)
        XCTAssertGreaterThanOrEqual(shared, 10, "a good part of the 32 posts is on legacy's two pages")
    }

    /// `popular-feed/ios-…`: 7 posts and 2 ads, then 25 and 4. No legacy reply.
    func testIOSTwoPages() throws {
        let replay = try FeedReplay("popular-feed/ios-2026.46.0-2026-11-24")
        var driver = Driver()
        let posts = try twoPages(replay, &driver, query: ["limit": "25", "raw_json": "1"], ads: [2, 4])
        XCTAssertEqual(posts.count, 32)
        XCTAssertEqual(Set(posts.compactMap { $0["name"] as? String }).count, 32)
    }

    /// Legacy's own second request in the replay (`after` = the last post of
    /// legacy's first page, which no GraphQL reply holds): an `after` Houston
    /// didn't hand out becomes the cursor as its base64.
    func testAfterFromALegacyPage() throws {
        let replay = try FeedReplay("popular-feed/replay-desktop-web")
        let legacy = try XCTUnwrap(replay.fixture.legacy.first { $0.expectedFile == "expected/r-popular-hot-2.json" })
        let after = try XCTUnwrap(legacy.query["after"])
        XCTAssertNil(replay.nodes[after])
        var driver = Driver()
        let output = try driver.run(path: legacy.path, query: legacy.query, respond: replay.respond)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["PopularFeedSdui"]])
        XCTAssertEqual(driver.rounds[0][0].variables["after"] as? String, FeedFake.base64(after))
        // The capture has no reply for that cursor; the replay ends the feed there.
        XCTAssertEqual(replay.uncaptured.count, 1)
        XCTAssertEqual(output.feedIDs, [])
        XCTAssertNil(output.feedAfter)
    }
}

/// `/r/popular/hot.json`'s request forms.
final class PopularPlannerTests: XCTestCase {
    private func decline(_ path: String, _ query: [String: String] = [:], method: String = "GET") -> NSDictionary {
        var driver = Driver()
        return driver.run(path: path, query: query, method: method) { _ in
            XCTFail("\(path) \(query): no call expected")
            return .json([:])
        }
    }

    /// Legacy `hot` is the app's `BEST`; there's no subreddit and no range.
    func testRequest() throws {
        let feed = try FakeFeed(pages: [["t3_a1", "t3_a2"], ["t3_b1"]], root: "popularV3")
        var driver = Driver()
        let output = driver.run(path: "/r/popular/hot.json", query: ["limit": "2", "raw_json": "1", "t": "week"]) {
            feed.respond($0)
        }
        XCTAssertEqual(output.feedIDs, ["t3_a1", "t3_a2"])
        XCTAssertEqual(output.feedAfter, "t3_a2")
        let call = try XCTUnwrap(feed.feedCalls.first)
        XCTAssertEqual(call.operation, "PopularFeedSdui")
        XCTAssertEqual(call.variables["sort"] as? String, "BEST")
        XCTAssertNil(call.variables["subredditName"])
        XCTAssertNil(call.variables["time"])
        XCTAssertNil(call.variables["after"])
        XCTAssertNil(call.variables["distance"])
        // The walk's own navigation session, never the fixture's placeholder
        // (`spec/endpoints/subreddit-listing.md` "The navigation session").
        let session = FeedSession.check(call)

        // The name matches without regard to case, and it's the same walk.
        let next = driver.run(path: "/r/Popular/hot.json", query: ["limit": "2", "after": "t3_a2"]) { feed.respond($0) }
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64("t3_a2")])
        XCTAssertEqual(next.feedIDs, ["t3_b1"])
        XCTAssertNil(next.feedAfter)
        XCTAssertEqual(feed.feedCalls.last?.navigationSession, session, "the same walk, the same session")
    }

    /// The shared algorithm: leftovers, then the stored cursor.
    func testPaging() throws {
        let a = (1...7).map { "t3_a\($0)" }, b = (1...25).map { "t3_b\($0)" }
        let feed = try FakeFeed(pages: [a, b, ["t3_c1"]], root: "popularV3")
        var driver = Driver()
        let first = driver.run(path: "/r/popular/hot.json", query: [:]) { feed.respond($0) }
        XCTAssertEqual(first.feedIDs, a + b.prefix(18))
        XCTAssertEqual(first.feedAfter, b[17])
        let second = driver.run(path: "/r/popular/hot.json", query: ["after": b[17]]) { feed.respond($0) }
        XCTAssertEqual(second.feedIDs, b.suffix(7) + ["t3_c1"])
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64(a[6]), FeedFake.base64(b[24])])
    }

    /// r/popular's walk isn't a subreddit's: `/r/pics/hot.json` with the same
    /// `after` finds no leftovers.
    func testWalkIsItsOwn() throws {
        let a = (1...5).map { "t3_a\($0)" }
        let popular = try FakeFeed(pages: [a], root: "popularV3")
        let subreddit = try FakeFeed()
        subreddit.pages[FeedFake.base64(a[2])] = .init(units: [FeedFake.post("t3_z1")], endCursor: "", hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(driver.run(path: "/r/popular/hot.json", query: ["limit": "3"]) { popular.respond($0) }.feedAfter, a[2])
        let other = driver.run(path: "/r/pics/hot.json", query: ["limit": "3", "after": a[2]]) { subreddit.respond($0) }
        XCTAssertEqual(other.feedIDs, ["t3_z1"])
        let next = driver.run(path: "/r/popular/hot.json", query: ["limit": "3", "after": a[2]]) { popular.respond($0) }
        XCTAssertEqual(next.feedIDs, [a[3], a[4]])
    }

    /// Other sorts of r/popular, the path without a sort and a region filter
    /// haven't been captured.
    func testUncapturedFormsDecline() {
        for path in ["/r/popular/new.json", "/r/popular/top.json", "/r/popular/rising.json", "/r/popular/best.json",
                     "/r/popular/controversial.json", "/r/popular.json", "/r/POPULAR/top.json"] {
            for query in [[:], ["limit": "25", "raw_json": "1"], ["t": "day"]] as [[String: String]] {
                let output = decline(path, query)
                XCTAssertEqual(output.kind, "decline", path)
                XCTAssertEqual(output.code, "unsupported", path)
            }
        }
        let queries: [[String: String]] = [
            ["geo_filter": "US"], ["geo_filter": "GLOBAL"], ["geo_filter": ""],
            ["before": "t3_abc"], ["after": "t3_hz-1a2b"], ["after": "t1_abc"], ["limit": "0"], ["limit": "x"],
            ["sort": "new"], ["sr_detail": "1"],
        ]
        for query in queries {
            XCTAssertEqual(decline("/r/popular/hot.json", query).code, "unsupported", "\(query)")
        }
        XCTAssertEqual(decline("/r/popular/hot.json", method: "POST").code, "unsupported")
    }

    func testNullRootIsNotFound() {
        var driver = Driver()
        let output = driver.run(path: "/r/popular/hot.json", query: [:]) { _ in .json(["data": ["popularV3": NSNull()]]) }
        XCTAssertEqual(output.code, "not-found")
        // A subreddit feed's root isn't this operation's.
        let wrong = driver.run(path: "/r/popular/hot.json", query: [:]) { _ in
            FeedFake.reply(root: "subredditV3", units: [FeedFake.post("t3_a")], endCursor: "", hasNextPage: false)
        }
        XCTAssertEqual(wrong.code, "failed")
    }

    /// A `sort` that repeats the path's, and the parameters every request
    /// carries, change nothing.
    func testAcceptedParameters() throws {
        let feed = try FakeFeed(pages: [["t3_a1"]], root: "popularV3")
        var driver = Driver()
        let query = ["sort": "hot", "raw_json": "1", "api_type": "json", "count": "25", "show": "all", "limit": "10"]
        XCTAssertEqual(driver.run(path: "/r/popular/hot.json", query: query) { feed.respond($0) }.feedIDs, ["t3_a1"])
    }
}
