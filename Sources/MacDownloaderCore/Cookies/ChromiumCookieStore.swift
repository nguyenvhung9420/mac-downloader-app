import CommonCrypto
import Foundation
import SQLite3

public enum CookieStoreError: Error, LocalizedError, Equatable, Sendable {
    case fullDiskAccessRequired(browserPath: String)
    case cookieDatabaseNotFound(String)
    case cookiesFileNotFound(String)
    case keychainAccessDenied(service: String, detail: String)
    case sqliteError(String)
    case unsupportedSource(String)

    public var errorDescription: String? {
        switch self {
        case .fullDiskAccessRequired(let path):
            return "macOS denied access to browser cookies at \(path). Grant Full Disk Access to MacDownloader in System Settings → Privacy & Security → Full Disk Access (or use a Netscape cookies.txt file)."
        case .cookieDatabaseNotFound(let msg):
            return "Could not find browser cookies database: \(msg)"
        case .cookiesFileNotFound(let path):
            return "Cookies file not found at \(path)"
        case .keychainAccessDenied(let service, let detail):
            return "macOS Keychain denied access to '\(service)': \(detail)"
        case .sqliteError(let msg):
            return "SQLite cookie read error: \(msg)"
        case .unsupportedSource(let msg):
            return msg
        }
    }
}

public struct CookieDiagnosticResult: Sendable, Equatable {
    public let success: Bool
    public let cookieCount: Int
    public let hasFacebookUserCookie: Bool
    public let message: String
    public let requiresFullDiskAccess: Bool

    public init(
        success: Bool,
        cookieCount: Int,
        hasFacebookUserCookie: Bool,
        message: String,
        requiresFullDiskAccess: Bool = false
    ) {
        self.success = success
        self.cookieCount = cookieCount
        self.hasFacebookUserCookie = hasFacebookUserCookie
        self.message = message
        self.requiresFullDiskAccess = requiresFullDiskAccess
    }
}

private actor KeychainPasswordCache {
    static let shared = KeychainPasswordCache()
    private var cache: [String: Data] = [:]

    func password(for keyringName: String) async throws -> Data {
        if let existing = cache[keyringName] {
            return existing
        }
        let service = "\(keyringName) Safe Storage"
        let result = try await ProcessRunner.run(
            executablePath: "/usr/bin/security",
            arguments: [
                "find-generic-password",
                "-w",
                "-a", keyringName,
                "-s", service,
            ]
        )
        guard result.exitCode == 0 else {
            let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CookieStoreError.keychainAccessDenied(
                service: service,
                detail: errText.isEmpty ? "exit code \(result.exitCode)" : errText
            )
        }
        var raw = result.stdout
        if raw.hasSuffix("\r\n") {
            raw.removeLast(2)
        } else if raw.hasSuffix("\n") {
            raw.removeLast()
        }
        let data = Data(raw.utf8)
        cache[keyringName] = data
        return data
    }

    func clear() {
        cache.removeAll()
    }
}

public enum ChromiumCookieStore {
    private static let webkitEpochOffsetSeconds: Double = 11_644_473_600

    public static func clearKeychainCache() async {
        await KeychainPasswordCache.shared.clear()
    }

    public static func loadFacebookCookies(settings: AppSettings) async throws -> [HTTPCookie] {
        try await loadCookies(settings: settings, domainSuffixes: [".facebook.com"])
    }

    public static func loadCookies(settings: AppSettings, domainSuffixes: [String]) async throws -> [HTTPCookie] {
        switch settings.cookieSource {
        case .none:
            return []
        case .cookiesFile:
            let path = settings.cookiesFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else {
                throw CookieStoreError.cookiesFileNotFound("(empty path)")
            }
            var combined: [HTTPCookie] = []
            for suffix in domainSuffixes {
                combined.append(contentsOf: try loadNetscapeCookies(fromFile: path, domainSuffix: suffix))
            }
            return combined
        case .chrome, .brave, .edge, .chromium, .vivaldi:
            var combined: [HTTPCookie] = []
            for suffix in domainSuffixes {
                let normalized = suffix.hasPrefix(".") ? suffix : ".\(suffix)"
                let list = try await loadChromiumCookies(
                    source: settings.cookieSource,
                    profile: settings.browserProfile,
                    domainSuffix: normalized
                )
                combined.append(contentsOf: list)
            }
            return combined
        case .firefox, .safari:
            throw CookieStoreError.unsupportedSource(
                "Direct browser extraction reads cookies from Chromium browsers (Chrome, Brave, Edge, Chromium, Vivaldi) or a Netscape cookies.txt file. Select Google Chrome or a cookies.txt file in Settings → Authentication."
            )
        }
    }

    public static func testFacebookAuth(settings: AppSettings) async -> CookieDiagnosticResult {
        do {
            let cookies = try await loadFacebookCookies(settings: settings)
            let names = Set(cookies.map(\.name))
            let hasUser = names.contains("c_user")
            if cookies.isEmpty {
                return CookieDiagnosticResult(
                    success: false,
                    cookieCount: 0,
                    hasFacebookUserCookie: false,
                    message: "No facebook.com cookies found in \(settings.cookieSource.displayName)."
                )
            }
            let detail = hasUser
                ? "Loaded \(cookies.count) facebook.com cookies (logged-in session `c_user` present)."
                : "Loaded \(cookies.count) facebook.com cookies, but `c_user` is missing — make sure you are logged into Facebook in \(settings.cookieSource.displayName)."
            return CookieDiagnosticResult(
                success: hasUser,
                cookieCount: cookies.count,
                hasFacebookUserCookie: hasUser,
                message: detail
            )
        } catch let err as CookieStoreError {
            let needsFDA: Bool
            if case .fullDiskAccessRequired = err {
                needsFDA = true
            } else {
                needsFDA = false
            }
            return CookieDiagnosticResult(
                success: false,
                cookieCount: 0,
                hasFacebookUserCookie: false,
                message: err.localizedDescription,
                requiresFullDiskAccess: needsFDA
            )
        } catch {
            return CookieDiagnosticResult(
                success: false,
                cookieCount: 0,
                hasFacebookUserCookie: false,
                message: error.localizedDescription
            )
        }
    }

    public static func testInstagramAuth(settings: AppSettings) async -> CookieDiagnosticResult {
        do {
            let cookies = try await loadCookies(settings: settings, domainSuffixes: [".instagram.com"])
            let names = Set(cookies.map(\.name))
            let hasSession = names.contains("sessionid")
            guard !cookies.isEmpty else {
                return CookieDiagnosticResult(
                    success: false,
                    cookieCount: 0,
                    hasFacebookUserCookie: false,
                    message: "No instagram.com cookies found in \(settings.cookieSource.displayName)."
                )
            }
            guard hasSession else {
                return CookieDiagnosticResult(
                    success: false,
                    cookieCount: cookies.count,
                    hasFacebookUserCookie: false,
                    message: "Loaded \(cookies.count) instagram.com cookies, but `sessionid` is missing — sign in to Instagram in \(settings.cookieSource.displayName)."
                )
            }

            let session = makeAuthenticatedSession(cookies: cookies)
            var req = URLRequest(url: URL(string: "https://www.instagram.com/api/v1/accounts/current_user/?edit=true")!)
            req.timeoutInterval = 15
            req.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
                forHTTPHeaderField: "User-Agent"
            )
            req.setValue("936619743392459", forHTTPHeaderField: "X-IG-App-ID")
            req.setValue(cookieHeader(for: cookies), forHTTPHeaderField: "Cookie")

            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let user = json["user"] as? [String: Any],
               let username = user["username"] as? String {
                return CookieDiagnosticResult(
                    success: true,
                    cookieCount: cookies.count,
                    hasFacebookUserCookie: false,
                    message: "Instagram session active as @\(username) (\(cookies.count) cookies)."
                )
            }

            return CookieDiagnosticResult(
                success: false,
                cookieCount: cookies.count,
                hasFacebookUserCookie: false,
                message: "Loaded \(cookies.count) instagram.com cookies, but Instagram rejected the session (HTTP \(status)). Open https://www.instagram.com/ in \(settings.cookieSource.displayName) and sign in again."
            )
        } catch let err as CookieStoreError {
            let needsFDA: Bool
            if case .fullDiskAccessRequired = err {
                needsFDA = true
            } else {
                needsFDA = false
            }
            return CookieDiagnosticResult(
                success: false,
                cookieCount: 0,
                hasFacebookUserCookie: false,
                message: err.localizedDescription,
                requiresFullDiskAccess: needsFDA
            )
        } catch {
            return CookieDiagnosticResult(
                success: false,
                cookieCount: 0,
                hasFacebookUserCookie: false,
                message: error.localizedDescription
            )
        }
    }

    public static func cookieHeader(for cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    public static func makeAuthenticatedSession(cookies: [HTTPCookie]) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        if let storage = config.httpCookieStorage {
            for cookie in cookies {
                storage.setCookie(cookie)
            }
        }
        return URLSession(configuration: config)
    }

    // MARK: - Netscape cookies.txt

    public static func loadNetscapeCookies(fromFile path: String, domainSuffix: String? = nil) throws -> [HTTPCookie] {
        let expanded = (path as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expanded) else {
            throw CookieStoreError.cookiesFileNotFound(expanded)
        }
        let content = try String(contentsOfFile: expanded, encoding: .utf8)
        return parseNetscapeCookies(content, domainSuffix: domainSuffix)
    }

    public static func parseNetscapeCookies(_ content: String, domainSuffix: String? = nil) -> [HTTPCookie] {
        var result: [HTTPCookie] = []
        let cleanSuffix = domainSuffix?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            let parts = line.components(separatedBy: "\t")
            guard parts.count >= 7 else { continue }

            let domain = parts[0]
            let path = parts[2]
            let secure = parts[3].uppercased() == "TRUE"
            let expiryTimestamp = TimeInterval(parts[4]) ?? 0
            let name = parts[5]
            let value = parts[6]

            if let cleanSuffix {
                let normalizedDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                if normalizedDomain != cleanSuffix && !normalizedDomain.hasSuffix(".\(cleanSuffix)") {
                    continue
                }
            }

            var props: [HTTPCookiePropertyKey: Any] = [
                .domain: domain,
                .path: path.isEmpty ? "/" : path,
                .name: name,
                .value: value,
            ]
            if secure {
                props[.secure] = "TRUE"
            }
            if expiryTimestamp > 0 {
                props[.expires] = Date(timeIntervalSince1970: expiryTimestamp)
            }
            if let cookie = HTTPCookie(properties: props) {
                result.append(cookie)
            }
        }
        return result
    }

    // MARK: - Chromium SQLite + macOS Keychain

    public static func loadChromiumCookies(
        source: BrowserCookieSource,
        profile: String = "",
        domainSuffix: String? = ".facebook.com"
    ) async throws -> [HTTPCookie] {
        guard let subpath = source.chromiumSupportSubpath,
              let keyringName = source.macKeyringName else {
            throw CookieStoreError.unsupportedSource("\(source.displayName) is not a Chromium browser.")
        }

        let dbURL = try resolveChromiumCookiesDatabase(subpath: subpath, profile: profile)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macdownloader-ck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempDB = tempDir.appendingPathComponent("Cookies")
        do {
            try FileManager.default.copyItem(at: dbURL, to: tempDB)
            for sidecar in ["-wal", "-shm"] {
                let srcSidecar = URL(fileURLWithPath: dbURL.path + sidecar)
                if FileManager.default.fileExists(atPath: srcSidecar.path) {
                    let dstSidecar = URL(fileURLWithPath: tempDB.path + sidecar)
                    try? FileManager.default.copyItem(at: srcSidecar, to: dstSidecar)
                }
            }
        } catch let error as NSError {
            if isPermissionDenied(error) {
                throw CookieStoreError.fullDiskAccessRequired(browserPath: dbURL.path)
            }
            throw CookieStoreError.cookieDatabaseNotFound(error.localizedDescription)
        }

        let password = try await KeychainPasswordCache.shared.password(for: keyringName)
        return try readCookiesSQLite(at: tempDB.path, password: password, domainSuffix: domainSuffix)
    }

    private static func resolveChromiumCookiesDatabase(subpath: String, profile: String) throws -> URL {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let browserDir = home
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(subpath, isDirectory: true)

        let entries: [String]
        do {
            entries = try fm.contentsOfDirectory(atPath: browserDir.path)
        } catch let error as NSError {
            if isPermissionDenied(error) {
                throw CookieStoreError.fullDiskAccessRequired(browserPath: browserDir.path)
            }
            throw CookieStoreError.cookieDatabaseNotFound(browserDir.path)
        }

        let trimmedProfile = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedProfile.isEmpty {
            let folderName = resolveProfileDirectory(browserDir: browserDir, profile: trimmedProfile)
            let candidate = browserDir
                .appendingPathComponent(folderName, isDirectory: true)
                .appendingPathComponent("Cookies")
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            throw CookieStoreError.cookieDatabaseNotFound(candidate.path)
        }

        // Collect all `Cookies` DBs inside profile folders and choose the most recently modified
        // (matching gallery-dl's `_find_most_recently_used_file` behavior).
        var found: [(url: URL, modDate: Date)] = []
        let direct = browserDir.appendingPathComponent("Cookies")
        if fm.fileExists(atPath: direct.path) {
            let attrs = try? fm.attributesOfItem(atPath: direct.path)
            let mod = (attrs?[.modificationDate] as? Date) ?? .distantPast
            found.append((direct, mod))
        }

        for entry in entries {
            let subCookies = browserDir
                .appendingPathComponent(entry, isDirectory: true)
                .appendingPathComponent("Cookies")
            if fm.fileExists(atPath: subCookies.path) {
                let attrs = try? fm.attributesOfItem(atPath: subCookies.path)
                let mod = (attrs?[.modificationDate] as? Date) ?? .distantPast
                found.append((subCookies, mod))
            }
        }

        guard let best = found.max(by: { $0.modDate < $1.modDate }) else {
            throw CookieStoreError.cookieDatabaseNotFound(browserDir.path)
        }
        return best.url
    }

    private static func resolveProfileDirectory(browserDir: URL, profile: String) -> String {
        let localStateURL = browserDir.appendingPathComponent("Local State")
        if let data = try? Data(contentsOf: localStateURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let profileDict = json["profile"] as? [String: Any],
           let infoCache = profileDict["info_cache"] as? [String: Any] {
            for (dirName, rawMeta) in infoCache {
                if let meta = rawMeta as? [String: Any],
                   let displayName = meta["name"] as? String,
                   displayName == profile {
                    return dirName
                }
            }
        }
        return profile
    }

    private static func readCookiesSQLite(
        at path: String,
        password: Data,
        domainSuffix: String?
    ) throws -> [HTTPCookie] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            let errMsg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            if let db { sqlite3_close(db) }
            throw CookieStoreError.sqliteError(errMsg)
        }
        defer { sqlite3_close(db) }

        let metaVersion = queryMetaVersion(db: db)

        var condition = ""
        var bindParams: [String] = []
        if let domainSuffix, !domainSuffix.isEmpty {
            if domainSuffix.hasPrefix(".") {
                condition = " WHERE host_key = ? OR host_key LIKE ?"
                bindParams = [String(domainSuffix.dropFirst()), "%\(domainSuffix)"]
            } else {
                condition = " WHERE host_key = ? OR host_key = ?"
                bindParams = [domainSuffix, ".\(domainSuffix)"]
            }
        }

        let primarySQL = "SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure FROM cookies\(condition)"
        let fallbackSQL = "SELECT host_key, name, value, encrypted_value, path, expires_utc, secure FROM cookies\(condition)"

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, primarySQL, -1, &stmt, nil) != SQLITE_OK {
            if sqlite3_prepare_v2(db, fallbackSQL, -1, &stmt, nil) != SQLITE_OK {
                let errMsg = String(cString: sqlite3_errmsg(db))
                throw CookieStoreError.sqliteError(errMsg)
            }
        }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, param) in bindParams.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), param, -1, SQLITE_TRANSIENT)
        }

        var cookies: [HTTPCookie] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let host = columnText(stmt, index: 0) ?? ""
            let name = columnText(stmt, index: 1) ?? ""
            var value = columnText(stmt, index: 2) ?? ""
            let encrypted = columnBlob(stmt, index: 3)
            let path = columnText(stmt, index: 4) ?? "/"
            let expiresUTC = sqlite3_column_int64(stmt, 5)
            let isSecure = sqlite3_column_int(stmt, 6) != 0

            if value.isEmpty, let encrypted, !encrypted.isEmpty {
                guard let decrypted = decryptChromiumV10(blob: encrypted, password: password, metaVersion: metaVersion) else {
                    continue
                }
                value = decrypted
            }

            guard !host.isEmpty, !name.isEmpty else { continue }

            var props: [HTTPCookiePropertyKey: Any] = [
                .domain: host,
                .path: path.isEmpty ? "/" : path,
                .name: name,
                .value: value,
            ]
            if isSecure {
                props[.secure] = "TRUE"
            }
            if expiresUTC > 0 {
                let unixEpoch = (Double(expiresUTC) / 1_000_000.0) - webkitEpochOffsetSeconds
                if unixEpoch > 0 {
                    props[.expires] = Date(timeIntervalSince1970: unixEpoch)
                }
            }
            if let cookie = HTTPCookie(properties: props) {
                cookies.append(cookie)
            }
        }

        return cookies
    }

    private static func queryMetaVersion(db: OpaquePointer) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = 'version'", -1, &stmt, nil) == SQLITE_OK else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW, let text = columnText(stmt, index: 0) {
            return Int(text) ?? 0
        }
        return 0
    }

    private static func columnText(_ stmt: OpaquePointer?, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        if let cStr = sqlite3_column_text(stmt, index) {
            return String(cString: cStr)
        }
        if let bytes = sqlite3_column_blob(stmt, index) {
            let count = Int(sqlite3_column_bytes(stmt, index))
            return String(data: Data(bytes: bytes, count: count), encoding: .utf8)
        }
        return nil
    }

    private static func columnBlob(_ stmt: OpaquePointer?, index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(stmt, index) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: bytes, count: count)
    }

    private static func isPermissionDenied(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain &&
           (underlying.code == Int(EPERM) || underlying.code == Int(EACCES)) {
            return true
        }
        return false
    }

    // MARK: - Chromium v10 Decryption (CommonCrypto)

    /// Decrypts a macOS Chromium cookie `encrypted_value` blob (`v10` + AES-128-CBC).
    /// Exposed `internal` for unit testing.
    public static func decryptChromiumV10(blob: Data, password: Data, metaVersion: Int) -> String? {
        let v10Prefix = Data("v10".utf8)
        guard blob.starts(with: v10Prefix) else {
            return String(data: blob, encoding: .utf8)
        }

        let ciphertext = blob.dropFirst(3)
        guard !ciphertext.isEmpty,
              let key = deriveMacChromiumKey(password: password) else {
            return nil
        }

        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        let bufferSize = ciphertext.count + kCCBlockSizeAES128
        var decryptedBytes = [UInt8](repeating: 0, count: bufferSize)
        var numBytesDecrypted: size_t = 0

        let status = CCCrypt(
            CCOperation(kCCDecrypt),
            CCAlgorithm(kCCAlgorithmAES128),
            CCOptions(kCCOptionPKCS7Padding),
            [UInt8](key),
            kCCKeySizeAES128,
            iv,
            [UInt8](ciphertext),
            ciphertext.count,
            &decryptedBytes,
            bufferSize,
            &numBytesDecrypted
        )

        guard status == kCCSuccess else {
            return nil
        }

        var payload = Data(decryptedBytes.prefix(numBytesDecrypted))
        if metaVersion >= 24 {
            guard payload.count >= 32 else { return nil }
            payload = payload.dropFirst(32)
        }
        return String(data: payload, encoding: .utf8)
    }

    public static func deriveMacChromiumKey(password: Data) -> Data? {
        let salt = Array("saltysalt".utf8)
        var derived = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        let passwordBytes = [UInt8](password)

        let status = passwordBytes.withUnsafeBytes { rawPass in
            let charPtr = rawPass.bindMemory(to: Int8.self).baseAddress
            return CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                charPtr,
                passwordBytes.count,
                salt,
                salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                1003,
                &derived,
                kCCKeySizeAES128
            )
        }

        guard status == kCCSuccess else { return nil }
        return Data(derived)
    }
}
