// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The feed page algorithm (`spec/endpoints/subreddit-listing.md` "Feed page
/// algorithm") on scripted feeds, for the rules no fixture shows: cursors and
/// the `after` round trip, what a page drops, the call budget, the walk's
/// returned IDs, lifetimes and failures. Runs through `/r/pics/hot.json`;
/// r/popular and the front page share the code.
final class FeedPagePlannerTests: XCTestCase {
    private let path = "/r/pics/hot.json"

    /// `t3_<prefix>1` … `t3_<prefix><count>`.
    private func ids(_ prefix: String, _ count: Int) -> [String] {
        (1...count).map { "t3_\(prefix)\($0)" }
    }

    private func run(_ driver: inout Driver, _ feed: FakeFeed, _ query: [String: String] = [:],
                     path: String? = nil) -> NSDictionary {
        driver.run(path: path ?? self.path, query: query) { feed.respond($0) }
    }

    private func operations(_ driver: Driver) -> [String] {
        driver.rounds.flatMap { $0.map(\.operation) }
    }

    // MARK: - Pages, leftovers and cursors

    /// A first call's 6 posts aren't a page, so a second call follows from
    /// the first reply's cursor; 25 go out, 6 stay behind under `after` = the
    /// last returned post. The next page starts with those 6 and continues
    /// from the cursor stored with them.
    func testFirstPageTakesTwoCallsAndTheNextStartsWithTheLeftovers() throws {
        let a = ids("a", 6), b = ids("b", 25), c = ids("c", 25)
        let feed = try FakeFeed(pages: [a, b, c, ids("d", 3)])
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "25"])
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "SubredditFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertEqual(driver.rounds.flatMap { $0.map(\.id) }, ["1-1", "2-1", "3-1"])
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64(a[5])])
        XCTAssertEqual(first.feedIDs, a + b.prefix(19))
        XCTAssertEqual(feed.detailCalls, [a + b.prefix(19)], "details for the page's posts only")
        XCTAssertEqual(first.feedAfter, b[18])

        let second = run(&driver, feed, ["limit": "25", "after": b[18]])
        // 6 leftovers, then one call from the cursor stored with them: the
        // second reply's, not one built from Apollo's `after`.
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64(b[24]))
        XCTAssertEqual(feed.feedCalls.count, 3)
        XCTAssertEqual(second.feedIDs, b.suffix(6) + c.prefix(19))
        XCTAssertEqual(second.feedAfter, c[18])

        // The last pages: leftovers, the end of the feed, `after: null`.
        let third = run(&driver, feed, ["limit": "25", "after": c[18]])
        XCTAssertEqual(third.feedIDs, c.suffix(6) + ids("d", 3))
        XCTAssertNil(third.feedAfter)
        XCTAssertTrue(third.feedData?["after"] is NSNull)
    }

    /// Without leftovers and with more to come, `after` is the server's
    /// cursor decoded, even when that isn't the page's last post, and the
    /// next request encodes exactly it again.
    func testAfterWithoutLeftoversIsTheDecodedCursor() throws {
        let a = ids("a", 5), b = ids("b", 5)
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: FeedFake.base64("t3_zz9"), hasNextPage: true)
        feed.pages[FeedFake.base64("t3_zz9")] = .init(units: b.map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "5"])
        XCTAssertEqual(first.feedIDs, a)
        XCTAssertEqual(first.feedAfter, "t3_zz9", "the decoded endCursor, not the last post")
        XCTAssertEqual(feed.feedCalls.count, 1)

        let second = run(&driver, feed, ["limit": "5", "after": "t3_zz9"])
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64("t3_zz9")])
        XCTAssertEqual(second.feedIDs, b)
        XCTAssertNil(second.feedAfter)
    }

    /// Houston never rebuilds a cursor from the last post it saw: between
    /// calls and after leftovers it sends back what the server sent, here
    /// cursors that name no post of their replies.
    func testServerCursorsAreSentBackAsTheyCame() throws {
        let a = ids("a", 3), b = ids("b", 4), c = ids("c", 4)
        let x = FeedFake.base64("t3_x0"), y = FeedFake.base64("t3_y0")
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: x, hasNextPage: true)
        feed.pages[x] = .init(units: b.map(FeedFake.post), endCursor: y, hasNextPage: true)
        feed.pages[y] = .init(units: c.map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "5"])
        XCTAssertEqual(feed.cursors, [nil, x])
        XCTAssertEqual(first.feedIDs, a + b.prefix(2))
        XCTAssertEqual(first.feedAfter, b[1])

        let second = run(&driver, feed, ["limit": "5", "after": b[1]])
        XCTAssertEqual(feed.cursors, [nil, x, y])
        XCTAssertEqual(second.feedIDs, b.suffix(2) + c.prefix(3))
        XCTAssertEqual(second.feedAfter, c[2])

        let third = run(&driver, feed, ["limit": "5", "after": c[2]])
        XCTAssertEqual(feed.feedCalls.count, 3, "the feed had ended: the leftovers need no call")
        XCTAssertEqual(third.feedIDs, [c[3]])
        XCTAssertNil(third.feedAfter)
    }

    /// With leftovers the cursor is only stored and sent back, so one that
    /// isn't the base64 of a fullname still works. Without leftovers it would
    /// have to become Apollo's `after`, which it can't: decline.
    func testCursorThatIsNotAFullname() throws {
        let a = ids("a", 4), b = ids("b", 2)
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: "opaque-cursor", hasNextPage: true)
        feed.pages["opaque-cursor"] = .init(units: b.map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()

        let first = run(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.feedAfter, a[2])
        let second = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(feed.cursors, [nil, "opaque-cursor"])
        XCTAssertEqual(second.feedIDs, [a[3]] + b)

        var other = Driver()
        let exact = run(&other, feed, ["limit": "4"])
        XCTAssertEqual(exact.code, "failed", "\(exact)")

        // The base64 of something that isn't a post fullname is no better.
        for cursor in [FeedFake.base64("t1_abc"), FeedFake.base64("t3_ABC"), FeedFake.base64("t3_a-b"), "dDNfYQ"] {
            feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: cursor, hasNextPage: true)
            var driver = Driver()
            XCTAssertEqual(run(&driver, feed, ["limit": "4"]).code, "failed", cursor)
        }
    }

    func testCursorHelpers() {
        XCTAssertEqual(FeedPage.cursor(for: "t3_000000q"), "dDNfMDAwMDAwcQ==")
        XCTAssertEqual(FeedPage.fullname(fromCursor: "dDNfMDAwMDAwcQ=="), "t3_000000q")
        XCTAssertNil(FeedPage.fullname(fromCursor: ""))
        XCTAssertNil(FeedPage.fullname(fromCursor: "not base64"))
        XCTAssertNil(FeedPage.fullname(fromCursor: FeedFake.base64("sortcell")))
    }

    /// `limit`: 25 without one, at most 100, and never part of the key, so a
    /// later page may ask for another size.
    func testLimit() throws {
        let posts = ids("p", 120)
        let feed = try FakeFeed(pages: [posts])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed).feedIDs, Array(posts.prefix(25)))
        XCTAssertEqual(run(&driver, feed, ["limit": "1"]).feedIDs, [posts[0]])
        XCTAssertEqual(run(&driver, feed, ["limit": "100"]).feedIDs, Array(posts.prefix(100)))
        XCTAssertEqual(feed.detailCalls.last?.count, 75, "one batch; the first 25 are still fresh in the store")
        let capped = run(&driver, feed, ["limit": "250"])
        XCTAssertEqual(capped.feedIDs, Array(posts.prefix(100)))
        XCTAssertEqual(capped.feedAfter, posts[99])

        // 20 leftovers under that `after`; a page of 5, then a page of 25.
        let five = run(&driver, feed, ["limit": "5", "after": posts[99]])
        XCTAssertEqual(five.feedIDs, Array(posts[100..<105]))
        XCTAssertEqual(five.feedAfter, posts[104])
        let rest = run(&driver, feed, ["after": posts[104]])
        XCTAssertEqual(rest.feedIDs, Array(posts[105...]))
        XCTAssertNil(rest.feedAfter)
        XCTAssertEqual(feed.feedCalls.count, 4, "one per first page; the leftovers needed none")
    }

    /// The listing of `spec/endpoints/subreddit-listing.md` "Reply".
    func testListingShape() throws {
        let feed = try FakeFeed(pages: [ids("a", 2)])
        var driver = Driver()
        let output = run(&driver, feed)
        XCTAssertEqual(output["status"] as? NSNumber, 200)
        let body = try XCTUnwrap(output.replyBody as? [String: Any])
        XCTAssertEqual(body["kind"] as? String, "Listing")
        XCTAssertEqual(Set(body.keys), ["kind", "data"])
        let data = try XCTUnwrap(body["data"] as? [String: Any])
        XCTAssertEqual(Set(data.keys), ["after", "before", "dist", "modhash", "geo_filter", "children"])
        XCTAssertTrue(data["after"] is NSNull)
        XCTAssertTrue(data["before"] is NSNull)
        XCTAssertEqual(data["dist"] as? Int, 2)
        XCTAssertEqual(data["modhash"] as? String, "")
        XCTAssertEqual(data["geo_filter"] as? String, "")
        let children = try XCTUnwrap(data["children"] as? [[String: Any]])
        XCTAssertEqual(children.map { $0["kind"] as? String }, ["t3", "t3"])
        XCTAssertEqual(children.map { ($0["data"] as? [String: Any])?["id"] as? String }, ["a1", "a2"])
    }

    // MARK: - What a page drops

    func testDropsAdsAndEveryUnitThatIsNotAPost() throws {
        var adByCellOnly = FeedFake.post("t3_ad2")
        adByCellOnly["cells"] = [["__typename": "AdMetadataCell"]]
        var adByIDOnly = FeedFake.ad("t3_ad3")
        adByIDOnly["cells"] = [["__typename": "MetadataCell"]]
        adByIDOnly["adPayload"] = NSNull()
        let units: [[String: Any]] = [
            FeedFake.sortHeader,
            FeedFake.post("t3_a"),
            FeedFake.ad("t3_ad1"),
            adByCellOnly,
            adByIDOnly,
            FeedFake.recommendations,
            FeedFake.preview("t3_pv"),
            ["__typename": "PostCarousel", "id": "carousel"],
            ["__typename": "ProfileVisibilityBannerUnit", "id": "banner"],
            ["__typename": "SomethingNew", "id": FeedFake.base64("t3_new"), "post": ["id": "t3_new"]],
            // A profile feed's sort header, and group IDs that aren't plain post fullnames.
            ["__typename": "CellGroup", "groupId": "sort_cell", "id": FeedFake.base64("sort_cell")],
            ["__typename": "CellGroup", "groupId": "t3_b-0f1e", "id": FeedFake.base64("t3_b-0f1e")],
            ["__typename": "CellGroup", "groupId": "t3_UPPER", "id": FeedFake.base64("t3_UPPER")],
            ["__typename": "CellGroup", "groupId": "t1_c", "id": FeedFake.base64("t1_c")],
            ["__typename": "CellGroup", "groupId": NSNull(), "id": "x"],
            FeedFake.post("t3_d"),
            // The same post twice in one reply is listed once.
            FeedFake.post("t3_a"),
        ]
        XCTAssertEqual(FeedPage.posts(inEdges: units.map { ["node": $0] }), ["t3_a", "t3_d"])
        let odd: [Any] = [NSNull(), ["node": NSNull()], [String: Any](), "x", ["node": FeedFake.post("t3_e")]]
        XCTAssertEqual(FeedPage.posts(inEdges: odd), ["t3_e"])
        XCTAssertTrue(FeedPage.isAd(FeedFake.ad("t3_x")))
        XCTAssertTrue(FeedPage.isAd(adByCellOnly))
        XCTAssertTrue(FeedPage.isAd(adByIDOnly))
        XCTAssertFalse(FeedPage.isAd(FeedFake.post("t3_x")))

        let feed = try FakeFeed()
        feed.pages[""] = .init(units: units, endCursor: "", hasNextPage: false)
        var driver = Driver()
        let output = run(&driver, feed)
        XCTAssertEqual(output.feedIDs, ["t3_a", "t3_d"])
        XCTAssertEqual(feed.detailCalls, [["t3_a", "t3_d"]], "only plain post IDs go in the batch")
    }

    /// A post an earlier page of the walk returned isn't returned again.
    func testDropsPostsAnEarlierPageReturned() throws {
        let a = ids("a", 3)
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: FeedFake.base64(a[2]), hasNextPage: true)
        feed.pages[FeedFake.base64(a[2])] = .init(
            units: [a[1], "t3_b1", a[0], "t3_b2"].map(FeedFake.post), endCursor: FeedFake.base64("t3_b2"),
            hasNextPage: true)
        feed.pages[FeedFake.base64("t3_b2")] = .init(
            units: ["t3_b1", "t3_c1", a[2]].map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, a)
        let second = run(&driver, feed, ["limit": "2", "after": a[2]])
        XCTAssertEqual(second.feedIDs, ["t3_b1", "t3_b2"])
        XCTAssertEqual(feed.detailCalls.last, ["t3_b1", "t3_b2"], "dropped posts aren't looked up")
        let third = run(&driver, feed, ["limit": "25", "after": "t3_b2"])
        XCTAssertEqual(third.feedIDs, ["t3_c1"], "pages 1 and 2 both count")
    }

    /// A request without `after` starts the walk over and clears its list.
    func testRequestWithoutAfterStartsTheWalkOver() throws {
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: ids("a", 3).map(FeedFake.post), endCursor: FeedFake.base64("t3_a3"),
                               hasNextPage: true)
        feed.pages[FeedFake.base64("t3_a3")] = .init(units: ids("b", 3).map(FeedFake.post), endCursor: "",
                                                     hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, ids("a", 3))
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_a3"]).feedIDs, ids("b", 3))

        // Pull to refresh: the feed has moved. What the old walk returned on
        // its second page is on the new walk's second page, under another `after`.
        feed.pages[""] = .init(units: ["t3_n1", "t3_a1"].map(FeedFake.post), endCursor: FeedFake.base64("t3_a1"),
                               hasNextPage: true)
        feed.pages[FeedFake.base64("t3_a1")] = .init(units: ["t3_a2", "t3_b1", "t3_b2"].map(FeedFake.post),
                                                     endCursor: "", hasNextPage: false)
        XCTAssertEqual(run(&driver, feed, ["limit": "2"]).feedIDs, ["t3_n1", "t3_a1"])
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": "t3_a1"]).feedIDs, ["t3_a2", "t3_b1", "t3_b2"])

        // The list is cleared when the first page is asked for, even if that
        // request then declines and `.json` answers it: the next page, with
        // legacy's `after`, isn't checked against the old walk.
        let failed = driver.run(path: path, query: ["limit": "2"]) { _ in StepReply(status: 503, body: Data()) }
        XCTAssertEqual(failed.code, "failed")
        feed.pages[FeedFake.base64("t3_q")] = .init(units: ["t3_n1", "t3_x1"].map(FeedFake.post), endCursor: "",
                                                    hasNextPage: false)
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": "t3_q"]).feedIDs, ["t3_n1", "t3_x1"])
    }

    /// Asking for the same page again (Apollo retrying, or two identical
    /// requests at once) gives the same page: its own posts aren't "already
    /// returned".
    func testAskingForAPageAgainGivesItAgain() throws {
        let a = ids("a", 5), b = ids("b", 4)
        let feed = try FakeFeed(pages: [a, b])
        var driver = Driver()
        let first = run(&driver, feed, ["limit": "3"])
        XCTAssertEqual(first.feedAfter, a[2])
        let second = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(second.feedIDs, [a[3], a[4], b[0]])
        XCTAssertEqual(second.feedAfter, b[0])

        let again = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(again.feedIDs, second.feedIDs)
        XCTAssertEqual(again.feedAfter, second.feedAfter)
        // And the walk goes on from there as before.
        let third = run(&driver, feed, ["limit": "3", "after": b[0]])
        XCTAssertEqual(third.feedIDs, Array(b.dropFirst()))
        let thirdAgain = run(&driver, feed, ["limit": "3", "after": b[0]])
        XCTAssertEqual(thirdAgain.feedIDs, third.feedIDs)

        // The first page again, with the same store, is the first page.
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, first.feedIDs)
    }

    /// An `after` Houston didn't hand out (a `.json` page in between, or an
    /// app restart): the cursor is built from the fullname. Posts the walk
    /// already returned are dropped; a reply made only of those declines.
    func testAfterHoustonDidNotHandOut() throws {
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: ids("a", 3).map(FeedFake.post), endCursor: FeedFake.base64("t3_a3"),
                               hasNextPage: true)
        let foreign = FeedFake.base64("t3_q")
        feed.pages[foreign] = .init(units: ["t3_a2", "t3_x1", "t3_a3", "t3_x2"].map(FeedFake.post),
                                    endCursor: FeedFake.base64("t3_x2"), hasNextPage: true)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedIDs, ids("a", 3))

        let mixed = run(&driver, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(feed.cursors.last!, foreign, "the base64 of Apollo's fullname")
        XCTAssertEqual(mixed.feedIDs, ["t3_x1", "t3_x2"])
        XCTAssertEqual(mixed.feedAfter, "t3_x2")

        // The server ignored the cursor and repeated the walk's posts.
        feed.pages[foreign] = .init(units: ["t3_a1", "t3_a2"].map(FeedFake.post), endCursor: FeedFake.base64("t3_a2"),
                                    hasNextPage: true)
        var repeated = Driver(store: Store())
        XCTAssertEqual(run(&repeated, feed, ["limit": "3"]).feedIDs, ids("a", 3))
        let declined = run(&repeated, feed, ["limit": "2", "after": "t3_q"])
        XCTAssertEqual(declined.code, "failed", "\(declined)")
        XCTAssertEqual(operations(repeated), ["SubredditFeedSdui"], "declined on the feed reply, before any lookup")

        // With no returned IDs stored (an app restart), nothing is dropped.
        var fresh = Driver(store: Store())
        XCTAssertEqual(run(&fresh, feed, ["limit": "2", "after": "t3_q"]).feedIDs, ["t3_a1", "t3_a2"])

        // A reply with no post units isn't a repeat: the walk goes on.
        feed.pages[foreign] = .init(units: [FeedFake.ad("t3_ad")], endCursor: FeedFake.base64("t3_w"), hasNextPage: true)
        feed.pages[FeedFake.base64("t3_w")] = .init(units: [FeedFake.post("t3_w1")], endCursor: "", hasNextPage: false)
        var adsFirst = Driver(store: Store())
        XCTAssertEqual(run(&adsFirst, feed, ["limit": "3"]).feedIDs, ids("a", 3))
        XCTAssertEqual(run(&adsFirst, feed, ["limit": "2", "after": "t3_q"]).feedIDs, ["t3_w1"])
    }

    // MARK: - The call budget

    /// At most 4 feed calls per request, then the page goes out with what
    /// there is; `after` is the last call's cursor, decoded.
    func testAtMostFourFeedCalls() throws {
        let pages = (1...6).map { ids("p\($0)x", 2) }
        let feed = try FakeFeed(pages: pages)
        var driver = Driver()
        let output = run(&driver, feed, ["limit": "25"])
        XCTAssertEqual(operations(driver), Array(repeating: "SubredditFeedSdui", count: 4) + ["FeedPostDetailsByIds"])
        XCTAssertEqual(driver.rounds.count, 5)
        XCTAssertEqual(output.feedIDs, Array(pages.prefix(4).joined()))
        XCTAssertEqual(output.feedAfter, pages[3][1])

        let next = run(&driver, feed, ["limit": "25", "after": pages[3][1]])
        XCTAssertEqual(next.feedIDs, Array(pages.suffix(2).joined()))
        XCTAssertNil(next.feedAfter)
    }

    /// A call that yields no posts while the feed has more is followed by
    /// another; these count toward the budget. With the budget spent and no
    /// post yet, the page is empty with `after: null`.
    func testCallsWithoutPostsCountTowardTheBudget() throws {
        let feed = try FakeFeed()
        var after = ""
        for index in 1...5 {
            let cursor = FeedFake.base64("t3_e\(index)")
            feed.pages[after] = .init(units: [FeedFake.sortHeader, FeedFake.ad("t3_ad\(index)"), FeedFake.recommendations],
                                      endCursor: cursor, hasNextPage: true)
            after = cursor
        }
        var driver = Driver()
        let output = run(&driver, feed, ["limit": "25"])
        XCTAssertEqual(operations(driver), Array(repeating: "SubredditFeedSdui", count: 4))
        XCTAssertEqual(output.kind, "reply")
        XCTAssertEqual(output.feedIDs, [])
        XCTAssertTrue(output.feedData?["after"] is NSNull)
        XCTAssertEqual(output.feedData?["dist"] as? Int, 0)

        // The third call has posts: the page isn't empty, and the walk goes on.
        let third = FeedFake.base64("t3_e2")
        feed.pages[third] = .init(units: [FeedFake.post("t3_z1")], endCursor: FeedFake.base64("t3_e3"), hasNextPage: true)
        var other = Driver()
        let found = run(&other, feed, ["limit": "25"])
        XCTAssertEqual(operations(other), Array(repeating: "SubredditFeedSdui", count: 4) + ["FeedPostDetailsByIds"])
        XCTAssertEqual(found.feedIDs, ["t3_z1"])
        XCTAssertEqual(found.feedAfter, "t3_e4")
    }

    /// The feed's end: no more calls, `after: null`. An empty feed is an
    /// empty listing after one round.
    func testEndOfFeed() throws {
        let feed = try FakeFeed(pages: [ids("a", 3)])
        var driver = Driver()
        let output = run(&driver, feed)
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertEqual(output.feedIDs, ids("a", 3))
        XCTAssertNil(output.feedAfter)

        let empty = try FakeFeed(pages: [[]])
        var other = Driver()
        let nothing = run(&other, empty)
        XCTAssertEqual(operations(other), ["SubredditFeedSdui"])
        XCTAssertEqual(nothing.kind, "reply")
        XCTAssertEqual(nothing.feedIDs, [])
        XCTAssertTrue(nothing.feedData?["after"] is NSNull)
    }

    /// A page of 4 feed calls and the details call is 5 rounds. When every
    /// step first gets a 401, the retries take the feed calls to round 8, and
    /// the details call would be a ninth: declined, never emitted.
    func testRoundLimit() throws {
        let feed = try FakeFeed(pages: (1...6).map { ids("p\($0)x", 2) })
        var driver = Driver()
        let output = driver.run(path: path, query: ["limit": "25"]) { step in
            step.retry ? feed.respond(step) : StepReply(status: 401, body: Data())
        }
        XCTAssertEqual(output.code, "failed", "\(output)")
        XCTAssertTrue((output["reason"] as? String)?.contains("rounds") ?? false)
        XCTAssertEqual(driver.rounds.count, Engine.maxRounds)
        XCTAssertEqual(operations(driver), Array(repeating: "SubredditFeedSdui", count: 8))
        XCTAssertEqual(driver.rounds.map { $0[0].id }, ["1-1", "1-1", "3-1", "3-1", "5-1", "5-1", "7-1", "7-1"])

        // One 401 fewer and the page fits: 3 retried feed calls, the fourth, the details.
        var fits = Driver()
        var unauthorized = 0
        let reply = fits.run(path: path, query: ["limit": "25"]) { step in
            if step.operation == "SubredditFeedSdui", !step.retry, unauthorized < 3 {
                unauthorized += 1
                return StepReply(status: 401, body: Data())
            }
            return feed.respond(step)
        }
        XCTAssertEqual(fits.rounds.count, Engine.maxRounds)
        XCTAssertEqual(reply.feedIDs.count, 8)
    }

    // MARK: - Post details

    /// Posts fresh in the store (30 s) aren't looked up again.
    func testDetailsOnlyForPostsNotInTheStore() throws {
        let a = ids("a", 3)
        let feed = try FakeFeed(pages: [a])
        let store = Store()
        var driver = Driver(store: store)
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(feed.detailCalls, [a])

        driver.now += 29
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui"], "the feed call is always made; the lookup isn't")
        XCTAssertEqual(feed.detailCalls.count, 1)

        // One evicted: only that one is looked up, and the order is the feed's.
        store.forget([a[1]], account: driver.account)
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(feed.detailCalls.last, [a[1]])

        driver.now += 2
        XCTAssertEqual(run(&driver, feed).feedIDs, a)
        XCTAssertEqual(feed.detailCalls.last, [a[0], a[2]], "past 30 s from their fetch")

        // A feed page fills the store for `/api/info.json`, which Apollo calls next.
        let info = driver.run(path: "/api/info.json", query: ["id": a.joined(separator: ",")]) { _ in
            XCTFail("no call expected"); return .json([:])
        }
        XCTAssertEqual(info.feedIDs, a)
    }

    /// A post the details call leaves out, or answers with null, is left out
    /// of the page, with no second lookup. `after` is the last post that did
    /// go out.
    func testPostMissingFromDetailsIsLeftOut() throws {
        let a = ids("a", 6)
        let feed = try FakeFeed(pages: [a])
        feed.leftOut = [a[1]]
        feed.nulls = [a[3]]
        var driver = Driver()
        let output = run(&driver, feed, ["limit": "4"])
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertEqual(output.feedIDs, [a[0], a[2]])
        XCTAssertEqual(output.feedData?["dist"] as? Int, 2)
        XCTAssertEqual(output.feedAfter, a[2])
        // The leftovers are under that `after`.
        XCTAssertEqual(run(&driver, feed, ["limit": "4", "after": a[2]]).feedIDs, [a[4], a[5]])
    }

    /// The feed listed posts and the lookup returned none: decline rather
    /// than give Apollo an empty page, which would end its feed.
    func testNoneOfThePagesPostsDeclines() throws {
        let a = ids("a", 3)
        let feed = try FakeFeed(pages: [a, ids("b", 2)])
        feed.leftOut = Set(a)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).code, "failed")
    }

    func testDetailsRepliesThatDecline() throws {
        let a = ids("a", 2)
        let feed = try FakeFeed(pages: [a])
        let cases: [(Any, String)] = [
            (["data": ["postsInfoByIds": [["__typename": "AdPost", "id": a[0]]]]], "failed"),
            (["data": ["postsInfoByIds": [["__typename": "SubredditPost"]]]], "failed"),
            (["data": ["postsInfoByIds": NSNull()]], "failed"),
            (["data": ["postsInfoByIds": [feed.node(a[0])]], "errors": [["message": "boom"]]], "failed"),
            (["errors": [["message": "PersistedQueryNotFound"]]], "stale-hash"),
        ]
        for (body, code) in cases {
            var driver = Driver()
            let output = driver.run(path: path, query: [:]) { step in
                step.operation == "FeedPostDetailsByIds" ? .json(body) : feed.respond(step)
            }
            XCTAssertEqual(output.code, code, "\(body)")
        }
        var driver = Driver()
        let limited = driver.run(path: path, query: [:]) { step in
            step.operation == "FeedPostDetailsByIds" ? StepReply(status: 429, body: Data()) : feed.respond(step)
        }
        XCTAssertEqual(limited.code, "rate-limited")
    }

    /// Nodes for posts nobody asked for are ignored, whatever they are.
    func testUnrequestedDetailNodesAreIgnored() throws {
        let a = ids("a", 2)
        let feed = try FakeFeed(pages: [a])
        var driver = Driver()
        let output = driver.run(path: path, query: [:]) { step in
            guard step.operation == "FeedPostDetailsByIds" else { return feed.respond(step) }
            return .json(["data": ["postsInfoByIds": [
                feed.node(a[1]), ["__typename": "AdPost", "id": "t3_zz"], feed.node("t3_other"), feed.node(a[0]),
            ]]])
        }
        XCTAssertEqual(output.feedIDs, a, "in feed order, not the batch's")
    }

    // MARK: - Feed replies that decline

    func testFeedRepliesThatDecline() throws {
        let good: [String: Any] = ["edges": [["node": FeedFake.post("t3_a")]],
                                   "pageInfo": ["endCursor": "", "hasNextPage": false]]
        var noPageInfo = good
        noPageInfo["pageInfo"] = NSNull()
        var noEdges = good
        noEdges["edges"] = NSNull()
        var noFlag = good
        noFlag["pageInfo"] = ["endCursor": ""]
        let cases: [(Any, String)] = [
            // An unknown, banned or private subreddit.
            (["data": ["subredditV3": NSNull()]], "not-found"),
            (["data": ["subredditV3": ["elements": NSNull()]]], "failed"),
            (["data": ["subredditV3": ["elements": noPageInfo]]], "failed"),
            (["data": ["subredditV3": ["elements": noEdges]]], "failed"),
            (["data": ["subredditV3": ["elements": noFlag]]], "failed"),
            (["data": ["subredditV3": "x"]], "failed"),
            (["data": ["homeV3": ["elements": good]]], "failed"),
            (["data": NSNull()], "failed"),
            (["data": ["subredditV3": ["elements": good]], "errors": [["message": "boom"]]], "failed"),
            (["errors": [["message": "x", "extensions": ["code": "PERSISTED_QUERY_NOT_FOUND"]]]], "stale-hash"),
            // More to come, and no cursor to ask for it with.
            (["data": ["subredditV3": ["elements": ["edges": [["node": FeedFake.post("t3_a")]],
                                                    "pageInfo": ["endCursor": "", "hasNextPage": true]]]]], "failed"),
            (["data": ["subredditV3": ["elements": ["edges": [["node": FeedFake.post("t3_a")]],
                                                    "pageInfo": ["endCursor": NSNull(), "hasNextPage": true]]]]], "failed"),
        ]
        for (body, code) in cases {
            var driver = Driver()
            let output = driver.run(path: path, query: [:]) { _ in .json(body) }
            XCTAssertEqual(output.code, code, "\(body)")
            XCTAssertEqual(driver.rounds.count, 1)
        }
        for (status, code) in [(429, "rate-limited"), (403, "failed"), (500, "failed"), (0, "failed")] {
            var driver = Driver()
            XCTAssertEqual(driver.run(path: path, query: [:]) { _ in StepReply(status: status, body: Data()) }.code, code)
        }
        var driver = Driver()
        let stale = driver.run(path: path, query: [:]) { _ in .json(["errors": [["message": "PersistedQueryNotFound"]]]) }
        XCTAssertTrue((stale["reason"] as? String)?.contains("SubredditFeedSdui") ?? false)
    }

    /// A null root on a later call declines too: nothing partial goes out.
    func testNullRootOnALaterCall() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 3)])
        var driver = Driver()
        var calls = 0
        let output = driver.run(path: path, query: [:]) { step in
            calls += 1
            return calls == 2 ? .json(["data": ["subredditV3": NSNull()]]) : feed.respond(step)
        }
        XCTAssertEqual(output.code, "not-found")
    }

    /// A 401 on a feed call is retried once with a new token, and the walk goes on.
    func testFeedCallRetriedAfter401() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 30)])
        var driver = Driver()
        var failed = false
        let output = driver.run(path: path, query: [:]) { step in
            if feed.feedCalls.count == 1, !failed {
                failed = true
                return StepReply(status: 401, body: Data())
            }
            return feed.respond(step)
        }
        XCTAssertEqual(output.feedIDs.count, 25)
        XCTAssertEqual(driver.rounds.map { $0[0].id }, ["1-1", "2-1", "2-1", "4-1"])
        XCTAssertEqual(driver.rounds.map { $0[0].retry }, [false, false, true, false])
    }

    // MARK: - The navigation session

    /// A first page's feed call carries a session made up for the walk: a
    /// UUID in capitals, never the fixtures' placeholder. Nothing else in
    /// `feedContextInput` changes, and the details call has none.
    func testFirstPageCarriesANewSession() throws {
        let feed = try FakeFeed(pages: [ids("a", 3)])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed).feedIDs, ids("a", 3))
        XCTAssertEqual(operations(driver), ["SubredditFeedSdui", "FeedPostDetailsByIds"])
        let call = try XCTUnwrap(feed.feedCalls.first)
        let session = FeedSession.check(call)

        var context = try XCTUnwrap(call.variables["feedContextInput"] as? [String: Any])
        XCTAssertEqual(context.removeValue(forKey: "navigationSessionId") as? String, session)
        var fixed = try XCTUnwrap(Operations.subredditFeedSdui.baseVariables["feedContextInput"] as? [String: Any])
        fixed.removeValue(forKey: "navigationSessionId")
        XCTAssertFalse(fixed.isEmpty)
        XCTAssertTrue(PostComparison.same(context, fixed), "\(context)")
        XCTAssertNil(driver.rounds.last?.first?.navigationSession)

        XCTAssertTrue(FeedSession.isCapitalUUID(FeedPage.newSession()))
        XCTAssertNotEqual(FeedPage.newSession(), FeedPage.newSession())
        XCTAssertFalse(FeedSession.isCapitalUUID("abcdef00-0000-4000-8000-000000000000"))
    }

    /// Every feed call of one request carries the same session. It travels
    /// in the request's state: emptying the store between rounds changes
    /// nothing.
    func testEveryFeedCallOfARequestCarriesTheSameSession() throws {
        let feed = try FakeFeed(pages: (1...6).map { ids("p\($0)x", 2) })
        let store = Store()
        var driver = Driver(store: store)
        let output = driver.run(path: path, query: ["limit": "25"]) { step in
            store.clearAll()
            return feed.respond(step)
        }
        XCTAssertEqual(output.feedIDs.count, 8)
        XCTAssertEqual(feed.feedCalls.count, FeedPage.maxFeedCalls)
        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(Set(sessions).count, 1, "\(sessions)")
    }

    /// A walk's later pages carry the session of its first: a page that
    /// starts with leftovers and goes on from the cursor stored with them,
    /// and a page whose cursor is the `after` Houston decoded from the
    /// server's.
    func testLaterPagesCarryTheWalksSession() throws {
        let a = ids("a", 6), b = ids("b", 25), c = ids("c", 25)
        let feed = try FakeFeed(pages: [a, b, c, ids("d", 3)])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "25"]).feedAfter, b[18])
        XCTAssertEqual(run(&driver, feed, ["limit": "25", "after": b[18]]).feedAfter, c[18])
        XCTAssertNil(run(&driver, feed, ["limit": "25", "after": c[18]]).feedAfter)
        XCTAssertEqual(feed.cursors, [nil, FeedFake.base64(a[5]), FeedFake.base64(b[24]), FeedFake.base64(c[24])])
        let withLeftovers = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(Set(withLeftovers).count, 1, "\(withLeftovers)")

        // No leftovers: each `after` is the decoded cursor of the page before.
        let exact = try FakeFeed(pages: [ids("e", 5), ids("f", 5), ids("g", 5)])
        var other = Driver()
        XCTAssertEqual(run(&other, exact, ["limit": "5"]).feedAfter, "t3_e5")
        XCTAssertEqual(run(&other, exact, ["limit": "5", "after": "t3_e5"]).feedAfter, "t3_f5")
        XCTAssertEqual(run(&other, exact, ["limit": "5", "after": "t3_f5"]).feedIDs, ids("g", 5))
        XCTAssertEqual(exact.cursors, [nil, FeedFake.base64("t3_e5"), FeedFake.base64("t3_f5")])
        let decoded = exact.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(Set(decoded).count, 1, "\(decoded)")
    }

    /// A request without `after` starts the walk over under a new session,
    /// and the pages after it carry that one, not the old walk's.
    func testStartingOverRenewsTheSession() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 3)])
        var driver = Driver()
        for _ in 1...2 {
            XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, "t3_a3")
            XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_a3"]).feedIDs, ids("b", 3))
        }
        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(sessions.count, 4)
        XCTAssertEqual(sessions[1], sessions[0])
        XCTAssertNotEqual(sessions[2], sessions[0], "the walk started over")
        XCTAssertEqual(sessions[3], sessions[2], "and its next page is asked under the new session")
    }

    /// A request with `after` whose walk has no session stored (here an app
    /// restart: an empty store) gets a new one, never the placeholder, and
    /// the page after it carries that one.
    func testAfterWithNoSessionStoredGetsANewOne() throws {
        let feed = try FakeFeed(pages: [ids("a", 3), ids("b", 3), ids("c", 3)])
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_a3"]).feedAfter, "t3_b3")
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_b3"]).feedIDs, ids("c", 3))
        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[1], sessions[0])

        // Another restart: the same `after` is asked under another session.
        var restarted = Driver()
        XCTAssertEqual(run(&restarted, feed, ["limit": "3", "after": "t3_a3"]).feedAfter, "t3_b3")
        XCTAssertNotEqual(FeedSession.check(try XCTUnwrap(feed.feedCalls.last)), sessions[0])
    }

    /// The session is kept as long as the walk's returned IDs: 10 minutes
    /// from the walk's last page. Past that the next page gets a new one.
    func testSessionExpiresWithTheWalk() throws {
        let feed = try FakeFeed(pages: (1...6).map { ids("p\($0)x", 3) })
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, "t3_p1x3")
        driver.now += 9 * 60
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p1x3"]).feedAfter, "t3_p2x3")
        // 9 more minutes: 18 from the first page, 9 from the last.
        driver.now += 9 * 60
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p2x3"]).feedAfter, "t3_p3x3")
        driver.now += 10 * 60 + 1
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p3x3"]).feedAfter, "t3_p4x3")
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": "t3_p4x3"]).feedAfter, "t3_p5x3")

        let sessions = feed.feedCalls.map { FeedSession.check($0) }
        XCTAssertEqual(sessions.count, 5)
        XCTAssertEqual(Set(sessions.prefix(3)).count, 1, "\(sessions)")
        XCTAssertNotEqual(sessions[3], sessions[0], "the walk expired, and its session with it")
        XCTAssertEqual(sessions[4], sessions[3])
    }

    // MARK: - The store

    /// Leftovers live 2 minutes. Past that the `after` is one Houston has
    /// nothing under, and its cursor is built from the fullname.
    func testLeftoversExpireAfterTwoMinutes() throws {
        let a = ids("a", 5)
        let feed = try FakeFeed(pages: [a, ids("b", 2)])
        feed.pages[FeedFake.base64(a[2])] = .init(units: ids("c", 2).map(FeedFake.post), endCursor: "", hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, a[2])

        driver.now += 119
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": a[2]]).feedIDs, [a[3], a[4], "t3_b1"])

        driver.now += 2
        let late = run(&driver, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64(a[2]))
        XCTAssertEqual(late.feedIDs, ids("c", 2))
    }

    /// The walk's returned IDs live 10 minutes from its last page.
    func testReturnedIDsExpireTenMinutesAfterTheLastPage() throws {
        let a = ids("a", 2)
        let feed = try FakeFeed()
        feed.pages[""] = .init(units: a.map(FeedFake.post), endCursor: FeedFake.base64(a[1]), hasNextPage: true)
        feed.pages[FeedFake.base64(a[1])] = .init(units: [a[0], "t3_b1"].map(FeedFake.post),
                                                  endCursor: FeedFake.base64("t3_b1"), hasNextPage: true)
        feed.pages[FeedFake.base64("t3_b1")] = .init(units: [a[1], "t3_c1"].map(FeedFake.post), endCursor: "",
                                                     hasNextPage: false)
        var driver = Driver()
        XCTAssertEqual(run(&driver, feed, ["limit": "2"]).feedIDs, a)
        driver.now += 9 * 60
        XCTAssertEqual(run(&driver, feed, ["limit": "1", "after": a[1]]).feedIDs, ["t3_b1"], "a1 was returned")
        // 9 more minutes: 18 from the first page, 9 from the last.
        driver.now += 9 * 60
        XCTAssertEqual(run(&driver, feed, ["limit": "5", "after": "t3_b1"]).feedIDs, ["t3_c1"], "a2 was returned")
        driver.now += 10 * 60 + 1
        XCTAssertEqual(run(&driver, feed, ["limit": "5", "after": "t3_b1"]).feedIDs, [a[1], "t3_c1"],
                       "the list is gone: nothing is dropped as a duplicate")
    }

    /// At most 1,000 returned IDs per walk; the oldest go first.
    func testReturnedIDsAreCapped() throws {
        let pages = (1...12).map { ids("p\($0)x", 100) }
        let feed = try FakeFeed(pages: pages)
        var driver = Driver()
        var after: String?
        for page in pages {
            var query = ["limit": "100"]
            query["after"] = after
            let output = run(&driver, feed, query)
            XCTAssertEqual(output.feedIDs, page)
            after = output.feedAfter ?? page.last
        }
        // A reply repeating the first page (dropped from the list), the third
        // (still in it) and something new.
        let cursor = FeedFake.base64("t3_far")
        feed.pages[cursor] = .init(units: [pages[0][0], pages[1][99], pages[2][0], pages[11][5], "t3_new1"].map(FeedFake.post),
                                   endCursor: "", hasNextPage: false)
        let output = run(&driver, feed, ["limit": "100", "after": "t3_far"])
        XCTAssertEqual(output.feedIDs, [pages[0][0], pages[1][99], "t3_new1"])
    }

    /// One account's leftovers, returned IDs and session never serve another's request.
    func testAccountsShareNothing() throws {
        let a = ids("a", 5)
        let feed = try FakeFeed(pages: [a])
        feed.pages[FeedFake.base64(a[2])] = .init(units: [a[0], "t3_o1"].map(FeedFake.post), endCursor: "",
                                                  hasNextPage: false)
        let store = Store()
        var driver = Driver(store: store)
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, a[2])

        var other = Driver(store: store)
        other.account = "t2_other"
        let output = run(&other, feed, ["limit": "3", "after": a[2]])
        XCTAssertEqual(feed.cursors.last!, FeedFake.base64(a[2]), "no leftovers for this account")
        XCTAssertEqual(output.feedIDs, [a[0], "t3_o1"], "and nothing returned to it yet")
        XCTAssertEqual(feed.detailCalls.last, [a[0], "t3_o1"], "nor the other account's posts")
        XCTAssertNotEqual(FeedSession.check(feed.feedCalls[1]), FeedSession.check(feed.feedCalls[0]),
                          "nor the other account's session")

        store.clear(account: driver.account)
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": a[2]]).feedIDs, [a[0], "t3_o1"])
        XCTAssertNotEqual(FeedSession.check(feed.feedCalls[2]), FeedSession.check(feed.feedCalls[0]),
                          "the cleared account's session went with its walk")
    }

    /// Nothing a request needs between rounds comes from the store: with the
    /// store emptied after every round, the page is the same.
    func testStateCarriesTheRequestBetweenRounds() throws {
        let a = ids("a", 5), b = ids("b", 4)
        let feed = try FakeFeed(pages: [a, b])
        let store = Store()
        var driver = Driver(store: store)
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, a[2])
        let output = driver.run(path: path, query: ["limit": "4", "after": a[2]]) { step in
            store.clearAll()
            return feed.respond(step)
        }
        XCTAssertEqual(output.feedIDs, [a[3], a[4], b[0], b[1]])
        XCTAssertEqual(output.feedAfter, b[1])
    }

    /// Entries are counted against the keys' cap, not the posts'.
    func testStoreTables() {
        XCTAssertEqual(Store.Table.feedLeftovers.lifetime, 120)
        XCTAssertEqual(Store.Table.feedWalks.lifetime, 600)
        for table in [Store.Table.feedLeftovers, .feedWalks] {
            XCTAssertEqual(table.capGroup, .keys)
            XCTAssertNil(table.entityPrefix)
        }
    }

    /// Forgetting a post evicts the post, never a feed's leftovers or list.
    func testForgetLeavesFeedEntries() throws {
        let a = ids("a", 5)
        let feed = try FakeFeed(pages: [a])
        let store = Store()
        var driver = Driver(store: store)
        XCTAssertEqual(run(&driver, feed, ["limit": "3"]).feedAfter, a[2])
        XCTAssertEqual(store.count(.keys), 2)
        store.forget(a, account: driver.account)
        XCTAssertEqual(store.count(.keys), 2)
        XCTAssertEqual(store.count(.posts), 0)
        XCTAssertEqual(run(&driver, feed, ["limit": "3", "after": a[2]]).feedIDs, [a[3], a[4]])
    }
}
