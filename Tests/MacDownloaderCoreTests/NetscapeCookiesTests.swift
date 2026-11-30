import CommonCrypto
import XCTest
@testable import MacDownloaderCore

final class NetscapeCookiesTests: XCTestCase {
    func testParseNetscapeCookiesAndFilterByDomain() {
        let raw = """
        # Netscape HTTP Cookie File
        .facebook.com\tTRUE\t/\tTRUE\t1893456000\tc_user\t1000123456
        .facebook.com\tTRUE\t/\tTRUE\t1893456000\txs\tabc%3Adef
        .instagram.com\tTRUE\t/\tTRUE\t1893456000\tsessionid\tig_secret
        """

        let fbCookies = ChromiumCookieStore.parseNetscapeCookies(raw, domainSuffix: "facebook.com")
        XCTAssertEqual(fbCookies.count, 2)
        XCTAssertEqual(Set(fbCookies.map(\.name)), ["c_user", "xs"])

        let allCookies = ChromiumCookieStore.parseNetscapeCookies(raw, domainSuffix: nil)
        XCTAssertEqual(allCookies.count, 3)
    }

    func testDecryptChromiumV10WithMetaVersion24HostHash() throws {
        let password = Data("test-chrome-safe-storage-secret".utf8)
        let key = try XCTUnwrap(ChromiumCookieStore.deriveMacChromiumKey(password: password))

        let hostDigestPrefix = Data(repeating: 0xAA, count: 32)
        let secretValue = "c_user_cookie_value_12345"
        let plaintext = hostDigestPrefix + Data(secretValue.utf8)

        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        let bufSize = plaintext.count + kCCBlockSizeAES128
        var encrypted = [UInt8](repeating: 0, count: bufSize)
        var outLen: size_t = 0

        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES128),
            CCOptions(kCCOptionPKCS7Padding),
            [UInt8](key),
            kCCKeySizeAES128,
            iv,
            [UInt8](plaintext),
            plaintext.count,
            &encrypted,
            bufSize,
            &outLen
        )
        XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))

        let v10Blob = Data("v10".utf8) + Data(encrypted.prefix(outLen))
        let decrypted = ChromiumCookieStore.decryptChromiumV10(
            blob: v10Blob,
            password: password,
            metaVersion: 24
        )
        XCTAssertEqual(decrypted, secretValue)
    }
}
