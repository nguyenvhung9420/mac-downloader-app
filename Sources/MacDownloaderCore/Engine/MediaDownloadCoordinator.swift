import Foundation

public enum MediaDownloadCoordinator {
    public struct Callbacks: Sendable {
        public let onLog: @Sendable (String) -> Void
        public let onStatus: @Sendable (JobStatus, String) -> Void
        public let onProgress: @Sendable (Double?) -> Void
        public let onResolvedURL: @Sendable (String) -> Void
        public let onPublisher: @Sendable (String) -> Void

        public init(
            onLog: @escaping @Sendable (String) -> Void,
            onStatus: @escaping @Sendable (JobStatus, String) -> Void,
            onProgress: @escaping @Sendable (Double?) -> Void,
            onResolvedURL: @escaping @Sendable (String) -> Void,
            onPublisher: @escaping @Sendable (String) -> Void
        ) {
            self.onLog = onLog
            self.onStatus = onStatus
            self.onProgress = onProgress
            self.onResolvedURL = onResolvedURL
            self.onPublisher = onPublisher
        }
    }

    public static func normalizeInputURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") && (trimmed.contains(".") && !trimmed.contains(" ")) {
            trimmed = "https://\(trimmed)"
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return trimmed
    }

    public static func run(
        rawURL: String,
        settings: AppSettings,
        callbacks: Callbacks
    ) async throws -> ExtractionResult {
        guard let origURL = normalizeInputURL(rawURL) else {
            throw DownloadEngineError.invalidURL(rawURL)
        }

        let ytDlpPath = ToolLocator.findBinary(named: "yt-dlp", customPath: settings.customYtDlpPath)
        let galleryDlPath = ToolLocator.findBinary(named: "gallery-dl", customPath: settings.customGalleryDlPath)
        let ffmpegPath = ToolLocator.findBinary(named: "ffmpeg", customPath: settings.customFFmpegPath)

        // 1. Direct Threads URLs (/share/..., /@user/post/...)
        let lowerOrig = origURL.lowercased()
        if lowerOrig.contains("threads.com") || lowerOrig.contains("threads.net") {
            callbacks.onLog("Routing Threads URL to native Threads extractor...")
            let res = try await ThreadsExtractor.downloadPost(
                url: origURL,
                settings: settings,
                onLog: callbacks.onLog,
                onStatus: callbacks.onStatus,
                onProgress: callbacks.onProgress
            )
            callbacks.onResolvedURL(res.resolvedURL)
            callbacks.onPublisher(res.publisher)
            return res
        }

        // 2. Direct Facebook post patterns before unauthenticated redirect resolution
        if isFacebookPostURL(origURL) {
            callbacks.onLog("Routing Facebook post URL to native post/album extractor...")
            let res = try await FacebookExtractor.downloadPost(
                url: origURL,
                settings: settings,
                ytDlpPath: ytDlpPath,
                ffmpegPath: ffmpegPath,
                onLog: callbacks.onLog,
                onStatus: callbacks.onStatus,
                onProgress: callbacks.onProgress
            )
            callbacks.onResolvedURL(res.resolvedURL)
            callbacks.onPublisher(res.publisher)
            return res
        }

        // 2. Resolve Facebook share / fb.watch shortlinks silently
        callbacks.onStatus(.resolving, "Resolving URL...")
        let resolvedURL = await resolveShareURL(origURL)
        if resolvedURL != origURL {
            callbacks.onLog("Resolved URL: \(resolvedURL)")
        }
        callbacks.onResolvedURL(resolvedURL)

        // 3. Facebook Story
        if resolvedURL.lowercased().contains("facebook.com/stories/") {
            callbacks.onLog("Routing to native Facebook Story extractor...")
            let res = try await FacebookExtractor.downloadStory(
                url: resolvedURL,
                settings: settings,
                ffmpegPath: ffmpegPath,
                onLog: callbacks.onLog,
                onStatus: callbacks.onStatus
            )
            callbacks.onResolvedURL(res.resolvedURL)
            callbacks.onPublisher(res.publisher)
            return res
        }

        // 4. Facebook Post (after share redirect)
        if isFacebookPostURL(resolvedURL) {
            callbacks.onLog("Routing resolved URL to native Facebook post extractor...")
            let res = try await FacebookExtractor.downloadPost(
                url: resolvedURL,
                settings: settings,
                ytDlpPath: ytDlpPath,
                ffmpegPath: ffmpegPath,
                onLog: callbacks.onLog,
                onStatus: callbacks.onStatus,
                onProgress: callbacks.onProgress
            )
            callbacks.onResolvedURL(res.resolvedURL)
            callbacks.onPublisher(res.publisher)
            return res
        }

        try FileManager.default.createDirectory(atPath: settings.outputDirectory, withIntermediateDirectories: true)

        // 5. Instagram /p/ carousel posts: gallery-dl first (downloads all slides cleanly)
        var triedGalleryDl = false
        var galleryDlFirstError: DownloadEngineError?
        if resolvedURL.lowercased().contains("instagram.com/p/"), let galleryDlPath {
            triedGalleryDl = true
            callbacks.onStatus(.downloading, "Downloading Instagram post via gallery-dl...")
            let gAttempt = try await tryGalleryDlFirst(
                url: resolvedURL,
                outputDir: settings.outputDirectory,
                galleryDlPath: galleryDlPath,
                settings: settings,
                onLog: callbacks.onLog
            )
            if !gAttempt.files.isEmpty {
                let pub = inferPublisherFromFilename(gAttempt.files.first?.filename) ?? "instagram"
                callbacks.onPublisher(pub)
                return ExtractionResult(resolvedURL: resolvedURL, publisher: pub, savedFiles: gAttempt.files)
            }
            galleryDlFirstError = gAttempt.error
            callbacks.onLog("Falling back to yt-dlp...")
        }

        // 6. Primary yt-dlp path (without cookies first, then retry with cookies if auth is needed)
        var usedCookies = false
        var ytDlpAuthFailureReason: String?
        if let ytDlpPath {
            callbacks.onStatus(.resolving, "Inspecting media metadata with yt-dlp...")
            var meta = try await YtDlpRunner.fetchMetadataJSON(
                url: resolvedURL,
                ytDlpPath: ytDlpPath,
                settings: settings,
                useCookies: false
            )
            if meta.json == nil {
                let errPreview = String(meta.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
                if !errPreview.isEmpty {
                    callbacks.onLog("yt-dlp (no cookies) note: \(errPreview)")
                }
                if YtDlpRunner.needsAuth(meta.stderr), settings.cookieSource != .none {
                    callbacks.onLog("Retrying yt-dlp with \(settings.cookieSource.displayName) cookies...")
                    usedCookies = true
                    meta = try await YtDlpRunner.fetchMetadataJSON(
                        url: resolvedURL,
                        ytDlpPath: ytDlpPath,
                        settings: settings,
                        useCookies: true
                    )
                }
                if meta.json == nil, YtDlpRunner.needsAuth(meta.stderr) {
                    let cleanErr = meta.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanErr.isEmpty {
                        ytDlpAuthFailureReason = cleanErr
                        callbacks.onLog("yt-dlp (with cookies) note: \(String(cleanErr.prefix(300)))")
                    }
                }
            }

            if let info = meta.json {
                var publisher = YtDlpRunner.extractPublisher(from: info)
                if publisher == nil, resolvedURL.lowercased().contains("facebook.com") {
                    callbacks.onLog("Fetching Facebook owner fallback from page HTML...")
                    publisher = await FacebookExtractor.extractOwnerFromHTML(url: resolvedURL, settings: settings)
                }
                let displayPublisher = publisher ?? (info["extractor_key"] as? String) ?? "media"
                let prefix = FilenameSanitizer.sanitizePrefix(displayPublisher, fallback: "media")
                callbacks.onPublisher(displayPublisher)
                callbacks.onLog("Publisher: '\(displayPublisher)' -> prefix: \(prefix)")

                callbacks.onStatus(.downloading, "Downloading via yt-dlp...")
                do {
                    let files = try await YtDlpRunner.download(
                        url: resolvedURL,
                        prefix: prefix,
                        outputDir: settings.outputDirectory,
                        ytDlpPath: ytDlpPath,
                        ffmpegPath: ffmpegPath,
                        settings: settings,
                        useCookies: usedCookies,
                        onLog: callbacks.onLog,
                        onStatus: callbacks.onStatus,
                        onProgress: callbacks.onProgress
                    )
                    if !files.isEmpty {
                        return ExtractionResult(resolvedURL: resolvedURL, publisher: displayPublisher, savedFiles: files)
                    }
                } catch {
                    callbacks.onLog("yt-dlp download failed: \(error.localizedDescription)")
                }
            }
        } else {
            callbacks.onLog("yt-dlp not found — skipping yt-dlp step.")
        }

        // 7. Fallback to gallery-dl (skip if Step 5 already ran gallery-dl for this URL)
        if triedGalleryDl {
            if let galleryDlFirstError {
                throw galleryDlFirstError
            }
        } else if let galleryDlPath {
            callbacks.onStatus(.downloading, "Downloading via gallery-dl...")
            var gRes = try await GalleryDlRunner.download(
                url: resolvedURL,
                outputDir: settings.outputDirectory,
                galleryDlPath: galleryDlPath,
                settings: settings,
                useCookies: usedCookies,
                onLog: callbacks.onLog
            )
            if (gRes.exitCode != 0 || gRes.files.isEmpty) && !usedCookies && settings.cookieSource != .none {
                callbacks.onLog("Retrying gallery-dl with \(settings.cookieSource.displayName) cookies...")
                gRes = try await GalleryDlRunner.download(
                    url: resolvedURL,
                    outputDir: settings.outputDirectory,
                    galleryDlPath: galleryDlPath,
                    settings: settings,
                    useCookies: true,
                    onLog: callbacks.onLog
                )
            }
            if gRes.exitCode == 0 && !gRes.files.isEmpty {
                let pub = inferPublisherFromFilename(gRes.files.first?.filename) ?? "media"
                callbacks.onPublisher(pub)
                return ExtractionResult(resolvedURL: resolvedURL, publisher: pub, savedFiles: gRes.files)
            }
            let friendly = GalleryDlRunner.friendlyError(
                exitCode: gRes.exitCode,
                stderr: gRes.stderr,
                browserName: settings.cookieSource.displayName
            )
            if case .authRequired = friendly {
                throw friendly
            }
            if let ytDlpAuthFailureReason {
                let platformLabel = MediaPlatform.classify(urlString: resolvedURL).displayName
                let browserLabel = settings.cookieSource == .none ? "a browser session or cookies.txt" : settings.cookieSource.displayName
                throw DownloadEngineError.authRequired(
                    "\(platformLabel) requires a logged-in \(browserLabel) account for this post (\(String(ytDlpAuthFailureReason.prefix(200))))."
                )
            }
            throw friendly
        }

        if let ytDlpAuthFailureReason {
            let platformLabel = MediaPlatform.classify(urlString: resolvedURL).displayName
            let browserLabel = settings.cookieSource == .none ? "a browser session or cookies.txt" : settings.cookieSource.displayName
            throw DownloadEngineError.authRequired(
                "\(platformLabel) requires a logged-in \(browserLabel) account for this post (\(String(ytDlpAuthFailureReason.prefix(200))))."
            )
        }

        if ytDlpPath == nil && galleryDlPath == nil {
            throw DownloadEngineError.missingTool(
                name: "yt-dlp / gallery-dl",
                hint: "Open Settings → Tools and click 'Install / Update Tools' to install yt-dlp, gallery-dl, and ffmpeg."
            )
        }
        throw DownloadEngineError.noMediaFound("Could not extract downloadable media from URL.")
    }

    private static func isFacebookPostURL(_ url: String) -> Bool {
        let lower = url.lowercased()
        guard lower.contains("facebook.com") else { return false }
        return lower.contains("/share/p/") ||
            lower.contains("/posts/") ||
            lower.contains("/permalink.php") ||
            lower.contains("/photo")
    }

    private static func resolveShareURL(_ urlString: String) async -> String {
        let lower = urlString.lowercased()
        guard lower.contains("facebook.com/share/") || lower.contains("fb.watch/"),
              let url = URL(string: urlString) else {
            return urlString
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return response.url?.absoluteString ?? urlString
        } catch {
            return urlString
        }
    }

    private static func tryGalleryDlFirst(
        url: String,
        outputDir: String,
        galleryDlPath: String,
        settings: AppSettings,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> (files: [DownloadedFile], error: DownloadEngineError?) {
        onLog("Trying gallery-dl (no cookies)...")
        var gRes = try await GalleryDlRunner.download(
            url: url,
            outputDir: outputDir,
            galleryDlPath: galleryDlPath,
            settings: settings,
            useCookies: false,
            onLog: onLog
        )
        if (gRes.exitCode != 0 || gRes.files.isEmpty), settings.cookieSource != .none {
            onLog("Retrying gallery-dl with \(settings.cookieSource.displayName) cookies...")
            gRes = try await GalleryDlRunner.download(
                url: url,
                outputDir: outputDir,
                galleryDlPath: galleryDlPath,
                settings: settings,
                useCookies: true,
                onLog: onLog
            )
        }
        if gRes.exitCode == 0 && !gRes.files.isEmpty {
            return (gRes.files, nil)
        }
        let err = GalleryDlRunner.friendlyError(
            exitCode: gRes.exitCode,
            stderr: gRes.stderr,
            browserName: settings.cookieSource.displayName
        )
        return ([], err)
    }

    private static func inferPublisherFromFilename(_ filename: String?) -> String? {
        guard let filename, let firstSep = filename.firstIndex(of: "_") else { return nil }
        let prefix = String(filename[..<firstSep])
        return prefix.isEmpty ? nil : prefix
    }
}
