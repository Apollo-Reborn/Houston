// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// Replays the `subreddit-feed*` fixtures through `/r/<sub>/<sort>.json` and
/// compares the replies with the fixtures' legacy listings as
/// `spec/endpoints/subreddit-listing.md` "Test notes" says: Hot, Best and Top
/// by the overlap of IDs and the fields of shared posts, New in order too.
final class SubredditListingFixtureTests: XCTestCase {
    private func legacy(_ replay: FeedReplay, _ file: String) throws -> Fixture.Legacy {
        try XCTUnwrap(replay.fixture.legacy.first { $0.expectedFile == "expected/\(file)" }, file)
    }

    /// The listing envelope of `spec/endpoints/subreddit-listing.md` "Reply".
    private func checkListing(_ output: NSDictionary, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(output.kind, "reply", "\(output)", file: file, line: line)
        XCTAssertEqual(output["status"] as? NSNumber, 200, file: file, line: line)
        let body = try XCTUnwrap(output.replyBody as? [String: Any], file: file, line: line)
        XCTAssertEqual(body["kind"] as? String, "Listing", file: file, line: line)
        let data = try XCTUnwrap(output.feedData, file: file, line: line)
        let children = try XCTUnwrap(data["children"] as? [[String: Any]], file: file, line: line)
        XCTAssertTrue(data["before"] is NSNull, file: file, line: line)
        XCTAssertEqual(data["dist"] as? Int, children.count, file: file, line: line)
        XCTAssertEqual(data["modhash"] as? String, "", file: file, line: line)
        XCTAssertEqual(data["geo_filter"] as? String, "", file: file, line: line)
        XCTAssertTrue(children.allSatisfy { $0["kind"] as? String == "t3" }, file: file, line: line)
        XCTAssertEqual(Set(output.feedIDs).count, children.count, "a post is listed twice", file: file, line: line)
    }

    /// `subreddit-feed/replay-desktop-web`: `best.json?limit=25` on the small
    /// subreddit. Two feed calls (6 posts, then its last 11) cover all 17, so
    /// the page holds every post legacy does and `after` is null.
    func testSmallSubredditReplay() throws {
        let replay = try FeedReplay("subreddit-feed/replay-desktop-web")
        let legacy = try legacy(replay, "r-testsubreddit-best.json")
        var driver = Driver()
        let output = try driver.run(path: legacy.path, query: legacy.query, respond: replay.respond)
        try checkListing(output)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["SubredditFeedSdui"], ["SubredditFeedSdui"], ["FeedPostDetailsByIds"]])
        XCTAssertTrue(replay.uncaptured.isEmpty, "every feed call is one the fixture captured")

        // BEST, as the app's own first call: no `time`, no `after`.
        let first = driver.rounds[0][0].variables
        XCTAssertEqual(first["subredditName"] as? String, "TestSubreddit")
        XCTAssertEqual(first["sort"] as? String, "BEST")
        XCTAssertNil(first["time"])
        XCTAssertNil(first["after"])

        let expected = FeedComparison.legacyPosts(replay.fixture, files: [legacy.expectedFile])
        XCTAssertEqual(expected.count, 17)
        XCTAssertEqual(Set(output.feedIDs), Set(expected.keys))
        XCTAssertNil(output.feedAfter)
        XCTAssertTrue(output.feedData?["after"] is NSNull)
        XCTAssertEqual(FeedComparison.compareShared(output.feedPosts, with: expected, at: replay.fixture.name,
                                                    viewer: driver.username), 17)
    }

    /// The self post whose text is one uploaded GIF, in `subreddit-feed/*`
    /// (`spec/things.md` "Inline media in self text"): GraphQL's markdown is
    /// `![img](<id>)` and legacy's text the "Processing img" placeholder, but
    /// the spec has Houston write the GIF's URL (the `richtextMedia` entry's
    /// `url`) where the embed was, and still send the `media_metadata` entry.
    func testSelfTextGIFBecomesItsURL() throws {
        for name in ["subreddit-feed/replay-desktop-web", "subreddit-feed/ios-2026.46.0-2026-11-24"] {
            let replay = try FeedReplay(name)
            let node = try XCTUnwrap(replay.nodes.values.first { node in
                (((node["content"] as? [String: Any])?["richtextMedia"] as? [Any]) ?? []).contains { item in
                    (item as? [String: Any])?["__typename"] as? String == "AnimatedImageAsset"
                }
            }, name)
            let id = try XCTUnwrap(node["id"] as? String)
            let content = try XCTUnwrap(node["content"] as? [String: Any])
            let asset = try XCTUnwrap((content["richtextMedia"] as? [[String: Any]])?.first)
            let mediaID = try XCTUnwrap(asset["id"] as? String)
            let url = try XCTUnwrap(asset["url"] as? String)
            XCTAssertEqual(content["markdown"] as? String, "![img](\(mediaID))", name)
            XCTAssertEqual(url, "https://i.redd.it/\(mediaID).gif", name)

            var driver = Driver()
            let output = try driver.run(path: "/r/TestSubreddit/best.json", query: ["limit": "100", "raw_json": "1"],
                                        respond: replay.respond)
            let rendered = try XCTUnwrap(output.feedPosts.first { $0["name"] as? String == id }, name)
            XCTAssertEqual(rendered["selftext"] as? String, url, name)
            XCTAssertEqual(rendered["selftext_html"] as? String, PostRenderer.selftextHTMLStandIn, name)
            let entry = try XCTUnwrap((rendered["media_metadata"] as? [String: [String: Any]])?[mediaID], name)
            XCTAssertEqual(entry["e"] as? String, "AnimatedImage", name)
            XCTAssertEqual((entry["s"] as? [String: Any])?["gif"] as? String, url, name)

            // Legacy's text for it is the placeholder, which shows no GIF.
            let expected = try XCTUnwrap(FeedComparison.legacyPosts(replay.fixture, files: [
                "expected/r-testsubreddit-best.json", "expected/r-testsubreddit-best-2.json",
            ])[id], name)
            XCTAssertEqual(expected["selftext"] as? String, "*Processing img \(mediaID)...*", name)
            XCTAssertEqual(FeedComparison.inlineMediaAsURLs(expected)["selftext"] as? String, url, name)
        }
    }

    /// The gallery of two GIFs in `subreddit-feed/*`. `spec/things.md`
    /// "Gallery" says an animated gallery item hasn't been captured, but this
    /// one has, with legacy's reply: its `media_metadata` entries are
    /// `AnimatedImage`s with `s.gif` and `s.mp4` and no `s.u`. Houston's follow
    /// the fixture.
    func testAnimatedGalleryItemsFollowLegacy() throws {
        for name in ["subreddit-feed/replay-desktop-web", "subreddit-feed/ios-2026.46.0-2026-11-24"] {
            let replay = try FeedReplay(name)
            func isAnimated(_ item: Any) -> Bool {
                ((item as? [String: Any])?["media"] as? [String: Any])?["__typename"] as? String == "AnimatedImageAsset"
            }
            let node = try XCTUnwrap(replay.nodes.values.first { node in
                (((node["gallery"] as? [String: Any])?["items"] as? [Any]) ?? []).contains(where: isAnimated)
            }, name)
            let id = try XCTUnwrap(node["id"] as? String)
            var driver = Driver()
            let output = try driver.run(path: "/r/TestSubreddit/best.json", query: ["limit": "100", "raw_json": "1"],
                                        respond: replay.respond)
            let rendered = try XCTUnwrap(output.feedPosts.first { $0["name"] as? String == id }, name)
            let expected = try XCTUnwrap(FeedComparison.legacyPosts(replay.fixture, files: [
                "expected/r-testsubreddit-best.json", "expected/r-testsubreddit-best-2.json",
            ])[id], name)
            XCTAssertEqual(rendered["is_gallery"] as? Bool, true)

            let ours = try XCTUnwrap(rendered["media_metadata"] as? [String: [String: Any]])
            let theirs = try XCTUnwrap(expected["media_metadata"] as? [String: [String: Any]])
            XCTAssertEqual(Set(ours.keys), Set(theirs.keys))
            XCTAssertEqual(ours.count, 2)
            for (mediaID, legacyItem) in theirs {
                let item = try XCTUnwrap(ours[mediaID])
                XCTAssertEqual(legacyItem["e"] as? String, "AnimatedImage")
                XCTAssertEqual(item["e"] as? String, "AnimatedImage")
                let source = try XCTUnwrap(item["s"] as? [String: Any])
                let legacySource = try XCTUnwrap(legacyItem["s"] as? [String: Any])
                XCTAssertEqual(Set(source.keys), ["x", "y", "gif", "mp4"])
                XCTAssertEqual(Set(legacySource.keys), Set(source.keys))
                for key in ["x", "y"] { XCTAssertTrue(PostComparison.same(source[key], legacySource[key]), key) }
                for key in ["gif", "mp4"] {
                    let url = try XCTUnwrap((source[key] as? String).flatMap(URLComponents.init(string:)))
                    let legacyURL = try XCTUnwrap((legacySource[key] as? String).flatMap(URLComponents.init(string:)))
                    XCTAssertEqual(url.host, legacyURL.host, key)
                    XCTAssertEqual(url.path, legacyURL.path, key)
                }
            }
        }

        // A still image keeps `e: "Image"` and `s.u`.
        let still = PostRenderer.galleryMetadata([
            "__typename": "ImageAsset", "id": "m1", "status": "VALID", "mimetype": "image/jpeg",
            "url": "https://i.redd.it/m1.jpg", "width": 10, "height": 20,
        ])
        XCTAssertEqual(still["e"] as? String, "Image")
        XCTAssertEqual(Set((still["s"] as? [String: Any] ?? [:]).keys), ["u", "x", "y"])
    }

    /// `subreddit-feed/ios-…`: Apollo's own two requests. The first asks for
    /// 12: two feed calls give 17 posts, 12 go out and 5 stay behind under
    /// `after` = the 12th post. The second (`after` as Apollo sent it,
    /// `limit=25`) is answered from the leftovers with no feed call, since the
    /// feed had ended, and gives the same 5 posts as legacy's second page.
    func testSmallSubredditIOSTwoPages() throws {
        let replay = try FeedReplay("subreddit-feed/ios-2026.46.0-2026-11-24")
        let firstLegacy = try legacy(replay, "r-testsubreddit-best.json")
        let secondLegacy = try legacy(replay, "r-testsubreddit-best-2.json")
        XCTAssertEqual(firstLegacy.query["limit"], "12")
        var driver = Driver()

        let first = try driver.run(path: firstLegacy.path, query: firstLegacy.query, respond: replay.respond)
        try checkListing(first)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["SubredditFeedSdui"], ["SubredditFeedSdui"], ["FeedPostDetailsByIds"]])
        XCTAssertEqual(first.feedIDs.count, 12)
        XCTAssertEqual((driver.rounds[2][0].variables["ids"] as? [String])?.count, 12, "details only for the page")
        XCTAssertEqual(first.feedAfter, first.feedIDs.last, "with leftovers, after is the last returned post")
        // The cursor Apollo sent back in the capture is the one Houston hands out.
        XCTAssertEqual(first.feedAfter, secondLegacy.query["after"])

        let second = try driver.run(path: secondLegacy.path, query: secondLegacy.query, respond: replay.respond)
        try checkListing(second)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) }, [["FeedPostDetailsByIds"]])
        XCTAssertNil(second.feedAfter)
        XCTAssertTrue(replay.uncaptured.isEmpty)

        let firstExpected = FeedComparison.legacyPosts(replay.fixture, files: [firstLegacy.expectedFile])
        let secondExpected = FeedComparison.legacyPosts(replay.fixture, files: [secondLegacy.expectedFile])
        XCTAssertEqual(Set(first.feedIDs), Set(firstExpected.keys))
        XCTAssertEqual(Set(second.feedIDs), Set(secondExpected.keys))
        XCTAssertEqual(FeedComparison.compareShared(first.feedPosts, with: firstExpected, at: replay.fixture.name,
                                                    viewer: driver.username), 12)
        XCTAssertEqual(FeedComparison.compareShared(second.feedPosts, with: secondExpected, at: replay.fixture.name,
                                                    viewer: driver.username), 5)
    }

    /// `subreddit-feed-sorts/replay-desktop-web`, Hot: the first page is two
    /// feed calls (6 posts and 24, after dropping 2 and 5 ads and the other
    /// units), 25 out and 5 left over. The second page starts with the
    /// leftovers and continues from the cursor the server sent, which here
    /// isn't the last post of its reply.
    func testBusySubredditHotReplayTwoPages() throws {
        let replay = try FeedReplay("subreddit-feed-sorts/replay-desktop-web")
        let legacy = try legacy(replay, "r-oddlysatisfying-hot.json")
        let captured = replay.calls("SubredditFeedSdui").filter { $0.variables["sort"] as? String == "HOT" }
        XCTAssertEqual(captured.count, 2)
        let units = captured.map(FeedReplay.units)
        let picks = units.flatMap(\.posts)
        XCTAssertEqual(units.map(\.posts.count), [6, 24])
        XCTAssertEqual(units.map(\.ads.count), [2, 5])

        var driver = Driver()
        let first = try driver.run(path: legacy.path, query: legacy.query, respond: replay.respond)
        try checkListing(first)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["SubredditFeedSdui"], ["SubredditFeedSdui"], ["FeedPostDetailsByIds"]])
        XCTAssertTrue(replay.uncaptured.isEmpty)
        let firstCall = driver.rounds[0][0].variables
        XCTAssertEqual(firstCall["sort"] as? String, "HOT")
        XCTAssertEqual(firstCall["time"] as? String, "ALL")
        XCTAssertNil(firstCall["after"])
        // The second call continues from the first reply's cursor, with no `distance`.
        XCTAssertEqual(driver.rounds[1][0].variables["after"] as? String, units[0].endCursor)
        XCTAssertNil(driver.rounds[1][0].variables["distance"])
        // Only the page's posts are looked up, never an ad.
        XCTAssertEqual(driver.rounds[2][0].variables["ids"] as? [String], Array(picks.prefix(25)))
        XCTAssertTrue(Set(units.flatMap(\.ads)).isDisjoint(with: first.feedIDs))

        XCTAssertEqual(first.feedIDs, Array(picks.prefix(25)), "feed order")
        XCTAssertEqual(first.feedAfter, picks[24])

        // Page 2, with the `after` Houston handed out.
        var query = legacy.query
        query["after"] = first.feedAfter
        let second = try driver.run(path: legacy.path, query: query, respond: replay.respond)
        try checkListing(second)
        XCTAssertEqual(second.feedIDs, Array(picks.dropFirst(25)), "page 2 starts with the leftovers")
        // The walk goes on from the server's cursor, as sent. The fixture has
        // no reply for it (the capture stops at two Hot pages).
        XCTAssertEqual(replay.uncaptured.map { $0.variables["after"] as? String }, [units[1].endCursor])
        let cursorPost = try XCTUnwrap(FeedPage.fullname(fromCursor: units[1].endCursor))
        XCTAssertFalse(picks.contains(cursorPost), "this reply's endCursor names a post that's in none of its units")
        XCTAssertNotEqual(cursorPost, picks.last)

        // Against legacy's two Hot pages: overlap and the shared posts' fields.
        let expected = FeedComparison.legacyPosts(replay.fixture, files: [
            "expected/r-oddlysatisfying-hot.json", "expected/r-oddlysatisfying-hot-2.json",
        ])
        let shared = FeedComparison.compareShared(first.feedPosts + second.feedPosts, with: expected,
                                                  at: replay.fixture.name, viewer: driver.username)
        XCTAssertGreaterThanOrEqual(shared, 20, "most of the 30 posts are in legacy's two Hot pages")
    }

    /// `subreddit-feed-sorts/replay-desktop-web`, New: `sort: NEW` with
    /// `time: ALL`. The capture holds one feed call (7 posts), so the page is
    /// those 7, in legacy's order: New matches in order.
    func testBusySubredditNewReplay() throws {
        let replay = try FeedReplay("subreddit-feed-sorts/replay-desktop-web")
        let legacy = try legacy(replay, "r-oddlysatisfying-new.json")
        var driver = Driver()
        let output = try driver.run(path: legacy.path, query: legacy.query, respond: replay.respond)
        try checkListing(output)
        let firstCall = driver.rounds[0][0].variables
        XCTAssertEqual(firstCall["sort"] as? String, "NEW")
        XCTAssertEqual(firstCall["time"] as? String, "ALL")
        // Houston asked for a second feed call, from the first reply's cursor; the capture has none.
        let captured = try XCTUnwrap(replay.calls("SubredditFeedSdui").first { $0.variables["sort"] as? String == "NEW" })
        XCTAssertEqual(replay.uncaptured.map { $0.variables["after"] as? String }, [FeedReplay.units(of: captured).endCursor])

        let legacyOrder = (((legacy.expected as? [String: Any])?["data"] as? [String: Any])?["children"]
            as? [[String: Any]] ?? []).compactMap { ($0["data"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(output.feedIDs.count, 7)
        XCTAssertEqual(output.feedIDs, Array(legacyOrder.prefix(7)), "New is in legacy's order")
        let expected = FeedComparison.legacyPosts(replay.fixture, files: [legacy.expectedFile])
        XCTAssertEqual(FeedComparison.compareShared(output.feedPosts, with: expected, at: replay.fixture.name,
                                                    viewer: driver.username), 7)
    }

    /// `subreddit-feed-sorts/replay-desktop-web`, Top of the week:
    /// `top.json?t=week` is `sort: TOP`, `time: WEEK`.
    func testBusySubredditTopWeekReplay() throws {
        let replay = try FeedReplay("subreddit-feed-sorts/replay-desktop-web")
        let legacy = try legacy(replay, "r-oddlysatisfying-top.json")
        XCTAssertEqual(legacy.query["t"], "week")
        var driver = Driver()
        let output = try driver.run(path: legacy.path, query: legacy.query, respond: replay.respond)
        try checkListing(output)
        let firstCall = driver.rounds[0][0].variables
        XCTAssertEqual(firstCall["sort"] as? String, "TOP")
        XCTAssertEqual(firstCall["time"] as? String, "WEEK")
        XCTAssertNotNil(replay.captured(for: driver.rounds[0][0]))

        XCTAssertEqual(output.feedIDs.count, 7)
        let expected = FeedComparison.legacyPosts(replay.fixture, files: [legacy.expectedFile])
        let shared = FeedComparison.compareShared(output.feedPosts, with: expected, at: replay.fixture.name,
                                                  viewer: driver.username)
        XCTAssertGreaterThanOrEqual(shared, 5, "most of the 7 posts are on legacy's first Top page")
    }

    /// The algorithm on the app's own call sequence
    /// (`spec/endpoints/subreddit-listing.md` "Test notes"): in
    /// `subreddit-feed-sorts/ios-…`, Hot page 1 from the two `HOT`/`ALL`
    /// calls (6 + 25 posts after dropping 2 + 4 ads) gives 25 posts and 6
    /// leftovers; page 2 starts with the leftovers.
    func testBusySubredditIOSHotAlgorithm() throws {
        let replay = try FeedReplay("subreddit-feed-sorts/ios-2026.46.0-2026-11-24")
        let captured = replay.calls("SubredditFeedSdui").filter {
            $0.variables["sort"] as? String == "HOT" && $0.variables["time"] as? String == "ALL"
        }
        let units = captured.map(FeedReplay.units)
        XCTAssertEqual(units.map(\.posts.count), [6, 25])
        XCTAssertEqual(units.map(\.ads.count), [2, 4])
        let picks = units.flatMap(\.posts)
        let ads = Set(units.flatMap(\.ads))

        var driver = Driver()
        let query = ["limit": "25", "raw_json": "1", "api_type": "json"]
        let first = try driver.run(path: "/r/oddlysatisfying/hot.json", query: query, respond: replay.respond)
        try checkListing(first)
        XCTAssertEqual(driver.rounds.map { $0.map(\.operation) },
                       [["SubredditFeedSdui"], ["SubredditFeedSdui"], ["FeedPostDetailsByIds"]])
        XCTAssertTrue(replay.uncaptured.isEmpty)
        XCTAssertEqual(first.feedIDs, Array(picks.prefix(25)))
        XCTAssertEqual(first.feedAfter, picks[24])
        let lookedUp = try XCTUnwrap(driver.rounds[2][0].variables["ids"] as? [String])
        XCTAssertTrue(ads.isDisjoint(with: lookedUp), "an ad's ID never goes in the details batch")

        var next = query
        next["after"] = first.feedAfter
        let second = try driver.run(path: "/r/oddlysatisfying/hot.json", query: next, respond: replay.respond)
        try checkListing(second)
        XCTAssertEqual(second.feedIDs, Array(picks.dropFirst(25)), "the 6 leftovers")
        XCTAssertEqual(second.feedIDs.count, 6)
        XCTAssertEqual(replay.uncaptured.map { $0.variables["after"] as? String }, [units[1].endCursor])
        XCTAssertTrue(ads.isDisjoint(with: first.feedIDs + second.feedIDs))
    }

    /// Every sort the app captured in `subreddit-feed-sorts/ios-…` is the
    /// request Houston builds for the matching legacy path: `BEST` without
    /// `time`, `HOT` and `NEW` with `ALL`, `TOP` with the range.
    func testBusySubredditIOSSorts() throws {
        let cases: [(path: String, query: [String: String], sort: String, time: String?, posts: Int)] = [
            ("/r/oddlysatisfying/best.json", [:], "BEST", nil, 6),
            ("/r/oddlysatisfying/hot.json", [:], "HOT", "ALL", 31),
            ("/r/oddlysatisfying/new.json", [:], "NEW", "ALL", 6),
            ("/r/oddlysatisfying/top.json", ["t": "week"], "TOP", "WEEK", 31),
        ]
        for testCase in cases {
            let replay = try FeedReplay("subreddit-feed-sorts/ios-2026.46.0-2026-11-24")
            var driver = Driver()
            var query = testCase.query
            query["limit"] = "100"
            query["raw_json"] = "1"
            let output = try driver.run(path: testCase.path, query: query, respond: replay.respond)
            try checkListing(output)
            let first = try XCTUnwrap(driver.rounds.first?.first)
            XCTAssertEqual(first.variables["sort"] as? String, testCase.sort, testCase.path)
            XCTAssertEqual(first.variables["time"] as? String, testCase.time, testCase.path)
            XCTAssertNotNil(replay.captured(for: first), "\(testCase.path): the app sent this request")
            XCTAssertEqual(output.feedIDs.count, testCase.posts, testCase.path)
            XCTAssertNil(output.feedAfter, "\(testCase.path): the capture ends, so the replay ends the feed")
        }
    }

    /// `top.json?t=all` in the same capture: the app's `TOP`/`ALL` call is
    /// there, but it switched to the week before looking the posts up, so the
    /// details call returns none of the page's 6 posts. Houston declines
    /// rather than hand Apollo an empty page.
    func testTopAllWithoutDetailsDeclines() throws {
        let replay = try FeedReplay("subreddit-feed-sorts/ios-2026.46.0-2026-11-24")
        var driver = Driver()
        let output = try driver.run(path: "/r/oddlysatisfying/top.json", query: ["t": "all", "limit": "6"],
                                    respond: replay.respond)
        let first = try XCTUnwrap(driver.rounds.first?.first)
        XCTAssertEqual(first.variables["sort"] as? String, "TOP")
        XCTAssertEqual(first.variables["time"] as? String, "ALL")
        XCTAssertNotNil(replay.captured(for: first))
        XCTAssertEqual(driver.rounds.last?.map(\.operation), ["FeedPostDetailsByIds"])
        XCTAssertEqual(output.code, "failed", "\(output)")
    }
}
