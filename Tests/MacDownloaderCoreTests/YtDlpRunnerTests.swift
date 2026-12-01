import XCTest
@testable import MacDownloaderCore

final class YtDlpRunnerTests: XCTestCase {
    func testExtractPublisherPrefersChannelForInstagram() {
        let igInfo: [String: Any] = [
            "extractor_key": "Instagram",
            "uploader": "Huu Liem",
            "uploader_id": "77459416733",
            "channel": "vibeswith.li3m",
        ]
        XCTAssertEqual(YtDlpRunner.extractPublisher(from: igInfo), "vibeswith.li3m")

        let fbInfo: [String: Any] = [
            "extractor_key": "Facebook",
            "uploader": "Nguyen Anh",
            "channel": "1000123456",
        ]
        XCTAssertEqual(YtDlpRunner.extractPublisher(from: fbInfo), "Nguyen Anh")
    }

    func testParseFFmpegStreamCodecs() {
        let vp9Stderr = """
        Input #0, mov,mp4,m4a,3gp,3g2,mj2, from 'test.mp4':
          Stream #0:0[0x1](und): Video: vp9 (Profile 0) (vp09 / 0x39307076), yuv420p(tv, bt709), 1080x1920, 1289 kb/s, 30 fps
          Stream #0:1[0x2](und): Audio: aac (HE-AAC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 65 kb/s
        """
        let vp9Codecs = YtDlpRunner.parseFFmpegStreamCodecs(from: vp9Stderr)
        XCTAssertEqual(vp9Codecs.videoCodec, "vp9")
        XCTAssertEqual(vp9Codecs.audioCodec, "aac")
        XCTAssertTrue(vp9Codecs.needsVideoTranscode)
        XCTAssertFalse(vp9Codecs.needsAudioTranscode)
        XCTAssertFalse(vp9Codecs.isQuickTimeCompatible)

        let h264Stderr = """
          Stream #0:0[0x1](und): Video: h264 (High) (avc1 / 0x31637661), yuv420p(tv, bt709), 1080x1920, 1500 kb/s
          Stream #0:1[0x2](und): Audio: aac (LC) (mp4a / 0x6134706D), 44100 Hz, stereo
        """
        let h264Codecs = YtDlpRunner.parseFFmpegStreamCodecs(from: h264Stderr)
        XCTAssertEqual(h264Codecs.videoCodec, "h264")
        XCTAssertEqual(h264Codecs.videoTag, "avc1")
        XCTAssertTrue(h264Codecs.isQuickTimeCompatible)

        let hevcHev1Stderr = """
          Stream #0:0[0x1](und): Video: hevc (Main) (hev1 / 0x31766568), yuv420p, 1080x1920
          Stream #0:1[0x2](und): Audio: opus (Opus), 48000 Hz, stereo
        """
        let hevcCodecs = YtDlpRunner.parseFFmpegStreamCodecs(from: hevcHev1Stderr)
        XCTAssertTrue(hevcCodecs.needsHEVCTagFixOnly)
        XCTAssertTrue(hevcCodecs.needsAudioTranscode)
    }
}
