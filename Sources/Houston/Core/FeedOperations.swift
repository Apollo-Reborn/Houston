// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The operations behind the feed endpoints and `/r/<sub>/about.json`. As in
/// `Operations.swift`, each hash and variable set is copied from the fixture
/// request file named on it; `FeedOperationsTests` checks them against those
/// files.
///
/// The feed requests carry values the Reddit app fills per session
/// (`sessionStartTime`, `feedCorrelationId`, the seen counts). The spec says
/// to copy the fixture's variables, so they go out exactly as captured.
///
/// The one exception is `feedContextInput.navigationSessionId`
/// (`spec/endpoints/subreddit-listing.md` "The navigation session"): the
/// fixtures hold the scrubber's placeholder, which is never sent, so no
/// operation here has the key. `FeedPage` sets each walk's own on every feed
/// call.
extension Operations {
    /// `SubredditFeedSdui`: a subreddit's feed (`spec/endpoints/subreddit-listing.md`
    /// "Calls"). Variables from
    /// `fixtures/subreddit-feed-sorts/replay-desktop-web/03-SubredditFeedSdui.request.json`,
    /// without the ones Houston sets: `subredditName`, `sort`, `time` (none for
    /// `BEST`), the navigation session and, on later pages, `after`.
    /// `filterPosts` stays empty and no top-level `distance` is sent.
    static let subredditFeedSdui = GraphQLOperation(
        name: "SubredditFeedSdui",
        hash: "0b4c990579233fff26215d822bef88e8a1db39ee670a3025fd6864e930e82477",
        baseVariables: [
            "adContextInput": [
                "appTrackingTransparencyStatus": "RESTRICTED",
                "clientSignalSessionData": [
                    "adsSeenCount": 2,
                    "sessionStartTime": "2026-11-26T05:30:01.579603+0000",
                    "totalPostsSeenCount": 9,
                ] as JSONObject,
                "deviceAdId": "00000000-0000-0000-0000-000000000000",
                "displaySource": "ONBOARDING",
                "feedSlotIndexData": [
                    "adsSeenCount": 0,
                    "feedCorrelationId": "D576C36B-2574-4143-8BE5-7A97D64583EE",
                    "postsSeenCount": 0,
                ] as JSONObject,
                "forceAds": JSONObject(),
                "layout": "CARD",
            ] as JSONObject,
            "feedContextInput": [
                "enabledFeatures": [Any](),
                "experimentOverrides": [
                    [
                        "experimentName": "polls_in_feeds_ios",
                        "experimentVariant": "enabled",
                    ] as JSONObject,
                ] as [Any],
                "filterPosts": [Any](),
                "layout": "CARD",
                "recentlyCreatedPost": "",
                "themeMode": "DARK",
            ] as JSONObject,
            "includeAuthorProfileExemptedExperiments": true,
            "includeCarouselCommunityRecommendations": true,
            "includeCommentCTA": false,
            "includeCommunityRecommendations": true,
            "includeContentForwardCommunityRecommendations": true,
            "includeFeedAIInfo": false,
            "includeFeedTrend": false,
            "includeInterestTags": false,
            "includeIsCrosspostable": true,
            "includeLinkTitle": false,
            "includeLinkedComment": true,
            "includeMediaAuth": false,
            "includeOnboardingFeedUnit": false,
            "includePlaybackMp4s": true,
            "includePodcast": false,
            "includePollsInFeeds": true,
            "includePostCarousel": false,
            "includePostPreviewComponent": false,
            "includePostPreviewContent": false,
            "includePostPreviewTrend": false,
            "includePostStatsCell": true,
            "includeProfileFeedElements": false,
            "includeProfileFeedUpsellUnit": false,
            "includePublisherAttribution": false,
            "includeRankedCommunityFeedElement": false,
            "includeRankingMetadata": false,
            "includeRepostCount": true,
            "includeRepostInnerPostType": true,
            "includeSearchTrendingFeedUnit": false,
            "includeTaxonomyTopicsFeedElement": false,
            "includeTopicGroupFeedElement": false,
            "includeVideoRecommendationsCarousel": false,
            "isLoggedIn": true,
            "mobileContextInput": [
                "autoplay": true,
            ] as JSONObject,
            "skipVerificationStatus": false,
        ],
        root: "subredditV3"
    )

    /// `PopularFeedSdui`: r/popular (`spec/endpoints/popular.md`). Variables
    /// from `fixtures/popular-feed/replay-desktop-web/01-PopularFeedSdui.request.json`,
    /// `sort: BEST` included; Houston sets only the navigation session and,
    /// on later pages, `after`.
    static let popularFeedSdui = GraphQLOperation(
        name: "PopularFeedSdui",
        hash: "999019e1909a8baaa807ce7c7b487affccaadf9bade0dc5ad62db6acbdf087bf",
        baseVariables: [
            "adContextInput": [
                "appTrackingTransparencyStatus": "RESTRICTED",
                "clientSignalSessionData": [
                    "adsSeenCount": 8,
                    "sessionStartTime": "2026-11-26T05:29:27.523638+0000",
                    "totalPostsSeenCount": 45,
                ] as JSONObject,
                "deviceAdId": "00000000-0000-0000-0000-000000000000",
                "displaySource": "ONBOARDING",
                "feedSlotIndexData": [
                    "adsSeenCount": 0,
                    "feedCorrelationId": "314CD097-525C-4279-90FE-0B99EE69DAD0",
                    "postsSeenCount": 0,
                ] as JSONObject,
                "forceAds": JSONObject(),
                "layout": "CARD",
            ] as JSONObject,
            "feedContextInput": [
                "contentType": "ALL",
                "enabledFeatures": [Any](),
                "experimentOverrides": [
                    [
                        "experimentName": "polls_in_feeds_ios",
                        "experimentVariant": "enabled",
                    ] as JSONObject,
                    [
                        "experimentName": "ios_sdc_text_migration",
                        "experimentVariant": "enabled",
                    ] as JSONObject,
                ] as [Any],
                "filterPosts": [Any](),
                "layout": "CARD",
                "recentlyCreatedPost": "",
                "themeMode": "DARK",
            ] as JSONObject,
            "filterPosts": [Any](),
            "includeAuthorProfileExemptedExperiments": true,
            "includeCarouselCommunityRecommendations": false,
            "includeCommentCTA": false,
            "includeCommunityRecommendations": false,
            "includeContentForwardCommunityRecommendations": false,
            "includeFeedAIInfo": false,
            "includeFeedTrend": false,
            "includeInterestTags": false,
            "includeIsCrosspostable": true,
            "includeLinkTitle": false,
            "includeLinkedComment": true,
            "includeMediaAuth": false,
            "includeOnboardingFeedUnit": false,
            "includePlaybackMp4s": true,
            "includePodcast": false,
            "includePollsInFeeds": true,
            "includePostCarousel": false,
            "includePostPreviewComponent": true,
            "includePostPreviewContent": true,
            "includePostPreviewTrend": false,
            "includePostStatsCell": false,
            "includeProfileFeedElements": false,
            "includeProfileFeedUpsellUnit": false,
            "includePublisherAttribution": false,
            "includeRankedCommunityFeedElement": false,
            "includeRankingMetadata": false,
            "includeRepostCount": true,
            "includeRepostInnerPostType": true,
            "includeSearchTrendingFeedUnit": false,
            "includeTaxonomyTopicsFeedElement": false,
            "includeTopicGroupFeedElement": false,
            "includeVideoRecommendationsCarousel": false,
            "isLoggedIn": true,
            "mobileContextInput": [
                "autoplay": true,
            ] as JSONObject,
            "skipVerificationStatus": false,
            "sort": "BEST",
        ],
        root: "popularV3"
    )

    /// `FollowingFeed`: the front page (`spec/endpoints/front-page.md`).
    /// Variables from
    /// `fixtures/following-feed/replay-desktop-web/01-FollowingFeed.request.json`,
    /// `sort: BEST` included; Houston sets only the navigation session and,
    /// on later pages, `after`.
    static let followingFeed = GraphQLOperation(
        name: "FollowingFeed",
        hash: "28296afc0d76d87009f94e741caa34ec13057b0fdde7b578cc16b5fb6ee377b2",
        baseVariables: [
            "adContextInput": [
                "appTrackingTransparencyStatus": "RESTRICTED",
                "clientSignalSessionData": [
                    "adsSeenCount": 6,
                    "sessionStartTime": "2026-11-26T05:29:15.979287+0000",
                    "totalPostsSeenCount": 38,
                ] as JSONObject,
                "deviceAdId": "00000000-0000-0000-0000-000000000000",
                "displaySource": "ONBOARDING",
                "feedSlotIndexData": [
                    "adsSeenCount": 0,
                    "feedCorrelationId": "B460DF59-87BA-478E-859C-A1D378648DEC",
                    "postsSeenCount": 0,
                ] as JSONObject,
                "forceAds": JSONObject(),
                "layout": "CARD",
            ] as JSONObject,
            "feedContextInput": [
                "contentType": "ALL",
                "enabledFeatures": [Any](),
                "experimentOverrides": [
                    [
                        "experimentName": "polls_in_feeds_ios",
                        "experimentVariant": "enabled",
                    ] as JSONObject,
                    [
                        "experimentName": "ios_sdc_text_migration",
                        "experimentVariant": "enabled",
                    ] as JSONObject,
                ] as [Any],
                "filterPosts": [Any](),
                "homeVariant": "FOLLOWING",
                "layout": "CARD",
                "recentlyCreatedPost": "",
                "themeMode": "DARK",
            ] as JSONObject,
            "filterPosts": [Any](),
            "includeAuthorProfileExemptedExperiments": true,
            "includeCarouselCommunityRecommendations": true,
            "includeCommentCTA": false,
            "includeCommunityRecommendations": true,
            "includeContentForwardCommunityRecommendations": false,
            "includeFeedAIInfo": false,
            "includeFeedTrend": true,
            "includeInterestTags": false,
            "includeIsCrosspostable": true,
            "includeLinkTitle": false,
            "includeLinkedComment": true,
            "includeMediaAuth": false,
            "includeOnboardingFeedUnit": true,
            "includePlaybackMp4s": true,
            "includePodcast": false,
            "includePollsInFeeds": true,
            "includePostCarousel": true,
            "includePostPreviewComponent": true,
            "includePostPreviewContent": true,
            "includePostPreviewTrend": true,
            "includePostStatsCell": false,
            "includeProfileFeedElements": false,
            "includeProfileFeedUpsellUnit": false,
            "includePublisherAttribution": false,
            "includeRankedCommunityFeedElement": true,
            "includeRankingMetadata": false,
            "includeRepostCount": true,
            "includeRepostInnerPostType": true,
            "includeSearchTrendingFeedUnit": true,
            "includeTaxonomyTopicsFeedElement": true,
            "includeTopicGroupFeedElement": true,
            "includeVideoRecommendationsCarousel": false,
            "isLoggedIn": true,
            "mobileContextInput": [
                "autoplay": true,
            ] as JSONObject,
            "skipVerificationStatus": false,
            "sort": "BEST",
        ],
        root: "homeV3"
    )

    /// `SubredditsForNames`: subreddits' details by name
    /// (`spec/endpoints/subreddit-about.md`). Variables from
    /// `fixtures/subreddit-feed/replay-desktop-web/01-SubredditsForNames.request.json`;
    /// Houston sets `names`.
    static let subredditsForNames = GraphQLOperation(
        name: "SubredditsForNames",
        hash: "5350dc6a2c35da419f49a981620f2e01a5f285d6be58967dbbd396394091ee17",
        baseVariables: [
            "featureVariantNames": ["mod_guide_subreddit_rollout"],
            "includeCommunityPermissions": true,
            "includeCommunityStats": true,
            "includeContentRecommendations": false,
            "includeFeatureVariants": true,
            "includeManuallyExposedFeatureVariants": true,
            "manuallyExposedFeatureVariantNames": [
                "cbf_nov26_apr27_subreddit_experiment_holdout",
                "new_community_guidance_checklists_m1",
                "member_invite_flow_recommendations",
            ],
        ],
        root: "subredditsInfoByNames"
    )

    /// `FetchStructuredStyleAndWidgets`: a subreddit's styles and sidebar,
    /// of which `/r/<sub>/about.json` uses only the 256 px `styles.icon`
    /// (`spec/endpoints/subreddit-about.md` "Calls"). Variables from
    /// `fixtures/subreddit-feed-sorts/replay-desktop-web/02-FetchStructuredStyleAndWidgets.request.json`;
    /// Houston sets `name`.
    static let fetchStructuredStyleAndWidgets = GraphQLOperation(
        name: "FetchStructuredStyleAndWidgets",
        hash: "22090e17338fcc31f3b7a43d95fc18d0c16fe8d03205d026e3c7d1ef76e78553",
        baseVariables: [
            "headerIconSize": NSNull(),
            "includeHeaderIcon": false,
            "subredditIconSize": ["width": 256] as JSONObject,
        ],
        root: "subredditInfoByName"
    )
}

extension Engine {
    /// The feed endpoints, in routing order. Their paths don't overlap.
    static let feedEndpoints: [Endpoint.Type] = [
        SubredditAbout.self, Popular.self, SubredditListing.self, FrontPage.self,
    ]

    /// The operations the feed endpoints send besides `FeedPostDetailsByIds`.
    static let feedOperations: [GraphQLOperation] = [
        Operations.subredditFeedSdui, Operations.popularFeedSdui, Operations.followingFeed,
        Operations.subredditsForNames, Operations.fetchStructuredStyleAndWidgets,
    ]
}
