// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// How `/r/<sub>/<sort>.json` reads its request
/// (`spec/endpoints/subreddit-listing.md` "Request"): the sort and range
/// mapping, the parameters, and everything that declines.
final class SubredditListingPlannerTests: XCTestCase {
    /// The first step of a request, without answering it.
    private func firstStep(_ path: String, _ query: [String: String] = [:], file: StaticString = #filePath,
                           line: UInt = #line) throws -> EmittedStep {
        let output = Engine(store: Store()).run(Driver().input(path: path, query: query) as NSDictionary).dictionary
        XCTAssertEqual(output.kind, "steps", "\(path) \(query): \(output)", file: file, line: line)
        let steps = try XCTUnwrap(output["steps"] as? [NSDictionary], file: file, line: line)
        XCTAssertEqual(steps.count, 1, file: file, line: line)
        return Driver.parse(steps[0])
    }

    private func decline(_ path: String, _ query: [String: String] = [:], method: String = "GET") -> NSDictionary {
        var driver = Driver()
        return driver.run(path: path, query: query, method: method) { _ in
            XCTFail("\(path) \(query): no call expected")
            return .json([:])
        }
    }

    // MARK: - Sort and range

    func testSortAndRangeMapping() throws {
        let cases: [(path: String, query: [String: String], sort: String, time: String?)] = [
            ("/r/pics/best.json", [:], "BEST", nil),
            // No sort is BEST.
            ("/r/pics.json", [:], "BEST", nil),
            ("/r/pics/hot.json", [:], "HOT", "ALL"),
            ("/r/pics/new.json", [:], "NEW", "ALL"),
            ("/r/pics/top.json", ["t": "hour"], "TOP", "HOUR"),
            ("/r/pics/top.json", ["t": "day"], "TOP", "DAY"),
            ("/r/pics/top.json", ["t": "week"], "TOP", "WEEK"),
            ("/r/pics/top.json", ["t": "month"], "TOP", "MONTH"),
            ("/r/pics/top.json", ["t": "year"], "TOP", "YEAR"),
            ("/r/pics/top.json", ["t": "all"], "TOP", "ALL"),
            // `top` without `t` is the day.
            ("/r/pics/top.json", [:], "TOP", "DAY"),
            // `t` only means something to `top`.
            ("/r/pics/best.json", ["t": "week"], "BEST", nil),
            ("/r/pics/hot.json", ["t": "week"], "HOT", "ALL"),
            ("/r/pics/new.json", ["t": "nonsense"], "NEW", "ALL"),
        ]
        for testCase in cases {
            let step = try firstStep(testCase.path, testCase.query)
            let at = "\(testCase.path) \(testCase.query)"
            XCTAssertEqual(step.operation, "SubredditFeedSdui", at)
            XCTAssertEqual(step.variables["subredditName"] as? String, "pics", at)
            XCTAssertEqual(step.variables["sort"] as? String, testCase.sort, at)
            XCTAssertEqual(step.variables["time"] as? String, testCase.time, at)
            XCTAssertEqual(step.variables.keys.contains("time"), testCase.time != nil, at)
            // A first page: no cursor, and never a top-level `distance`.
            XCTAssertNil(step.variables["after"], at)
            XCTAssertNil(step.variables["distance"], at)
            XCTAssertEqual((step.variables["feedContextInput"] as? [String: Any])?["filterPosts"] as? [String], [], at)
        }
    }

    /// The subreddit goes out as Apollo sent it; the fixed segments match
    /// case-sensitively.
    func testSubredditNameAndPathCase() throws {
        XCTAssertEqual(try firstStep("/r/AskReddit/hot.json").variables["subredditName"] as? String, "AskReddit")
        XCTAssertEqual(try firstStep("/r/a_b_1/new.json").variables["subredditName"] as? String, "a_b_1")
        for path in ["/R/pics/hot.json", "/r/pics/HOT.json", "/r/pics/hot.JSON", "/r/pics/Hot.json"] {
            XCTAssertEqual(decline(path).code, "unsupported", path)
        }
    }

    /// `after` becomes the cursor: the base64 of the fullname.
    func testAfterIsEncoded() throws {
        let step = try firstStep("/r/pics/hot.json", ["after": "t3_000000q", "limit": "25"])
        XCTAssertEqual(step.variables["after"] as? String, "dDNfMDAwMDAwcQ==")
        XCTAssertEqual(step.variables["sort"] as? String, "HOT")
    }

    // MARK: - Parameters

    /// `count` and `show` are ignored, `raw_json` and `api_type` come with
    /// every request, and a `sort` that repeats the path's changes nothing.
    /// Each request starts a walk, so only the navigation session differs.
    func testParametersThatChangeNothing() throws {
        let plain = try firstStep("/r/pics/top.json", ["t": "week"])
        let queries: [[String: String]] = [
            ["t": "week", "count": "50"],
            ["t": "week", "show": "all"],
            ["t": "week", "raw_json": "1", "api_type": "json"],
            ["t": "week", "sort": "top"],
            ["t": "week", "limit": "100", "count": "25", "show": "all", "raw_json": "1", "api_type": "json", "sort": "top"],
        ]
        for query in queries {
            let step = try firstStep("/r/pics/top.json", query)
            let session = FeedSession.check(step)
            XCTAssertTrue(PostComparison.same(step.variables, plain.variables(navigationSession: session)), "\(query)")
        }
    }

    func testParametersThatDecline() {
        let queries: [[String: String]] = [
            // Paging backwards.
            ["before": "t3_abc"],
            ["before": ""],
            ["before": "t3_abc", "after": "t3_abd"],
            // An `after` that isn't a plain post fullname, a stored token's form included.
            ["after": ""],
            ["after": "abc"],
            ["after": "t1_abc"],
            ["after": "t5_abc"],
            ["after": "t3_"],
            ["after": "t3_ABC"],
            ["after": "t3_hz-1a2b"],
            ["after": "t3_abc,t3_abd"],
            ["after": " t3_abc"],
            ["after": "dDNfMDAwMDAwcQ=="],
            // A `limit` that isn't a positive number.
            ["limit": ""],
            ["limit": "0"],
            ["limit": "-5"],
            ["limit": "ten"],
            ["limit": "2.5"],
            ["limit": " 25"],
            ["limit": "+25"],
            // A `sort` that doesn't repeat the path's.
            ["sort": "new"],
            ["sort": ""],
            ["sort": "HOT"],
            // Parameters the spec doesn't name may change the reply.
            ["sr_detail": "1"],
            ["geo_filter": "US"],
            ["include_over_18": "on"],
            ["q": "cats"],
            ["id": "t3_abc"],
        ]
        for query in queries {
            let output = decline("/r/pics/hot.json", query)
            XCTAssertEqual(output.kind, "decline", "\(query)")
            XCTAssertEqual(output.code, "unsupported", "\(query)")
        }
        // A range `top` doesn't have.
        for range in ["", "decade", "WEEK", "weeks"] {
            XCTAssertEqual(decline("/r/pics/top.json", ["t": range]).code, "unsupported", range)
        }
        // A `sort` parameter on the path without a sort has nothing to repeat.
        XCTAssertEqual(decline("/r/pics.json", ["sort": "best"]).code, "unsupported")
        XCTAssertEqual(decline("/r/pics.json", ["sort": "new"]).code, "unsupported")
    }

    /// A very large `limit` is still just 100.
    func testHugeLimit() throws {
        let feed = try FakeFeed(pages: [(1...130).map { "t3_p\($0)" }])
        var driver = Driver()
        let output = driver.run(path: "/r/pics/hot.json", query: ["limit": "99999999999999999999999999"]) {
            feed.respond($0)
        }
        XCTAssertEqual(output.feedIDs.count, 100)
    }

    // MARK: - Sorts and subreddits that decline

    func testUncapturedSortsDecline() {
        for sort in ["rising", "controversial"] {
            for query in [[:], ["t": "week"], ["limit": "25", "raw_json": "1"]] as [[String: String]] {
                let output = decline("/r/pics/\(sort).json", query)
                XCTAssertEqual(output.code, "unsupported", "\(sort) \(query)")
                XCTAssertTrue((output["reason"] as? String)?.contains(sort) ?? false)
            }
        }
    }

    func testAllAndMultiredditsDecline() {
        let paths = [
            "/r/all/hot.json", "/r/all.json", "/r/ALL/new.json", "/r/All/top.json", "/r/all/best.json",
            "/r/pics+funny/hot.json", "/r/pics+funny.json", "/r/a+b+c/new.json",
            // Not a subreddit's name.
            "/r/u_some-user/hot.json", "/r/pics.gifs/hot.json", "/r/pi cs/hot.json", "/r/pics-all/hot.json",
        ]
        for path in paths {
            XCTAssertEqual(decline(path, ["limit": "25", "raw_json": "1"]).code, "unsupported", path)
        }
    }

    /// Paths this endpoint doesn't claim, so another endpoint may: they fall
    /// through to the engine's `unsupported`.
    func testPathsThatAreNotListings() {
        let paths = [
            "/r/pics/search.json", "/r/pics/random.json", "/r/pics/wiki.json", "/r/pics/comments.json",
            "/r/pics/comments/abc.json", "/r/pics/hot.json/", "/r/pics/hot", "/r/pics/", "/r/pics", "/r/.json",
            "/r//hot.json", "/r/pics/hot/week.json", "/pics/hot.json", "r/pics/hot.json", "/r/pics/.json",
            "/user/pics/hot.json",
        ]
        for path in paths {
            XCTAssertFalse(SubredditListing.handles(method: "GET", path: path), path)
            XCTAssertFalse(Popular.handles(method: "GET", path: path), path)
            XCTAssertFalse(FrontPage.handles(method: "GET", path: path), path)
        }
        // Only GET.
        for method in ["POST", "PUT", "DELETE"] {
            XCTAssertFalse(SubredditListing.handles(method: method, path: "/r/pics/hot.json"))
            XCTAssertEqual(decline("/r/pics/hot.json", method: method).code, "unsupported")
        }
        XCTAssertEqual(decline("/r/pics/random.json").code, "unsupported")
    }

    /// Each path belongs to one endpoint.
    func testRouting() {
        let paths: [(String, String?)] = [
            ("/r/pics/hot.json", "subreddit-listing"), ("/r/pics.json", "subreddit-listing"),
            ("/r/pics/rising.json", "subreddit-listing"), ("/r/all/hot.json", "subreddit-listing"),
            ("/r/about.json", "subreddit-listing"),
            ("/r/pics/about.json", "subreddit-about"), ("/r/popular/about.json", "subreddit-about"),
            ("/r/popular/hot.json", "popular"), ("/r/Popular/new.json", "popular"), ("/r/popular.json", "popular"),
            ("/best.json", "front-page"), ("/hot.json", "front-page"),
            ("/api/info.json", "api-info"),
            ("/.json", nil), ("/r/pics/search.json", nil),
        ]
        for (path, name) in paths {
            let claiming = Engine.endpoints.filter { $0.handles(method: "GET", path: path) }.map { $0.name }
            XCTAssertEqual(claiming, name.map { [$0] } ?? [], path)
        }
    }

    // MARK: - Walks

    /// A feed is the subreddit, the sort and the range: leftovers of one
    /// never start another's page, and the subreddit's case doesn't matter.
    func testWalksAreKeptApart() throws {
        let a = (1...5).map { "t3_a\($0)" }
        let feed = try FakeFeed(pages: [a])
        // What a request gets when no leftovers are stored for it.
        feed.pages[FeedFake.base64(a[2])] = .init(units: [FeedFake.post("t3_z1")], endCursor: "", hasNextPage: false)
        let store = Store()
        var driver = Driver(store: store)
        func page(_ path: String, _ query: [String: String]) -> [String] {
            driver.run(path: path, query: query) { feed.respond($0) }.feedIDs
        }

        XCTAssertEqual(page("/r/pics/top.json", ["limit": "3", "t": "week"]), Array(a.prefix(3)))
        let after = ["limit": "3", "after": a[2]]
        // Another sort, range or subreddit: not this feed's leftovers.
        XCTAssertEqual(page("/r/pics/hot.json", after), ["t3_z1"])
        XCTAssertEqual(page("/r/pics/top.json", after), ["t3_z1"], "t=day")
        XCTAssertEqual(page("/r/pics/top.json", after.merging(["t": "month"]) { $1 }), ["t3_z1"])
        XCTAssertEqual(page("/r/pictures/top.json", after.merging(["t": "week"]) { $1 }), ["t3_z1"])
        // The same feed, whatever the case of the name.
        XCTAssertEqual(page("/r/PICS/top.json", after.merging(["t": "week"]) { $1 }), [a[3], a[4]])
    }

    /// Each walk has its own navigation session
    /// (`spec/endpoints/subreddit-listing.md` "The navigation session"): two
    /// subreddits never share one, for the same account and sort either, so
    /// the server can't answer one subreddit's `BEST` with another's feed.
    /// A walk's next page carries its own again.
    func testWalksHaveTheirOwnSessions() throws {
        let a = (1...5).map { "t3_a\($0)" }
        let feed = try FakeFeed(pages: [a, ["t3_b1"]])
        var driver = Driver()
        // The session of a request's feed call.
        func session(_ path: String, _ query: [String: String]) throws -> String {
            let output = driver.run(path: path, query: query) { feed.respond($0) }
            XCTAssertEqual(output.kind, "reply", "\(path): \(output)")
            return FeedSession.check(try XCTUnwrap(driver.rounds.first?.first))
        }

        let walks: [(path: String, query: [String: String])] = [
            ("/r/pics/best.json", [:]), ("/r/aww/best.json", [:]), ("/r/funny/best.json", [:]),
            ("/r/pics/hot.json", [:]), ("/r/aww/hot.json", [:]),
            ("/r/pics/top.json", ["t": "week"]), ("/r/pics/top.json", ["t": "month"]),
        ]
        let sessions = try walks.map { try session($0.path, $0.query.merging(["limit": "5"]) { $1 }) }
        XCTAssertEqual(Set(sessions).count, walks.count, "\(sessions)")

        // Each walk's second page, asked after all of them started.
        for (walk, expected) in zip(walks, sessions) {
            let next = try session(walk.path, walk.query.merging(["limit": "5", "after": a[4]]) { $1 })
            XCTAssertEqual(next, expected, "\(walk)")
        }
        // The same walk, whatever the case of the name.
        XCTAssertEqual(try session("/r/PICS/best.json", ["after": a[4]]), sessions[0])
    }
}
