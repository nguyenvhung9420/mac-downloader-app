import Foundation

public struct ThreadsMediaItem: Equatable, Sendable {
    public let kind: ValidationKind
    public let url: String
    public let width: Int
    public let height: Int

    public init(kind: ValidationKind, url: String, width: Int, height: Int) {
        self.kind = kind
        self.url = url
        self.width = width
        self.height = height
    }
}

public struct ThreadsExtractedPost: Equatable, Sendable {
    public let code: String
    public let publisher: String
    public let items: [ThreadsMediaItem]

    public init(code: String, publisher: String, items: [ThreadsMediaItem]) {
        self.code = code
        self.publisher = publisher
        self.items = items
    }
}

public enum ThreadsExtractor {
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    public static func downloadPost(
        url: String,
        settings: AppSettings,
        onLog: @escaping @Sendable (String) -> Void,
        onStatus: @escaping @Sendable (JobStatus, String) -> Void,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> ExtractionResult {
        onStatus(.resolving, "Fetching Threads post...")
        var (finalURL, htmlText) = try await fetchHTML(url: url, session: URLSession.shared, cookieHeader: "")
        onLog("Final URL: \(finalURL) (HTML len=\(htmlText.count))")

        var postCode = extractPostCode(from: finalURL)
        var handle = extractHandle(from: finalURL)
        var jsonScripts = FacebookExtractor.extractJSONScripts(from: htmlText)
        var parsed = parsePost(jsonScripts: jsonScripts, targetCode: postCode, fallbackHandle: handle)

        let needsAuthRetry = finalURL.contains("/login") || parsed == nil || parsed?.items.isEmpty == true
        var activeSession = URLSession.shared

        if needsAuthRetry && settings.cookieSource != .none {
            onLog("Retrying Threads fetch with \(settings.cookieSource.displayName) cookies...")
            if let cookies = try? await ChromiumCookieStore.loadCookies(
                settings: settings,
                domainSuffixes: [".threads.com", ".threads.net"]
            ), !cookies.isEmpty {
                let authSession = ChromiumCookieStore.makeAuthenticatedSession(cookies: cookies)
                let cookieHeader = ChromiumCookieStore.cookieHeader(for: cookies)
                let authFetch = try await fetchHTML(url: url, session: authSession, cookieHeader: cookieHeader)
                finalURL = authFetch.finalURL
                htmlText = authFetch.html
                activeSession = authSession
                onLog("Authenticated fetch final URL: \(finalURL) (cookies=\(cookies.count))")

                postCode = extractPostCode(from: finalURL)
                handle = extractHandle(from: finalURL)
                jsonScripts = FacebookExtractor.extractJSONScripts(from: htmlText)
                parsed = parsePost(jsonScripts: jsonScripts, targetCode: postCode, fallbackHandle: handle)
            }
        }

        if finalURL.contains("/login") {
            throw DownloadEngineError.authRequired(
                "Threads redirected to login. Sign in to Threads in \(settings.cookieSource.displayName) or provide a cookies.txt file."
            )
        }

        guard let post = parsed, !post.items.isEmpty else {
            throw DownloadEngineError.noMediaFound("No downloadable images or videos found in Threads post.")
        }

        onLog("Publisher: \(post.publisher), code=\(post.code), items=\(post.items.count)")
        try FileManager.default.createDirectory(atPath: settings.outputDirectory, withIntermediateDirectories: true)

        let prefix = FilenameSanitizer.sanitizePrefix(post.publisher, fallback: "threads")
        let total = post.items.count
        var savedFiles: [DownloadedFile] = []

        onStatus(.downloading, total == 1 ? "Downloading Threads media..." : "Downloading \(total) Threads media items...")

        for (idx, item) in post.items.enumerated() {
            try Task.checkCancellation()
            let baseName = total == 1 ? "\(prefix)_\(post.code)" : "\(prefix)_\(post.code)_\(idx + 1)"
            let saved = try await downloadAndValidate(
                item: item,
                directory: settings.outputDirectory,
                baseName: baseName,
                overwrite: settings.overwriteExisting,
                session: activeSession
            )
            onLog("SAVED: \(saved.path) (\(saved.fileSizeBytes) bytes)")
            savedFiles.append(saved)
            onProgress(Double(idx + 1) / Double(total))
        }

        return ExtractionResult(resolvedURL: finalURL, publisher: post.publisher, savedFiles: savedFiles)
    }

    // MARK: - Pure Parsing Helpers

    public static func extractPostCode(from urlString: String) -> String? {
        for pattern in [#"/post/([A-Za-z0-9_-]+)"#, #"/t/([A-Za-z0-9_-]+)"#] {
            if let match = firstCapture(in: urlString, pattern: pattern) {
                return match
            }
        }
        return nil
    }

    public static func extractHandle(from urlString: String) -> String? {
        firstCapture(in: urlString, pattern: #"/@([^/?#]+)"#)
    }

    public static func parsePost(
        jsonScripts: [Any],
        targetCode: String?,
        fallbackHandle: String? = nil
    ) -> ThreadsExtractedPost? {
        var candidates: [[String: Any]] = []
        for script in jsonScripts {
            collectPostCandidates(in: script, targetCode: targetCode, out: &candidates)
        }
        guard !candidates.isEmpty else { return nil }

        candidates.sort { scorePost($0, targetCode: targetCode) > scorePost($1, targetCode: targetCode) }

        for post in candidates {
            var items = extractMediaItems(from: post)
            var publisher = extractPublisher(from: post)
            var code = (post["code"] as? String) ?? targetCode ?? "threads"

            if items.isEmpty,
               let textInfo = post["text_post_app_info"] as? [String: Any],
               let shareInfo = textInfo["share_info"] as? [String: Any],
               let quoted = shareInfo["quoted_post"] as? [String: Any] {
                items = extractMediaItems(from: quoted)
                if publisher == nil {
                    publisher = extractPublisher(from: quoted)
                }
                if let qCode = quoted["code"] as? String, !qCode.isEmpty {
                    code = qCode
                }
            }

            if !items.isEmpty {
                let finalPublisher = publisher ?? fallbackHandle ?? "threads"
                return ThreadsExtractedPost(code: code, publisher: finalPublisher, items: items)
            }
        }
        return nil
    }

    // MARK: - Internals

    private static func collectPostCandidates(
        in obj: Any,
        targetCode: String?,
        out: inout [[String: Any]]
    ) {
        if let dict = obj as? [String: Any] {
            if let code = dict["code"] as? String, !code.isEmpty {
                let hasMediaKeys = dict["carousel_media"] != nil ||
                    dict["image_versions2"] != nil ||
                    dict["video_versions"] != nil ||
                    dict["text_post_app_info"] != nil
                if let targetCode {
                    if code == targetCode && hasMediaKeys {
                        out.append(dict)
                    }
                } else if hasMediaKeys {
                    out.append(dict)
                }
            }
            for value in dict.values {
                collectPostCandidates(in: value, targetCode: targetCode, out: &out)
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                collectPostCandidates(in: item, targetCode: targetCode, out: &out)
            }
        }
    }

    private static func scorePost(_ dict: [String: Any], targetCode: String?) -> Int {
        var score = 0
        if let targetCode, (dict["code"] as? String) == targetCode {
            score += 100
        }
        if let carousel = dict["carousel_media"] as? [Any], !carousel.isEmpty {
            score += 50
        }
        if let videos = dict["video_versions"] as? [Any], !videos.isEmpty {
            score += 30
        }
        if let iv2 = dict["image_versions2"] as? [String: Any],
           let candidates = iv2["candidates"] as? [Any], !candidates.isEmpty {
            score += 20
        }
        if dict["user"] is [String: Any] {
            score += 5
        }
        return score
    }

    private static func extractPublisher(from post: [String: Any]) -> String? {
        guard let user = post["user"] as? [String: Any] else { return nil }
        for key in ["username", "full_name"] {
            if let val = user[key] as? String {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func extractMediaItems(from post: [String: Any]) -> [ThreadsMediaItem] {
        if let carousel = post["carousel_media"] as? [[String: Any]], !carousel.isEmpty {
            var items: [ThreadsMediaItem] = []
            for slide in carousel {
                if let item = extractSingleSlide(from: slide) {
                    items.append(item)
                }
            }
            if !items.isEmpty {
                return items
            }
        }
        if let single = extractSingleSlide(from: post) {
            return [single]
        }
        return []
    }

    private static func extractSingleSlide(from dict: [String: Any]) -> ThreadsMediaItem? {
        if let videos = dict["video_versions"] as? [[String: Any]],
           let bestVideo = pickBestCandidate(from: videos) {
            return ThreadsMediaItem(
                kind: .mp4,
                url: bestVideo.url,
                width: bestVideo.width,
                height: bestVideo.height
            )
        }
        if let iv2 = dict["image_versions2"] as? [String: Any],
           let candidates = iv2["candidates"] as? [[String: Any]],
           let bestImage = pickBestCandidate(from: candidates) {
            return ThreadsMediaItem(
                kind: .image,
                url: bestImage.url,
                width: bestImage.width,
                height: bestImage.height
            )
        }
        return nil
    }

    private static func pickBestCandidate(from list: [[String: Any]]) -> (url: String, width: Int, height: Int)? {
        var bestURL: String?
        var bestArea = -1
        var bestW = 0
        var bestH = 0

        for entry in list {
            guard let url = entry["url"] as? String, url.hasPrefix("http") else { continue }
            let w = intValue(entry["width"]) ?? 0
            let h = intValue(entry["height"]) ?? 0
            let area = w * h
            if area > bestArea || (area == bestArea && bestURL == nil) {
                bestArea = area
                bestURL = url
                bestW = w
                bestH = h
            }
        }
        guard let bestURL else { return nil }
        return (bestURL, bestW, bestH)
    }

    private static func fetchHTML(
        url: String,
        session: URLSession,
        cookieHeader: String
    ) async throws -> (finalURL: String, html: String) {
        guard let reqURL = URL(string: url) else {
            throw DownloadEngineError.invalidURL(url)
        }
        var request = URLRequest(url: reqURL)
        request.timeoutInterval = 25
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("none", forHTTPHeaderField: "Sec-Fetch-Site")
        if !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: request)
        let finalURL = response.url?.absoluteString ?? url
        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return (finalURL, html)
    }

    private static func downloadAndValidate(
        item: ThreadsMediaItem,
        directory: String,
        baseName: String,
        overwrite: Bool,
        session: URLSession
    ) async throws -> DownloadedFile {
        guard let remoteURL = URL(string: item.url) else {
            throw DownloadEngineError.invalidURL(item.url)
        }
        var req = URLRequest(url: remoteURL)
        req.timeoutInterval = 60
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (tmpDownload, response) = try await session.download(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DownloadEngineError.commandFailed(tool: "HTTP", exitCode: Int32(http.statusCode), detail: item.url)
        }

        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let stagedTmp = dirURL.appendingPathComponent(".tmp_\(baseName)_\(UUID().uuidString.prefix(6))")
        if FileManager.default.fileExists(atPath: stagedTmp.path) {
            try FileManager.default.removeItem(at: stagedTmp)
        }
        try FileManager.default.moveItem(at: tmpDownload, to: stagedTmp)

        switch MagicByteValidator.validate(fileURL: stagedTmp, kind: item.kind) {
        case .success(let ext):
            let outURL = FilenameSanitizer.uniqueOutputURL(
                directory: directory,
                baseName: baseName,
                ext: ext,
                overwrite: overwrite
            )
            if FileManager.default.fileExists(atPath: outURL.path) {
                try FileManager.default.removeItem(at: outURL)
            }
            try FileManager.default.moveItem(at: stagedTmp, to: outURL)
            let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return DownloadedFile(
                path: outURL.path,
                fileSizeBytes: size,
                mediaKind: item.kind == .mp4 ? .video : .image,
                width: item.width > 0 ? item.width : nil,
                height: item.height > 0 ? item.height : nil
            )
        case .failure(let err):
            try? FileManager.default.removeItem(at: stagedTmp)
            throw DownloadEngineError.validationFailed(err.localizedDescription)
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }
}
