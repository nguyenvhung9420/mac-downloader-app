import XCTest
@testable import MacDownloaderCore

final class FacebookParserTests: XCTestCase {
    func testDecodeStoryToken() {
        XCTAssertEqual(
            FacebookExtractor.decodeStoryToken("UzpfSVNDOjExMjQ1MjIwODM3NTg3NjY="),
            "1124522083758766"
        )
        XCTAssertEqual(
            FacebookExtractor.decodeStoryToken("UzpfSVNDOjE1MjI4NzA5NDI5OTMyNjY="),
            "1522870942993266"
        )
        XCTAssertNil(FacebookExtractor.decodeStoryToken(""))
    }

    func testParseDashMPD() {
        let mpd = """
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011">
          <Period>
            <AdaptationSet mimeType="video/mp4">
              <Representation id="1" bandwidth="500000">
                <BaseURL>https://video.fbcdn.net/sd.mp4</BaseURL>
              </Representation>
              <Representation id="2" bandwidth="2400000">
                <BaseURL>https://video.fbcdn.net/hd.mp4</BaseURL>
              </Representation>
            </AdaptationSet>
            <AdaptationSet contentType="audio">
              <Representation id="3" mimeType="audio/mp4" bandwidth="128000">
                <BaseURL>https://video.fbcdn.net/audio.mp4</BaseURL>
              </Representation>
            </AdaptationSet>
          </Period>
        </MPD>
        """
        let streams = FacebookExtractor.parseDashMPD(mpd)
        XCTAssertEqual(streams.count, 3)
        XCTAssertEqual(streams[1].bandwidth, 2_400_000)
        XCTAssertEqual(streams[1].url, "https://video.fbcdn.net/hd.mp4")
        XCTAssertEqual(streams[2].mimeType, "audio/mp4")
    }

    func testExtractFromStoryAndAlbumTraversalFiltering() {
        let story: [String: Any] = [
            "id": "pfbid02rnX7GhCvXJeU1TXBVHEGL51D3BY4c61",
            "actors": [["name": "Thỏ Tắm Nắng"]],
            "attachments": [
                [
                    "styles": [
                        "attachment": [
                            "all_subattachments": [
                                "count": 8,
                                "nodes": [
                                    [
                                        "url": "https://www.facebook.com/photo/?fbid=3391403857916673&set=pcb.3391403941249998",
                                        "media": [
                                            "id": "3391403857916673",
                                            "image": [
                                                "uri": "https://scontent.fbcdn.net/1.jpg",
                                                "width": 1284,
                                                "height": 1712,
                                            ],
                                        ],
                                    ]
                                ],
                            ]
                        ]
                    ]
                ]
            ],
        ]

        let extracted = FacebookExtractor.extractFromStory(story)
        XCTAssertEqual(extracted.expectedCount, 8)
        XCTAssertEqual(extracted.photos.count, 1)
        XCTAssertEqual(extracted.photos.first?.fbid, "3391403857916673")
        XCTAssertEqual(extracted.storyPCBSet, "pcb.3391403941249998")
        XCTAssertGreaterThanOrEqual(
            FacebookExtractor.scoreStoryCandidate(story, matchTokens: ["pfbid02rnX7GhCvXJeU1TXBVHEGL51D3BY4c61"]),
            115
        )

        // Photo page JSON with nextMedia.edges and container_story.legacy_story_hideable_id
        let photoPageJSON: [String: Any] = [
            "currMedia": [
                "__typename": "Photo",
                "id": "3391403847916674",
                "container_story": [
                    "legacy_story_hideable_id": "3391403941249998"
                ],
                "viewer_image": [
                    "uri": "https://scontent.fbcdn.net/full.jpg",
                    "width": 1284,
                    "height": 1712,
                ],
            ],
            "nextMedia": [
                "edges": [
                    ["node": ["__typename": "Photo", "id": "3391403851250007"]]
                ]
            ],
            "prevMedia": [
                "edges": [
                    ["node": ["__typename": "Photo", "id": "3392683517788707"]]
                ]
            ],
        ]

        let parsed = FacebookExtractor.parsePhotoPage(jsonScripts: [photoPageJSON], targetFBID: "3391403847916674")
        XCTAssertEqual(parsed.foundFBID, "3391403847916674")
        XCTAssertEqual(parsed.containerStoryID, "3391403941249998")
        XCTAssertEqual(parsed.imageURI, "https://scontent.fbcdn.net/full.jpg")
        XCTAssertEqual(parsed.nextIDs, ["3391403851250007", "3392683517788707"])
    }

    func testDownscaledImageDetection() {
        XCTAssertTrue(FacebookExtractor.isDownscaledFBImage(uri: "https://scontent.fbcdn.net/a.jpg", width: 720))
        XCTAssertTrue(FacebookExtractor.isDownscaledFBImage(uri: "https://scontent.fbcdn.net/a.jpg?stp=dst-jpg_p526x296", width: 0))
        XCTAssertFalse(FacebookExtractor.isDownscaledFBImage(uri: "https://scontent.fbcdn.net/a.jpg?stp=dst-jpg_tt6", width: 1284))
    }

    func testExtractFromAlbumFrameStyleRenderer() {
        let story: [String: Any] = [
            "id": "pfbid0eRmuPonD4iqUJpcRkD6ng3copPWTHbv",
            "actors": [["name": "Bảo Bảo"]],
            "attachments": [
                [
                    "media": ["__typename": "Photo", "id": "1159097553184260"],
                    "all_subattachments": [
                        "nodes": [
                            ["media": ["__typename": "Photo", "id": "1159097553184260"]],
                            ["media": ["__typename": "Photo", "id": "1159097669850915"]],
                            ["media": ["__typename": "Photo", "id": "1159097573184258"]],
                            ["media": ["__typename": "Photo", "id": "1159097693184246"]],
                        ]
                    ],
                    "styles": [
                        "__typename": "StoryAttachmentAlbumFrameStyleRenderer",
                        "attachment": [
                            "mediaset_token": "pcb.1159097836517565",
                            "frame_sublayout_subattachments": [
                                "count": 4,
                                "nodes": [
                                    ["media": ["__typename": "Photo", "id": "1159097553184260", "image": ["width": 1080, "height": 1920]]],
                                    ["media": ["__typename": "Photo", "id": "1159097669850915", "image": ["width": 1099, "height": 1776]]],
                                    ["media": ["__typename": "Photo", "id": "1159097573184258", "image": ["width": 1080, "height": 1920]]],
                                    ["media": ["__typename": "Photo", "id": "1159097693184246", "image": ["width": 1080, "height": 1920]]],
                                ],
                            ],
                            "five_photos_subattachments": [
                                "count": 4,
                                "nodes": [
                                    ["media": ["__typename": "Photo", "id": "1159097553184260", "viewer_image": ["uri": "https://scontent.fbcdn.net/1.jpg", "width": 1152, "height": 2048]]],
                                    ["media": ["__typename": "Photo", "id": "1159097669850915", "viewer_image": ["uri": "https://scontent.fbcdn.net/2.jpg", "width": 1268, "height": 2048]]],
                                    ["media": ["__typename": "Photo", "id": "1159097573184258", "viewer_image": ["uri": "https://scontent.fbcdn.net/3.jpg", "width": 1152, "height": 2048]]],
                                    ["media": ["__typename": "Photo", "id": "1159097693184246", "viewer_image": ["uri": "https://scontent.fbcdn.net/4.jpg", "width": 1152, "height": 2048]]],
                                ],
                            ],
                        ],
                    ],
                ]
            ],
        ]

        let extracted = FacebookExtractor.extractFromStory(story)
        XCTAssertEqual(extracted.expectedCount, 4)
        XCTAssertEqual(extracted.storyPCBSet, "pcb.1159097836517565")
        XCTAssertEqual(extracted.photos.count, 4)
        XCTAssertEqual(extracted.photos.map(\.imageURI), [
            "https://scontent.fbcdn.net/1.jpg",
            "https://scontent.fbcdn.net/2.jpg",
            "https://scontent.fbcdn.net/3.jpg",
            "https://scontent.fbcdn.net/4.jpg",
        ])
        XCTAssertEqual(extracted.photos.first?.width, 1152)
        XCTAssertEqual(extracted.photos.first?.height, 2048)
    }
}
