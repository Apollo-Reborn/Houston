// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
@testable import Houston
import XCTest

/// The requests the feed endpoints and `/r/<sub>/about.json` send are the
/// fixture requests their specs name, variable for variable, except a feed
/// call's navigation session, which is the walk's own
/// (`spec/endpoints/subreddit-listing.md` "The navigation session").
/// (`TransportTests.testHashesMatchEveryFixture` checks every captured hash
/// of every operation in `Engine.operations`, these included.)
final class FeedOperationsTests: XCTestCase {
    /// The variables of the `index`th captured call of `operation` in a fixture.
    private func captured(_ folder: String, _ operation: String, _ index: Int) throws -> [String: Any] {
        let calls = try Fixture(folder).calls.filter { $0.operation == operation }
        XCTAssertGreaterThan(calls.count, index, "\(folder) \(operation)")
        return calls[index].variables
    }

    /// Every step of a request run to its end, each answered by `respond`.
    private func steps(_ path: String, _ query: [String: String],
                       respond: (EmittedStep) -> StepReply) -> [EmittedStep] {
        var driver = Driver()
        _ = driver.run(path: path, query: query, respond: respond)
        return driver.rounds.flatMap { $0 }
    }

    /// A feed step's variables as its fixture request holds them: the
    /// navigation session, which must be one Houston made up (checked here),
    /// swapped for the scrubber's placeholder. Every other variable stays as
    /// sent, `feedContextInput`'s others included, so comparing the result
    /// with the fixture still catches any drift.
    private func scrubbed(_ step: EmittedStep, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
        FeedSession.check(step, file: file, line: line)
        return step.variables(navigationSession: FeedSession.placeholder)
    }

    func testEngineKnowsTheOperations() {
        for operation in [Operations.subredditFeedSdui, Operations.popularFeedSdui, Operations.followingFeed,
                          Operations.subredditsForNames, Operations.fetchStructuredStyleAndWidgets] {
            XCTAssertEqual(Engine.operations[operation.name]?.hash, operation.hash, operation.name)
        }
        XCTAssertEqual(Operations.subredditFeedSdui.root, "subredditV3")
        XCTAssertEqual(Operations.popularFeedSdui.root, "popularV3")
        XCTAssertEqual(Operations.followingFeed.root, "homeV3")
        XCTAssertEqual(Operations.subredditsForNames.root, "subredditsInfoByNames")
        XCTAssertEqual(Operations.fetchStructuredStyleAndWidgets.root, "subredditInfoByName")
    }

    /// The fixtures' navigation session is the scrubber's placeholder, which
    /// is never sent: no feed operation holds one, so a feed call can only
    /// carry the session `FeedPage` sets.
    func testNoFeedOperationHoldsANavigationSession() throws {
        for operation in [Operations.subredditFeedSdui, Operations.popularFeedSdui, Operations.followingFeed] {
            let context = try XCTUnwrap(operation.baseVariables["feedContextInput"] as? [String: Any], operation.name)
            XCTAssertNil(context["navigationSessionId"], operation.name)
            let variables = String(decoding: JSON.encode(operation.baseVariables), as: UTF8.self)
            XCTAssertFalse(variables.contains(FeedSession.placeholder), operation.name)
        }
    }

    /// `SubredditFeedSdui`: the first call is
    /// `subreddit-feed-sorts/replay-desktop-web/03` but for the session. The
    /// second is its `05` without the top-level `distance`, which only that
    /// replay request ever sent.
    func testSubredditFeedRequests() throws {
        let folder = "subreddit-feed-sorts/replay-desktop-web"
        let first = try captured(folder, "SubredditFeedSdui", 0)
        var second = try captured(folder, "SubredditFeedSdui", 1)
        XCTAssertEqual(second.removeValue(forKey: "distance") as? Int, 3)
        let replay = try FeedReplay(folder)

        let steps = steps("/r/oddlysatisfying/hot.json", ["limit": "25", "raw_json": "1"]) {
            try! replay.respond($0)
        }
        XCTAssertEqual(steps.map(\.operation), ["SubredditFeedSdui", "SubredditFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertEqual((first["feedContextInput"] as? [String: Any])?["navigationSessionId"] as? String,
                       FeedSession.placeholder, "what the fixture holds")
        XCTAssertTrue(PostComparison.same(scrubbed(steps[0]), first), "\(steps[0].variables)")
        XCTAssertTrue(PostComparison.same(scrubbed(steps[1]), second), "\(steps[1].variables)")
        XCTAssertEqual(steps[0].navigationSession, steps[1].navigationSession, "one request, one session")

        // `BEST` has no `time`, as in the app's own request (`subreddit-feed`).
        let best = try captured("subreddit-feed/replay-desktop-web", "SubredditFeedSdui", 0)
        XCTAssertNil(best["time"])
        let bestStep = self.steps("/r/TestSubreddit/best.json", [:]) { try! replay.respond($0) }[0]
        XCTAssertEqual(Set(bestStep.variables.keys), Set(best.keys))
        XCTAssertEqual(bestStep.variables["sort"] as? String, best["sort"] as? String)
        XCTAssertEqual(bestStep.variables["subredditName"] as? String, best["subredditName"] as? String)
    }

    /// `PopularFeedSdui`: `popular-feed/replay-desktop-web/01`, then `03`
    /// (the same plus `after`), but for the session.
    func testPopularFeedRequests() throws {
        let folder = "popular-feed/replay-desktop-web"
        let replay = try FeedReplay(folder)
        let steps = steps("/r/popular/hot.json", ["limit": "25", "raw_json": "1"]) {
            try! replay.respond($0)
        }
        XCTAssertEqual(steps.map(\.operation), ["PopularFeedSdui", "PopularFeedSdui", "FeedPostDetailsByIds"])
        XCTAssertTrue(PostComparison.same(scrubbed(steps[0]), try captured(folder, "PopularFeedSdui", 0)))
        XCTAssertTrue(PostComparison.same(scrubbed(steps[1]), try captured(folder, "PopularFeedSdui", 1)))
        XCTAssertEqual(steps[0].navigationSession, steps[1].navigationSession)
        XCTAssertEqual(steps[0].variables["sort"] as? String, "BEST")
        XCTAssertEqual(steps[0].variables["filterPosts"] as? [String], [])
        XCTAssertNil(steps[1].variables["distance"])
    }

    /// `FollowingFeed`: `following-feed/replay-desktop-web/01`, then `03`,
    /// but for the session.
    func testFollowingFeedRequests() throws {
        let folder = "following-feed/replay-desktop-web"
        let replay = try FeedReplay(folder)
        let steps = steps("/best.json", ["limit": "25", "raw_json": "1"]) { try! replay.respond($0) }
        XCTAssertEqual(steps.map(\.operation), ["FollowingFeed", "FollowingFeed", "FeedPostDetailsByIds"])
        XCTAssertTrue(PostComparison.same(scrubbed(steps[0]), try captured(folder, "FollowingFeed", 0)))
        XCTAssertTrue(PostComparison.same(scrubbed(steps[1]), try captured(folder, "FollowingFeed", 1)))
        XCTAssertEqual(steps[0].navigationSession, steps[1].navigationSession)
        XCTAssertEqual(steps[0].variables["sort"] as? String, "BEST")
        XCTAssertEqual((steps[0].variables["feedContextInput"] as? [String: Any])?["homeVariant"] as? String, "FOLLOWING")
    }

    /// `SubredditsForNames` and `FetchStructuredStyleAndWidgets`:
    /// `subreddit-feed/replay-desktop-web/01` and `02` exactly, and the same
    /// with another name in `subreddit-feed-sorts`.
    func testSubredditAboutRequests() throws {
        for (folder, path) in [("subreddit-feed/replay-desktop-web", "/r/TestSubreddit/about.json"),
                               ("subreddit-feed-sorts/replay-desktop-web", "/r/oddlysatisfying/about.json")] {
            let replay = try FeedReplay(folder)
            let steps = steps(path, ["raw_json": "1", "api_type": "json"]) { try! replay.respond($0) }
            XCTAssertEqual(steps.map(\.operation), ["SubredditsForNames", "FetchStructuredStyleAndWidgets"])
            XCTAssertTrue(PostComparison.same(steps[0].variables, try captured(folder, "SubredditsForNames", 0)), folder)
            XCTAssertTrue(PostComparison.same(steps[1].variables,
                                              try captured(folder, "FetchStructuredStyleAndWidgets", 0)), folder)
        }
    }

    /// The feed details call is the one `/api/info.json` sends: the captured
    /// request, with the page's IDs.
    func testFeedDetailsRequest() throws {
        let folder = "subreddit-feed-sorts/replay-desktop-web"
        let replay = try FeedReplay(folder)
        var driver = Driver()
        _ = try driver.run(path: "/r/oddlysatisfying/new.json", query: ["limit": "7"], respond: replay.respond)
        let details = try XCTUnwrap(driver.rounds.last?.first)
        XCTAssertEqual(details.operation, "FeedPostDetailsByIds")
        // The capture's details call after its New feed call asked for the same posts.
        let capturedCalls = try Fixture(folder).calls.filter { $0.operation == "FeedPostDetailsByIds" }
        XCTAssertTrue(capturedCalls.contains { PostComparison.same($0.variables, details.variables) })
    }
}
