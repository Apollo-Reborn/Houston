// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The GraphQL operations Houston sends. Each hash and variable set is copied
/// from the fixture request file named on it (`spec/transport.md` "Hash",
/// "Variables"); `TransportTests` checks them against those files.
enum Operations {
    /// `FeedPostDetailsByIds`. Variables from
    /// `fixtures/api-info/ios-2026.46.0-2026-11-24/01-FeedPostDetailsByIds.request.json`; Houston sets `ids`.
    static let feedPostDetailsByIds = GraphQLOperation(
        name: "FeedPostDetailsByIds",
        hash: "9a850d8edd30f4753731249f1feb895afdc9c45963f84e4a953a297778e2b63c",
        baseVariables: [
            "featureVariantNames": ["mod_guide_subreddit_rollout"],
            "includeAuthorProfileExemptedExperiments": true,
            "includeCommentPostUnits": false,
            "includeCommunityPermissions": true,
            "includeCurrentUserAwards": true,
            "includeDeletedPostInfo": true,
            "includeDeletedPostSharePermalink": true,
            "includeDownloadCount": true,
            "includeFeatureVariants": true,
            "includeFeedTrend": false,
            "includeIsTextEditable": true,
            "includeLinkTitle": false,
            "includeLinkedCommentInfo": true,
            "includeMediaAuth": false,
            "includePlaybackMp4s": true,
            "includePostAIDisclosure": false,
            "includePostAIInfoSheetContent": false,
            "includeProfileFlair": false,
            "includePublisherAttribution": false,
            "includeRepostCount": true,
            "includeSocialProofViewCount": false,
            "includeSubredditBackgroundColor": false,
            "includeSubredditChannelsState": true,
        ],
        root: "postsInfoByIds"
    )

    /// `PostInfoById`. Variables from
    /// `fixtures/api-info/replay-desktop-web/02-PostInfoById.request.json`; Houston sets `id`.
    static let postInfoById = GraphQLOperation(
        name: "PostInfoById",
        hash: "6e540585f549b78b3653508a7b1e5792b6ad476ef424a7c433e7b0d5935743ef",
        baseVariables: [
            "featureVariantNames": ["mod_guide_subreddit_rollout"],
            "includeAllowedMediaInComments": true,
            "includeAuthorProfileExemptedExperiments": true,
            "includeAutomatedFeedback": true,
            "includeCommunityPermissions": true,
            "includeCurrentUserAwards": true,
            "includeDeletedPostSharePermalink": true,
            "includeDownloadCount": true,
            "includeFeatureVariants": true,
            "includeFeedTrend": true,
            "includeIsTextEditable": true,
            "includeLinkTitle": false,
            "includeLinkedCommentInfo": true,
            "includeLiveConversations": true,
            "includeMediaAuth": false,
            "includeMediaPermissions": true,
            "includePlaybackMp4s": true,
            "includePostAIDisclosure": false,
            "includePostAIInfoSheetContent": false,
            "includePostTombstone": true,
            "includeProfileFlair": false,
            "includePublisherAttribution": false,
            "includeRepostCount": true,
            "includeSocialProofViewCount": false,
            "includeSubredditBackgroundColor": false,
            "includeSubredditChannelsState": true,
        ],
        root: "postInfoById"
    )

    /// `SubredditsInfoByIds`. From the request template
    /// `catalog/android-2026.46.0/SubredditsInfoByIds.request.json`, replayed
    /// in `fixtures/subreddit-lookup/replay-android-web/01-SubredditsInfoByIds.request.json`;
    /// it has no variables besides `ids`, which Houston sets.
    static let subredditsInfoByIds = GraphQLOperation(
        name: "SubredditsInfoByIds",
        hash: "e81f4c05ea12d31089d794d8c7f8030669b8a3971349c037edf11934852b6b8f",
        baseVariables: [:],
        root: "subredditsInfoByIds"
    )

    /// `PostComments` (Android). From the request template
    /// `catalog/android-2026.46.0/PostComments.request.json`, replayed in
    /// `fixtures/post-detail-android/replay-android-web/01-PostComments.request.json`.
    /// Houston sets `id` and `sortType`, and per request form `count`, `after`,
    /// `maxDepth`, `focusedCommentContext` and `numParents`
    /// (`spec/endpoints/comments.md` "Calls", `spec/endpoints/morechildren.md` "Calls").
    static let postComments = GraphQLOperation(
        name: "PostComments",
        hash: "8c657ab0d49589c62b5878c7654547c6bdfeab0158f948b9812595288c6a3f8f",
        baseVariables: [
            "includeCommentsHtmlField": false,
            "includeConsistencyToken": false,
            "includePremiumAvatarTreatment": false,
        ],
        root: "postInfoById"
    )
}
