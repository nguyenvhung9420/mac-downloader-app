import XCTest
@testable import MacDownloaderCore

final class GalleryDlRunnerTests: XCTestCase {
    func testFriendlyErrorTranslatesInstagramRedirectAndStripsWarnings() {
        let stderr = """
        /Users/hungng/Library/Python/3.9/lib/python/site-packages/urllib3/__init__.py:35: NotOpenSSLWarning: urllib3 v2 only supports OpenSSL 1.1.1+, currently the 'ssl' module is compiled with 'LibreSSL 2.8.3'. See: https://github.com/urllib3/urllib3/issues/3020
          warnings.warn(
        [cookies][info] Extracted 971 cookies from Chrome
        [instagram][error] HTTP redirect to home page (https://www.instagram.com/)
        """

        let err = GalleryDlRunner.friendlyError(
            exitCode: 4,
            stderr: stderr,
            browserName: "Google Chrome"
        )
        guard case .authRequired(let message) = err else {
            return XCTFail("Expected authRequired error, got \(err)")
        }
        XCTAssertTrue(message.contains("Google Chrome"))
        XCTAssertTrue(message.contains("instagram.com"))
        XCTAssertFalse(message.contains("NotOpenSSLWarning"))
    }

    func testFriendlyErrorPreservesNonAuthFailureWithoutWarnings() {
        let stderr = """
        /Users/hungng/Library/Python/3.9/lib/python/site-packages/urllib3/__init__.py:35: NotOpenSSLWarning: ...
          warnings.warn(
        [gallery-dl][error] Unsupported URL 'https://example.com/foo'
        """

        let err = GalleryDlRunner.friendlyError(
            exitCode: 64,
            stderr: stderr,
            browserName: "Google Chrome"
        )
        guard case .commandFailed(let tool, let code, let detail) = err else {
            return XCTFail("Expected commandFailed error, got \(err)")
        }
        XCTAssertEqual(tool, "gallery-dl")
        XCTAssertEqual(code, 64)
        XCTAssertEqual(detail, "[gallery-dl][error] Unsupported URL 'https://example.com/foo'")
    }

    func testFriendlyErrorTranslatesTikTokAuthAndExitCodeZero() {
        let stderr = """
        [cookies][info] Extracted 971 cookies from Chrome
        [tiktok][info] Solving JavaScript challenge
        [tiktok][error] https://www.tiktok.com/@cam_basicootd/video/7712829464924671253: Failed to extract post (ExtractionError: 7712829464924671253: Failed to extract video URLs. You may need cookies to continue.)
        """

        let err = GalleryDlRunner.friendlyError(
            exitCode: 0,
            stderr: stderr,
            browserName: "Google Chrome"
        )
        guard case .authRequired(let message) = err else {
            return XCTFail("Expected authRequired error, got \(err)")
        }
        XCTAssertTrue(message.contains("TikTok"))
        XCTAssertTrue(message.contains("Google Chrome"))
        XCTAssertFalse(message.contains("exited with code 0"))
    }

    func testFriendlyErrorZeroExitNoMediaReturnsNoMediaFound() {
        let err = GalleryDlRunner.friendlyError(
            exitCode: 0,
            stderr: "[generic][warning] No media found on page",
            browserName: "Google Chrome"
        )
        guard case .noMediaFound(let message) = err else {
            return XCTFail("Expected noMediaFound error, got \(err)")
        }
        XCTAssertEqual(message, "[generic][warning] No media found on page")
        XCTAssertFalse(message.contains("exited with code 0"))
    }
}
