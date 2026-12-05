// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays the `following-feed` fixtures through `/best.json`. `FollowingFeed`
/// is close to legacy's front page, not the same, so the comparison is by
/// sets (`spec/endpoints/front-page.md` "Test notes"): the share of
/// `best.json`'s posts in the rendered pages is recorded, not asserted, and
/// the posts both hold are compared field by field.
final class FrontPageFixtureTests: XCTestCase {
    /// The posts `PostPreviewComponent` units wrap in a captured feed reply.
    private func previews(_ call: Fixture.Call) -> [String] {
        let data = (call.body as? [String: Any])?["data"] as? [String: Any]
        let elements = (data?["homeV3"] as? [String: Any])?["elements"] as? [String: Any]
        return ((elements?["edges"] as? [[String: Any]]) ?? []).compactMap { edge -> String? in
            let node = edge["node"] as? [String: Any]
            return node?["__typename"] as? String == "PostPreviewComponent" ? node?["id"] as? String : nil
        }
    }

    /// `following-feed/replay-desktop-web`: a first call of 5 posts, 2 ads
    /// and 2 previews, then 25 posts and 5 ads; legacy's `best.json` and
    /// `best-2.json`.
    func testReplayTwoPages() throws {
        let replay = try FeedReplay("following-feed/replay-desktop-web")
        let legacy = try XCTUnwrap(replay.fixture.legacy.first { $0.expectedFile == "expected/best.json" })
        XCTAssertEqual(legacy.path, "/best.json")
        let calls = replay.calls("FollowingFeed")
        let units = calls.map(FeedReplay.units)
        XCTAssertEqual(units.map(\.posts.count), [5, 25])
        XCTAssertEqual(units.map(\.ads.count), [2, 5])
        XCTAssertEqual(units[0].others, ["PostPreviewComponent", "PostPreviewComponent"])
        let picks = units.flatMap(\.posts)
        let previewed = previews(calls[0])
        XCTAssertEqual(previewed.count, 2)

        var driver = Driver()
        let first = try driver.run(path: legacy.path, query: legacy.query, respond: replay.respond)
        XCTAssertEqual(first.kind, "reply", "\(first)")
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["FollowingFeed"], ["FollowingFeed"], ["FeedPostDetailsByIds"]])
        XCTAssertTrue(replay.uncaptured.isEmpty)
        XCTAssertEqual(first.feedIDs, Array(picks.prefix(25)))
        XCTAssertEqual(first.feedAfter, picks[24])

        var next = legacy.query
        next["after"] = first.feedAfter
        let second = try driver.run(path: legacy.path, query: next, respond: replay.respond)
        XCTAssertEqual(second.feedIDs, Array(picks.dropFirst(25)), "the 5 leftovers")
        XCTAssertEqual(replay.uncaptured.map { $0.variables["after"] as? String }, [units[1].endCursor])

        // Ads and previews are dropped: never looked up, never rendered.
        let rendered = Set(first.feedIDs + second.feedIDs)
        let lookedUp = Set(replay.steps.filter { $0.operation == "FeedPostDetailsByIds" }
            .flatMap { $0.variables["ids"] as? [String] ?? [] })
        XCTAssertTrue(Set(units.flatMap(\.ads)).isDisjoint(with: rendered.union(lookedUp)))
        XCTAssertTrue(Set(previewed).isDisjoint(with: rendered.union(lookedUp)))

        let expected = FeedComparison.legacyPosts(replay.fixture, files: ["expected/best.json", "expected/best-2.json"])
        // The evidence for dropping previews: the posts they wrap are in
        // neither the capture's details calls nor legacy's front page.
        for id in previewed {
            XCTAssertNil(replay.nodes[id], id)
            XCTAssertNil(expected[id], id)
        }

        let shared = FeedComparison.compareShared(first.feedPosts + second.feedPosts, with: expected,
                                                  at: replay.fixture.name, viewer: driver.username)
        XCTAssertGreaterThan(shared, 0, "some posts are on both")
        // Recorded, not asserted: FollowingFeed's order and reach aren't best.json's.
        print("front page: \(shared) of legacy's \(expected.count) best.json posts are in the \(rendered.count) rendered")
    }

    /// `following-feed/ios-…`: the app's first page, 7 posts and 2 ads.
    func testIOSFirstPage() throws {
        let replay = try FeedReplay("following-feed/ios-2026.46.0-2026-11-24")
        let units = replay.calls("FollowingFeed").map(FeedReplay.units)
        XCTAssertEqual(units.map(\.posts.count), [7])
        XCTAssertEqual(units.map(\.ads.count), [2])
        var driver = Driver()
        let output = try driver.run(path: "/best.json", query: ["limit": "25", "raw_json": "1"], respond: replay.respond)
        XCTAssertEqual(output.feedIDs, units[0].posts)
        XCTAssertTrue(Set(units[0].ads).isDisjoint(with: output.feedIDs))
        XCTAssertEqual(driver.rounds.last?.first?.variables["ids"] as? [String], units[0].posts)
        // The capture stops after one call; Houston asked for the next from its cursor.
        XCTAssertEqual(replay.uncaptured.map { $0.variables["after"] as? String }, [units[0].endCursor])
    }

    /// The For You feed is never used for the front page.
    func testHomeFeedIsNotUsed() throws {
        XCTAssertNil(Engine.operations["HomeFeedSdui"])
        let replay = try FeedReplay("home-feed/replay-desktop-web")
        var driver = Driver()
        _ = try driver.run(path: "/best.json", query: ["limit": "25"], respond: replay.respond)
        XCTAssertEqual(replay.steps.map(\.operation), ["FollowingFeed"])
    }
}

/// `/best.json`'s request forms.
final class FrontPagePlannerTests: XCTestCase {
    private func decline(_ path: String, _ query: [String: String] = [:], method: String = "GET") -> NSDictionary {
        var driver = Driver()
        return driver.run(path: path, query: query, method: method) { _ in
            XCTFail("\(path) \(query): no call expected")
            return .json([:])
        }
    }

    func testRequest() throws {
        let feed = try FakeFeed(pages: [["t3_a1", "t3_a2"], ["t3_b1"]], root: "homeV3")
        var driver = Driver()
        let output = driver.run(path: "/best.json", query: ["limit": "2", "raw_json": "1"]) { feed.respond($0) }
        XCTAssertEqual(output.feedIDs, ["t3_a1", "t3_a2"])
        XCTAssertEqual(output.feedAfter, "t3_a2")
        let call = try XCTUnwrap(feed.feedCalls.first)
        XCTAssertEqual(call.operation, "FollowingFeed")
        XCTAssertEqual(call.variables["sort"] as? String, "BEST")
        XCTAssertNil(call.variables["subredditName"])
        XCTAssertNil(call.variables["time"])
        XCTAssertNil(call.variables["after"])
        XCTAssertNil(call.variables["distance"])
        XCTAssertEqual(call.variables["filterPosts"] as? [String], [])
        // The walk's own navigation session, never the fixture's placeholder
        // (`spec/endpoints/subreddit-listing.md` "The navigation session").
        let session = FeedSession.check(call)

        let next = driver.run(path: "/best.json", query: ["limit": "2", "after": "t3_a2"]) { feed.respond($0) }
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64("t3_a2")])
        XCTAssertEqual(next.feedIDs, ["t3_b1"])
        XCTAssertNil(next.feedAfter)
        XCTAssertEqual(feed.feedCalls.last?.navigationSession, session, "the walk's next page, the same session")
    }

    /// An empty first page with nothing after it is a real answer (no active
    /// subscriptions): an empty listing, `after: null`, after one round.
    func testNoActiveSubscriptions() throws {
        let feed = try FakeFeed(pages: [[]], root: "homeV3")
        var driver = Driver()
        let output = driver.run(path: "/best.json", query: ["limit": "25"]) { feed.respond($0) }
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(output["status"] as? NSNumber, 200)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["FollowingFeed"]])
        XCTAssertEqual((output.replyBody as? [String: Any])?["kind"] as? String, "Listing")
        XCTAssertEqual((output.feedData?["children"] as? [Any])?.count, 0)
        XCTAssertTrue(output.feedData?["after"] is NSNull)
        XCTAssertEqual(output.feedData?["dist"] as? Int, 0)
    }

    /// The shared algorithm: the units between posts are dropped, the
    /// leftovers start the next page.
    func testPaging() throws {
        let a = (1...5).map { "t3_a\($0)" }, b = (1...25).map { "t3_b\($0)" }
        let feed = try FakeFeed(pages: [a, b, ["t3_c1"]], root: "homeV3")
        feed.pages[""]?.units.insert(FeedFake.preview("t3_pv1"), at: 0)
        feed.pages[""]?.units.insert(FeedFake.ad("t3_ad1"), at: 2)
        feed.pages[""]?.units.append(FeedFake.recommendations)
        var driver = Driver()
        let first = driver.run(path: "/best.json", query: [:]) { feed.respond($0) }
        XCTAssertEqual(first.feedIDs, a + b.prefix(20))
        XCTAssertEqual(first.feedAfter, b[19])
        let second = driver.run(path: "/best.json", query: ["after": b[19]]) { feed.respond($0) }
        XCTAssertEqual(second.feedIDs, b.suffix(5) + ["t3_c1"])
        XCTAssertEqual(feed.detailCalls.flatMap { $0 }.filter { $0 == "t3_pv1" || $0 == "t3_ad1" }, [])
    }

    /// Apollo's other front-page sorts map to `FollowingFeed` only once a
    /// capture shows it takes them.
    func testOtherSortsDecline() {
        for path in ["/hot.json", "/new.json", "/top.json", "/rising.json", "/controversial.json"] {
            for query in [[:], ["limit": "25", "raw_json": "1"], ["t": "week"]] as [[String: String]] {
                let output = decline(path, query)
                XCTAssertEqual(output.kind, "decline", path)
                XCTAssertEqual(output.code, "unsupported", path)
            }
        }
        // Not front-page paths at all.
        for path in ["/.json", "/", "/best", "/best.json/", "/Best.json", "/random.json", "/api/best.json"] {
            XCTAssertFalse(FrontPage.handles(method: "GET", path: path), path)
            XCTAssertEqual(decline(path).code, "unsupported", path)
        }
        XCTAssertEqual(decline("/best.json", method: "POST").code, "unsupported")
    }

    func testParametersThatDecline() {
        let queries: [[String: String]] = [
            ["before": "t3_abc"], ["after": "t3_hz-1a2b"], ["after": ""], ["after": "t5_abc"], ["limit": "0"],
            ["limit": "many"], ["sort": "hot"], ["geo_filter": "US"], ["sr_detail": "1"],
        ]
        for query in queries {
            XCTAssertEqual(decline("/best.json", query).code, "unsupported", "\(query)")
        }
    }

    func testAcceptedParameters() throws {
        let feed = try FakeFeed(pages: [["t3_a1"]], root: "homeV3")
        var driver = Driver()
        let query = ["sort": "best", "raw_json": "1", "api_type": "json", "count": "25", "show": "all", "t": "day"]
        XCTAssertEqual(driver.run(path: "/best.json", query: query) { feed.respond($0) }.feedIDs, ["t3_a1"])
    }

    func testRootsThatDecline() {
        var driver = Driver()
        XCTAssertEqual(driver.run(path: "/best.json", query: [:]) { _ in .json(["data": ["homeV3": NSNull()]]) }.code,
                       "not-found")
        XCTAssertEqual(driver.run(path: "/best.json", query: [:]) { _ in .json(["data": ["homeV3": ["elements": NSNull()]]]) }.code,
                       "failed")
        XCTAssertEqual(driver.run(path: "/best.json", query: [:]) { _ in StepReply(status: 429, body: Data()) }.code,
                       "rate-limited")
    }
}
