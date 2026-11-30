import Foundation

public struct DashStream: Equatable, Sendable {
    public let mimeType: String
    public let bandwidth: Int
    public let url: String

    public init(mimeType: String, bandwidth: Int, url: String) {
        self.mimeType = mimeType
        self.bandwidth = bandwidth
        self.url = url
    }
}

public struct ExtractedPhotoItem: Equatable, Sendable {
    public let fbid: String
    public let pageURL: String?
    public let imageURI: String
    public let width: Int
    public let height: Int
}

public struct ExtractedStoryPayload: Sendable {
    public let photos: [ExtractedPhotoItem]
    public let expectedCount: Int
    public let videoURLs: [String: String]
    public let videoIDs: [String]
    public let storyPCBSet: String?
}

public struct ParsedPhotoPage: Equatable, Sendable {
    public let foundFBID: String
    public let imageURI: String?
    public let width: Int
    public let height: Int
    public let ownerName: String?
    public let nextIDs: [String]
    public let containerStoryID: String
}

public enum FacebookExtractor {
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let jsonScriptRegex = try! NSRegularExpression(
        pattern: #"<script[^>]*type=["']application/json["'][^>]*>(.*?)</script>"#,
        options: [.dotMatchesLineSeparators]
    )

    // MARK: - Story Download

    public static func downloadStory(
        url: String,
        settings: AppSettings,
        ffmpegPath: String?,
        onLog: @escaping @Sendable (String) -> Void,
        onStatus: @escaping @Sendable (JobStatus, String) -> Void
    ) async throws -> ExtractionResult {
        var bucketID = ""
        var storyToken = ""
        if let m = firstCaptureGroups(in: url, pattern: #"/stories/([^/?]+)/([^/?]+)"#), m.count >= 2 {
            bucketID = m[0]
            storyToken = m[1]
        }
        let decodedID = decodeStoryToken(storyToken) ?? ""
        if !storyToken.isEmpty {
            onLog("Story token: \(storyToken) (decoded ID: \(decodedID.isEmpty ? "none" : decodedID))")
        }

        let (session, cookieHeader, cookieCount, hasUser) = try await prepareFacebookSession(settings: settings)
        onLog("Loaded \(cookieCount) facebook.com cookies (c_user present: \(hasUser))")

        onStatus(.resolving, "Fetching Facebook Story page...")
        let (finalURL, htmlText) = try await fetchHTML(url: url, session: session, cookieHeader: cookieHeader)
        onLog("Final URL: \(finalURL) (HTML len=\(htmlText.count))")
        try checkForAuthWall(finalURL: finalURL)

        let jsonScripts = extractJSONScripts(from: htmlText)
        let targetTokens = [storyToken, decodedID].filter { !$0.isEmpty }
        var foundNodes: [[String: Any]] = []
        var bucketNodes: [[String: Any]] = []

        for data in jsonScripts {
            findStoryNodes(in: data, targetTokens: targetTokens, out: &foundNodes)
            if !bucketID.isEmpty {
                findStoryNodes(in: data, targetTokens: [bucketID], out: &bucketNodes)
            }
        }
        onLog("Matched story nodes: \(foundNodes.count), bucket nodes: \(bucketNodes.count)")

        var publisher: String?
        for node in foundNodes + bucketNodes {
            if let owner = findBucketOwner(in: node) {
                publisher = owner
                break
            }
        }

        var videos: [(key: String, url: String)] = []
        var images: [(area: Int, width: Int, height: Int, uri: String)] = []
        var dashURLs: [DashStream] = []
        for node in foundNodes {
            collectStoryMedia(in: node, videos: &videos, images: &images, dashURLs: &dashURLs)
        }

        var seenVideoKeys: [String: String] = [:]
        for (k, u) in videos where seenVideoKeys[k] == nil {
            seenVideoKeys[k] = u
        }

        images.sort { $0.area > $1.area }
        var seenImgURIs = Set<String>()
        var uniqueImages: [(area: Int, width: Int, height: Int, uri: String)] = []
        for item in images where seenImgURIs.insert(item.uri).inserted {
            uniqueImages.append(item)
        }

        onLog("Publisher: \(publisher ?? "nil"), videos: \(Array(seenVideoKeys.keys)), DASH: \(dashURLs.count), images: \(uniqueImages.count)")

        if seenVideoKeys.isEmpty && dashURLs.isEmpty && uniqueImages.isEmpty {
            let lowerHTML = htmlText.lowercased()
            let hints = ["story is unavailable", "no longer available", "expired", "this content isn't available", "isn't available right now"]
            let foundHint = hints.first { lowerHTML.contains($0) }
            throw DownloadEngineError.noMediaFound(
                foundHint.map { "Facebook Story appears unavailable or expired (\($0))." }
                    ?? "No media items found in Facebook Story."
            )
        }

        let resolvedPublisher = publisher ?? (bucketID.isEmpty ? "facebook_story" : bucketID)
        let prefix = FilenameSanitizer.sanitizePrefix(resolvedPublisher, fallback: "facebook_story")
        let storyIDOut = !decodedID.isEmpty ? decodedID : (!bucketID.isEmpty ? bucketID : "story")
        try FileManager.default.createDirectory(atPath: settings.outputDirectory, withIntermediateDirectories: true)

        if let chosenVideo = pickBestProgressiveVideo(from: seenVideoKeys) {
            onStatus(.downloading, "Downloading story video...")
            let outURL = FilenameSanitizer.uniqueOutputURL(
                directory: settings.outputDirectory,
                baseName: "\(prefix)_\(storyIDOut)",
                ext: "mp4",
                overwrite: settings.overwriteExisting
            )
            let saved = try await downloadAndValidate(
                remoteURL: chosenVideo,
                destinationURL: outURL,
                kind: .mp4,
                session: session
            )
            onLog("SAVED: \(saved.path) (\(saved.fileSizeBytes) bytes)")
            return ExtractionResult(resolvedURL: finalURL, publisher: resolvedPublisher, savedFiles: [saved])
        }

        if !dashURLs.isEmpty {
            let vStreams = dashURLs.filter { $0.mimeType.lowercased().contains("video") }.sorted { $0.bandwidth > $1.bandwidth }
            let aStreams = dashURLs.filter { $0.mimeType.lowercased().contains("audio") }.sorted { $0.bandwidth > $1.bandwidth }
            if let bestVideo = vStreams.first {
                onStatus(.downloading, "Downloading story DASH streams...")
                let outURL = FilenameSanitizer.uniqueOutputURL(
                    directory: settings.outputDirectory,
                    baseName: "\(prefix)_\(storyIDOut)",
                    ext: "mp4",
                    overwrite: settings.overwriteExisting
                )
                let tmpDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("macdownloader-dash-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmpDir) }

                let videoTmp = tmpDir.appendingPathComponent("v.mp4")
                try await downloadRawFile(remoteURL: bestVideo.url, to: videoTmp, session: session)

                if let bestAudio = aStreams.first {
                    guard let ffmpegPath, !ffmpegPath.isEmpty else {
                        throw DownloadEngineError.missingTool(
                            name: "ffmpeg",
                            hint: "Install tools in Settings → Tools to mux separate video/audio streams."
                        )
                    }
                    let audioTmp = tmpDir.appendingPathComponent("a.mp4")
                    try await downloadRawFile(remoteURL: bestAudio.url, to: audioTmp, session: session)
                    onStatus(.muxing, "Muxing DASH video & audio with ffmpeg...")
                    let muxRes = try await ProcessRunner.run(
                        executablePath: ffmpegPath,
                        arguments: ["-y", "-i", videoTmp.path, "-i", audioTmp.path, "-c", "copy", outURL.path]
                    )
                    guard muxRes.exitCode == 0 else {
                        throw DownloadEngineError.commandFailed(
                            tool: "ffmpeg",
                            exitCode: muxRes.exitCode,
                            detail: String(muxRes.stderr.prefix(300))
                        )
                    }
                } else {
                    if FileManager.default.fileExists(atPath: outURL.path) {
                        try FileManager.default.removeItem(at: outURL)
                    }
                    try FileManager.default.moveItem(at: videoTmp, to: outURL)
                }

                switch MagicByteValidator.validate(fileURL: outURL, kind: .mp4) {
                case .success:
                    let size = fileSize(at: outURL.path)
                    let saved = DownloadedFile(path: outURL.path, fileSizeBytes: size)
                    onLog("SAVED: \(saved.path) (\(saved.fileSizeBytes) bytes)")
                    return ExtractionResult(resolvedURL: finalURL, publisher: resolvedPublisher, savedFiles: [saved])
                case .failure(let err):
                    try? FileManager.default.removeItem(at: outURL)
                    throw DownloadEngineError.validationFailed(err.localizedDescription)
                }
            }
        }

        if let bestImage = uniqueImages.first {
            onStatus(.downloading, "Downloading story image...")
            let saved = try await downloadValidatedImage(
                remoteURL: bestImage.uri,
                directory: settings.outputDirectory,
                baseName: "\(prefix)_\(storyIDOut)",
                overwrite: settings.overwriteExisting,
                session: session
            )
            onLog("SAVED: \(saved.path) (\(saved.fileSizeBytes) bytes)")
            return ExtractionResult(resolvedURL: finalURL, publisher: resolvedPublisher, savedFiles: [saved])
        }

        throw DownloadEngineError.noMediaFound("Could not select downloadable media from Facebook Story.")
    }

    // MARK: - Post / Album / Photo Download

    public static func downloadPost(
        url: String,
        settings: AppSettings,
        ytDlpPath: String?,
        ffmpegPath: String?,
        onLog: @escaping @Sendable (String) -> Void,
        onStatus: @escaping @Sendable (JobStatus, String) -> Void,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> ExtractionResult {
        let (session, cookieHeader, cookieCount, hasUser) = try await prepareFacebookSession(settings: settings)
        onLog("Loaded \(cookieCount) facebook.com cookies (c_user present: \(hasUser))")

        onStatus(.resolving, "Fetching Facebook post...")
        let (finalURL, htmlText) = try await fetchHTML(url: url, session: session, cookieHeader: cookieHeader)
        onLog("Final URL: \(finalURL) (HTML len=\(htmlText.count))")
        try checkForAuthWall(finalURL: finalURL)

        let postID = extractPostID(finalURL: finalURL, origURL: url)
        let jsonScripts = extractJSONScripts(from: htmlText)
        onLog("Parsed JSON scripts: \(jsonScripts.count), post_id=\(postID)")

        var publisher: String?
        var photos: [ExtractedPhotoItem] = []
        var expectedCount = 0
        var videoURLs: [String: String] = [:]
        var videoIDs: [String] = []
        var storyPCBSet: String?

        // Case A: direct /photo/ page
        if URL(string: finalURL)?.path.contains("/photo") == true {
            let parsed = parsePhotoPage(jsonScripts: jsonScripts, targetFBID: postID)
            if let owner = parsed.ownerName {
                publisher = owner
            }
            if let uri = parsed.imageURI {
                photos.append(
                    ExtractedPhotoItem(
                        fbid: parsed.foundFBID,
                        pageURL: finalURL,
                        imageURI: uri,
                        width: parsed.width,
                        height: parsed.height
                    )
                )
            }
        }

        // Case B: post page
        if photos.isEmpty {
            var candidates: [[String: Any]] = []
            for data in jsonScripts {
                findStoryCandidates(in: data, out: &candidates)
            }

            var matchTokens = [postID]
            if let pfbid = firstCapture(in: finalURL, pattern: #"(pfbid[A-Za-z0-9]+)"#) {
                matchTokens.append(pfbid)
            }

            candidates.sort { scoreStoryCandidate($0, matchTokens: matchTokens) > scoreStoryCandidate($1, matchTokens: matchTokens) }
            onLog("Story candidates: \(candidates.count)")

            for story in candidates.prefix(10) {
                var extracted = extractFromStory(story)
                if extracted.photos.isEmpty && extracted.videoURLs.isEmpty && extracted.videoIDs.isEmpty,
                   let attachedStory = story["attached_story"] as? [String: Any] {
                    extracted = extractFromStory(attachedStory)
                    if !extracted.photos.isEmpty || !extracted.videoURLs.isEmpty || !extracted.videoIDs.isEmpty {
                        publisher = extractActorName(in: attachedStory) ?? extractActorName(in: story)
                    }
                }
                if !extracted.photos.isEmpty || !extracted.videoURLs.isEmpty || !extracted.videoIDs.isEmpty {
                    photos = extracted.photos
                    expectedCount = extracted.expectedCount
                    videoURLs = extracted.videoURLs
                    videoIDs = extracted.videoIDs
                    storyPCBSet = extracted.storyPCBSet
                    if publisher == nil {
                        publisher = extractActorName(in: story)
                    }
                    break
                }
            }
        }

        if publisher == nil || publisher?.isEmpty == true {
            if let urlUser = extractURLUsername(from: finalURL) {
                publisher = urlUser
            } else if let ogTitle = extractOGTitle(from: htmlText) {
                publisher = ogTitle
            }
        }

        onLog(
            "Publisher: \(publisher ?? "nil"), photos=\(photos.count), expected=\(expectedCount), pcb_set=\(storyPCBSet ?? "nil"), videos=\(Array(videoURLs.keys))"
        )

        try FileManager.default.createDirectory(atPath: settings.outputDirectory, withIntermediateDirectories: true)

        if !photos.isEmpty {
            var upgraded: [(fbid: String, uri: String, width: Int, height: Int)] = []
            var seenFBIDs = Set<String>()

            var setParam: String?
            for photo in photos {
                if let pURL = photo.pageURL,
                   let comps = URLComponents(string: pURL),
                   let sVal = comps.queryItems?.first(where: { $0.name == "set" })?.value {
                    setParam = sVal
                    break
                }
            }
            if setParam == nil {
                setParam = storyPCBSet
            }

            var targetStoryID: String?
            if let pcb = storyPCBSet, pcb.hasPrefix("pcb.") {
                targetStoryID = String(pcb.dropFirst(4))
            } else if let sp = setParam, sp.hasPrefix("pcb.") {
                targetStoryID = String(sp.dropFirst(4))
            }
            onLog("Target album story ID: \(targetStoryID ?? "none")")

            var nextQueue: [String] = []
            onStatus(.downloading, "Resolving & downloading post images...")

            for (idx, photo) in photos.enumerated() {
                try Task.checkCancellation()
                var chosenURI = photo.imageURI
                var chosenW = photo.width
                var chosenH = photo.height

                if var fetchURL = photo.pageURL {
                    if let setParam, !fetchURL.contains("set=") {
                        let sep = fetchURL.contains("?") ? "&" : "?"
                        let encoded = setParam.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? setParam
                        fetchURL = "\(fetchURL)\(sep)set=\(encoded)"
                    }
                    if photo.imageURI.isEmpty || isDownscaledFBImage(uri: photo.imageURI, width: photo.width) || expectedCount > photos.count {
                        do {
                            let (_, pHTML) = try await fetchHTML(url: fetchURL, session: session, cookieHeader: cookieHeader)
                            let pScripts = extractJSONScripts(from: pHTML)
                            let parsed = parsePhotoPage(jsonScripts: pScripts, targetFBID: photo.fbid.isEmpty ? nil : photo.fbid)
                            if targetStoryID == nil, !parsed.containerStoryID.isEmpty {
                                targetStoryID = parsed.containerStoryID
                                onLog("Captured target_story_id=\(parsed.containerStoryID)")
                            }
                            if let hiURI = parsed.imageURI {
                                chosenURI = hiURI
                                chosenW = parsed.width
                                chosenH = parsed.height
                                onLog("Upgraded \(parsed.foundFBID.isEmpty ? photo.fbid : parsed.foundFBID): \(parsed.width)x\(parsed.height)")
                            }
                            if (publisher ?? "").isEmpty, let owner = parsed.ownerName {
                                publisher = owner
                            }
                            for nid in parsed.nextIDs where !nextQueue.contains(nid) {
                                nextQueue.append(nid)
                            }
                        } catch {
                            onLog("Photo upgrade warning (\(fetchURL)): \(error.localizedDescription)")
                        }
                    }
                }

                if !photo.fbid.isEmpty {
                    seenFBIDs.insert(photo.fbid)
                }
                if !chosenURI.isEmpty {
                    upgraded.append((photo.fbid.isEmpty ? "\(upgraded.count + 1)" : photo.fbid, chosenURI, chosenW, chosenH))
                }
                if expectedCount > 0 {
                    onProgress(Double(idx + 1) / Double(max(expectedCount, photos.count)))
                }
            }

            // Traverse nextMedia / nextMediaAfterNodeId / prevMedia strictly inside targetStoryID
            var steps = 0
            while expectedCount > upgraded.count && !nextQueue.isEmpty && steps < 30 {
                try Task.checkCancellation()
                let nextFBID = nextQueue.removeFirst()
                if seenFBIDs.contains(nextFBID) {
                    continue
                }
                steps += 1
                var curNext = "https://www.facebook.com/photo/?fbid=\(nextFBID)"
                if let setParam {
                    let encoded = setParam.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? setParam
                    curNext += "&set=\(encoded)"
                }

                do {
                    let (_, pHTML) = try await fetchHTML(url: curNext, session: session, cookieHeader: cookieHeader)
                    let pScripts = extractJSONScripts(from: pHTML)
                    let parsed = parsePhotoPage(jsonScripts: pScripts, targetFBID: nextFBID)
                    let fidKey = parsed.foundFBID.isEmpty ? nextFBID : parsed.foundFBID
                    seenFBIDs.insert(fidKey)

                    if let targetStoryID, parsed.containerStoryID != targetStoryID {
                        onLog("Skipping out-of-album photo \(fidKey) (story '\(parsed.containerStoryID)' != '\(targetStoryID)')")
                        continue
                    }
                    if let hiURI = parsed.imageURI {
                        upgraded.append((fidKey, hiURI, parsed.width, parsed.height))
                        onLog("Fetched extra slide \(fidKey): \(parsed.width)x\(parsed.height) (story=\(parsed.containerStoryID))")
                        onProgress(Double(upgraded.count) / Double(expectedCount))
                    }
                    if (publisher ?? "").isEmpty, let owner = parsed.ownerName {
                        publisher = owner
                    }
                    for nid in parsed.nextIDs where !seenFBIDs.contains(nid) && !nextQueue.contains(nid) {
                        nextQueue.append(nid)
                    }
                } catch {
                    onLog("Album traversal warning (\(curNext)): \(error.localizedDescription)")
                    break
                }
            }

            if expectedCount > upgraded.count {
                onLog("WARNING: expected \(expectedCount) photos, retrieved \(upgraded.count).")
            }

            let resolvedPublisher = publisher ?? "facebook"
            let prefix = FilenameSanitizer.sanitizePrefix(resolvedPublisher, fallback: "facebook")
            let total = upgraded.count
            var savedFiles: [DownloadedFile] = []

            for (idx, item) in upgraded.enumerated() {
                try Task.checkCancellation()
                let slideIndex = idx + 1
                let baseName = total == 1 ? "\(prefix)_\(postID)" : "\(prefix)_\(postID)_\(slideIndex)"
                let saved = try await downloadValidatedImage(
                    remoteURL: item.uri,
                    directory: settings.outputDirectory,
                    baseName: baseName,
                    overwrite: settings.overwriteExisting,
                    session: session,
                    width: item.width > 0 ? item.width : nil,
                    height: item.height > 0 ? item.height : nil
                )
                onLog("SAVED: \(saved.path) (\(saved.fileSizeBytes) bytes)")
                savedFiles.append(saved)
            }
            return ExtractionResult(resolvedURL: finalURL, publisher: resolvedPublisher, savedFiles: savedFiles)
        }

        // Video post fallback
        let resolvedPublisher = publisher ?? "facebook"
        let prefix = FilenameSanitizer.sanitizePrefix(resolvedPublisher, fallback: "facebook")

        if let chosenVideo = pickBestProgressiveVideo(from: videoURLs) {
            onStatus(.downloading, "Downloading post video...")
            let outURL = FilenameSanitizer.uniqueOutputURL(
                directory: settings.outputDirectory,
                baseName: "\(prefix)_\(postID)",
                ext: "mp4",
                overwrite: settings.overwriteExisting
            )
            let saved = try await downloadAndValidate(
                remoteURL: chosenVideo,
                destinationURL: outURL,
                kind: .mp4,
                session: session
            )
            onLog("SAVED: \(saved.path) (\(saved.fileSizeBytes) bytes)")
            return ExtractionResult(resolvedURL: finalURL, publisher: resolvedPublisher, savedFiles: [saved])
        }

        if let firstVideoID = videoIDs.first, let ytDlpPath {
            onStatus(.downloading, "Downloading embedded video via yt-dlp...")
            let watchURL = "https://www.facebook.com/watch/?v=\(firstVideoID)"
            let files = try await YtDlpRunner.download(
                url: watchURL,
                prefix: "\(prefix)_\(postID)",
                outputDir: settings.outputDirectory,
                ytDlpPath: ytDlpPath,
                ffmpegPath: ffmpegPath,
                settings: settings,
                useCookies: settings.cookieSource != .none,
                onLog: onLog,
                onProgress: onProgress
            )
            if !files.isEmpty {
                return ExtractionResult(resolvedURL: finalURL, publisher: resolvedPublisher, savedFiles: files)
            }
        }

        let lowerHTML = htmlText.lowercased()
        let hints = ["isn't available", "no longer available", "content isn't available", "log in"]
        let hint = hints.first { lowerHTML.contains($0) }
        throw DownloadEngineError.noMediaFound(
            hint.map { "No media items found in post (page says '\($0)')." }
                ?? "No media items found in matched Facebook post."
        )
    }

    // MARK: - Owner Fallback for Reels/Videos

    public static func extractOwnerFromHTML(url: String, settings: AppSettings) async -> String? {
        do {
            let cookies = (try? await ChromiumCookieStore.loadFacebookCookies(settings: settings)) ?? []
            let session = ChromiumCookieStore.makeAuthenticatedSession(cookies: cookies)
            let cookieHeader = ChromiumCookieStore.cookieHeader(for: cookies)
            let (finalURL, htmlText) = try await fetchHTML(url: url, session: session, cookieHeader: cookieHeader)

            guard let targetID = firstCapture(in: finalURL, pattern: #"/(?:reel|videos)/(\d+)"#) else {
                return nil
            }
            for data in extractJSONScripts(from: htmlText) {
                var matched: [[String: Any]] = []
                collectObjectsMatchingVideoID(in: data, targetID: targetID, out: &matched)
                for obj in matched {
                    if let name = extractActorName(in: obj) {
                        return name
                    }
                }
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Pure Parsing Helpers (internal for unit testing)

    public static func decodeStoryToken(_ token: String) -> String? {
        guard !token.isEmpty else { return nil }
        let rem = token.count % 4
        let padded = rem == 0 ? token : token + String(repeating: "=", count: 4 - rem)
        guard let data = Data(base64Encoded: padded),
              let decoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        return firstCapture(in: decoded, pattern: #"(\d{8,})"#)
    }

    public static func parseDashMPD(_ xml: String) -> [DashStream] {
        guard let data = xml.data(using: .utf8) else { return [] }
        let delegate = DashMPDParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.streams
    }

    public static func extractJSONScripts(from html: String) -> [Any] {
        let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = jsonScriptRegex.matches(in: html, options: [], range: nsRange)
        var results: [Any] = []
        results.reserveCapacity(matches.count)

        for m in matches {
            guard m.numberOfRanges > 1,
                  let range = Range(m.range(at: 1), in: html) else { continue }
            let raw = html[range].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty,
                  let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) else { continue }
            results.append(obj)
        }
        return results
    }

    public static func scoreStoryCandidate(_ story: [String: Any], matchTokens: [String]) -> Int {
        var score = 0
        if let jsonData = try? JSONSerialization.data(withJSONObject: story),
           let serialized = String(data: jsonData, encoding: .utf8) {
            for tok in matchTokens where !tok.isEmpty && serialized.contains(tok) {
                score += 100
            }
        }
        if let atts = story["attachments"] as? [Any], !atts.isEmpty {
            score += 10
        }
        if let actors = story["actors"] as? [Any], !actors.isEmpty {
            score += 5
        }
        return score
    }

    public static func extractFromStory(_ story: [String: Any]) -> ExtractedStoryPayload {
        var photos: [ExtractedPhotoItem] = []
        var photoIndexByKey: [String: Int] = [:]
        var videoURLs: [String: String] = [:]
        var videoIDs: [String] = []
        var expectedCount = 0
        var directMediasetToken: String?

        func addMediaNode(_ media: [String: Any], fallbackURL: String? = nil) {
            collectVideoURLsFromMedia(media, outURLs: &videoURLs, videoIDs: &videoIDs)
            let typename = (media["__typename"] as? String) ?? ""
            if typename == "Video" &&
                media["image"] == nil &&
                media["viewer_image"] == nil &&
                media["photo_image"] == nil {
                return
            }
            let fbid = stringID(media["id"]) ?? ""
            let picked = pickBestImage(from: media)
            // Keep Photo nodes that have an fbid even when no URI is embedded so /photo/?fbid=... can resolve them.
            if picked == nil && (fbid.isEmpty || (typename != "Photo" && !typename.isEmpty)) {
                return
            }
            let uri = picked?.uri ?? ""
            let w = picked?.width ?? 0
            let h = picked?.height ?? 0

            let mURL = media["url"] as? String
            let pageURL: String?
            if let fallbackURL, fallbackURL.contains("set=") {
                pageURL = fallbackURL
            } else if let mURL, mURL.contains("set=") {
                pageURL = mURL
            } else if let mURL {
                pageURL = mURL
            } else if let fallbackURL {
                pageURL = fallbackURL
            } else if !fbid.isEmpty {
                pageURL = "https://www.facebook.com/photo/?fbid=\(fbid)"
            } else {
                pageURL = nil
            }

            let key = fbid.isEmpty ? uri : fbid
            guard !key.isEmpty else { return }

            if let existingIdx = photoIndexByKey[key] {
                let existing = photos[existingIdx]
                let newArea = w * h
                let oldArea = existing.width * existing.height
                let shouldUpgradeURI = !uri.isEmpty && (existing.imageURI.isEmpty || newArea > oldArea)
                let chosenURI = shouldUpgradeURI ? uri : existing.imageURI
                let chosenW = shouldUpgradeURI ? w : existing.width
                let chosenH = shouldUpgradeURI ? h : existing.height
                let chosenPageURL: String?
                if let pageURL, pageURL.contains("set="), !(existing.pageURL?.contains("set=") ?? false) {
                    chosenPageURL = pageURL
                } else {
                    chosenPageURL = existing.pageURL ?? pageURL
                }
                photos[existingIdx] = ExtractedPhotoItem(
                    fbid: existing.fbid.isEmpty ? fbid : existing.fbid,
                    pageURL: chosenPageURL,
                    imageURI: chosenURI,
                    width: chosenW,
                    height: chosenH
                )
                return
            }

            photoIndexByKey[key] = photos.count
            photos.append(ExtractedPhotoItem(fbid: fbid, pageURL: pageURL, imageURI: uri, width: w, height: h))
        }

        func subattachmentSortOrder(_ key: String) -> (Int, String) {
            let lower = key.lowercased()
            let priorityOrder = [
                "all_subattachments",
                "five_photos_subattachments",
                "four_photos_subattachments",
                "three_photos_subattachments",
                "two_photos_subattachments",
                "subattachments",
                "frame_sublayout_subattachments",
            ]
            if let idx = priorityOrder.firstIndex(of: lower) {
                return (idx, lower)
            }
            return (priorityOrder.count, lower)
        }

        func processSubattachments(in container: [String: Any]) {
            let subKeys = container.keys
                .filter { $0.lowercased().contains("subattachment") }
                .sorted { subattachmentSortOrder($0) < subattachmentSortOrder($1) }

            for subKey in subKeys {
                guard let subBox = container[subKey] as? [String: Any] else { continue }
                let cnt = intValue(subBox["count"]) ?? 0
                if cnt > expectedCount {
                    expectedCount = cnt
                }
                if let nodes = subBox["nodes"] as? [[String: Any]] {
                    for node in nodes {
                        if let media = node["media"] as? [String: Any] {
                            addMediaNode(media, fallbackURL: node["url"] as? String)
                        }
                    }
                }
            }
        }

        if let attachments = story["attachments"] as? [[String: Any]] {
            for att in attachments {
                let styles = att["styles"] as? [String: Any]
                let sAtt = styles?["attachment"] as? [String: Any]

                if let sAtt {
                    if directMediasetToken == nil,
                       let token = sAtt["mediaset_token"] as? String,
                       token.hasPrefix("pcb.") {
                        directMediasetToken = token
                    }
                    processSubattachments(in: sAtt)
                    if let media = sAtt["media"] as? [String: Any] {
                        addMediaNode(media, fallbackURL: sAtt["url"] as? String)
                    }
                }
                processSubattachments(in: att)
                if let media = att["media"] as? [String: Any] {
                    addMediaNode(media, fallbackURL: att["url"] as? String)
                }
            }
        }

        var storyPCBSet: String? = directMediasetToken
        if storyPCBSet == nil,
           let jsonData = try? JSONSerialization.data(withJSONObject: story),
           let serialized = String(data: jsonData, encoding: .utf8) {
            storyPCBSet = firstCapture(in: serialized, pattern: #"(pcb\.\d+)"#)
        }

        return ExtractedStoryPayload(
            photos: photos,
            expectedCount: expectedCount,
            videoURLs: videoURLs,
            videoIDs: videoIDs,
            storyPCBSet: storyPCBSet
        )
    }

    public static func parsePhotoPage(jsonScripts: [Any], targetFBID: String?) -> ParsedPhotoPage {
        var nodes: [[String: Any]] = []
        for data in jsonScripts {
            findCurrMediaNodes(in: data, targetFBID: targetFBID, out: &nodes)
        }

        var uri: String?
        var w = 0
        var h = 0
        var ownerName: String?
        var nextIDs: [String] = []
        var foundFBID = targetFBID ?? ""
        var containerStoryID = ""

        for n in nodes {
            let cm = (n["currMedia"] as? [String: Any]) ?? n
            if let cs = cm["container_story"] as? [String: Any], containerStoryID.isEmpty {
                containerStoryID = stringID(cs["legacy_story_hideable_id"]) ?? ""
            }
            if let (u, cw, ch) = pickBestImage(from: cm), cw * ch >= w * h {
                uri = u
                w = cw
                h = ch
                if let idStr = stringID(cm["id"]), !idStr.isEmpty {
                    foundFBID = idStr
                }
            }
            if ownerName == nil {
                ownerName = extractActorName(in: cm) ?? extractActorName(in: n)
            }
            for nk in ["nextMedia", "nextMediaAfterNodeId", "prevMedia"] {
                extractNextIDs(from: n[nk], out: &nextIDs)
            }
        }

        return ParsedPhotoPage(
            foundFBID: foundFBID,
            imageURI: uri,
            width: w,
            height: h,
            ownerName: ownerName,
            nextIDs: nextIDs,
            containerStoryID: containerStoryID
        )
    }

    public static func isDownscaledFBImage(uri: String, width: Int) -> Bool {
        if width > 0 && width < 900 {
            return true
        }
        if uri.contains("stp=") && (uri.contains("_s") || uri.contains("dst-jpg_p") || uri.contains("dst-jpg_s")) {
            return true
        }
        return false
    }

    // MARK: - Internal Tree Walkers & Networking

    private static func prepareFacebookSession(
        settings: AppSettings
    ) async throws -> (session: URLSession, cookieHeader: String, count: Int, hasUser: Bool) {
        let cookies = try await ChromiumCookieStore.loadFacebookCookies(settings: settings)
        let session = ChromiumCookieStore.makeAuthenticatedSession(cookies: cookies)
        let header = ChromiumCookieStore.cookieHeader(for: cookies)
        let hasUser = cookies.contains { $0.name == "c_user" }
        return (session, header, cookies.count, hasUser)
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

    private static func checkForAuthWall(finalURL: String) throws {
        if finalURL.contains("/login") {
            throw DownloadEngineError.authRequired(
                "Facebook redirected to login. Make sure you are logged into Facebook in your selected browser (or cookies.txt) and grant Full Disk Access if needed."
            )
        }
        if finalURL.contains("/checkpoint") || finalURL.contains("two_factor") {
            throw DownloadEngineError.authRequired("Facebook checkpoint or 2FA wall encountered.")
        }
    }

    private static func downloadRawFile(remoteURL: String, to destination: URL, session: URLSession) async throws {
        guard let url = URL(string: remoteURL) else {
            throw DownloadEngineError.invalidURL(remoteURL)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (tmpURL, response) = try await session.download(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DownloadEngineError.commandFailed(tool: "HTTP", exitCode: Int32(http.statusCode), detail: remoteURL)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tmpURL, to: destination)
    }

    private static func downloadAndValidate(
        remoteURL: String,
        destinationURL: URL,
        kind: ValidationKind,
        session: URLSession
    ) async throws -> DownloadedFile {
        let tmpURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".tmp_\(UUID().uuidString)")
        try await downloadRawFile(remoteURL: remoteURL, to: tmpURL, session: session)

        switch MagicByteValidator.validate(fileURL: tmpURL, kind: kind) {
        case .success:
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tmpURL, to: destinationURL)
            return DownloadedFile(path: destinationURL.path, fileSizeBytes: fileSize(at: destinationURL.path))
        case .failure(let err):
            try? FileManager.default.removeItem(at: tmpURL)
            throw DownloadEngineError.validationFailed(err.localizedDescription)
        }
    }

    private static func downloadValidatedImage(
        remoteURL: String,
        directory: String,
        baseName: String,
        overwrite: Bool,
        session: URLSession,
        width: Int? = nil,
        height: Int? = nil
    ) async throws -> DownloadedFile {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let tmpURL = dirURL.appendingPathComponent(".tmp_\(baseName)_\(UUID().uuidString.prefix(6))")
        try await downloadRawFile(remoteURL: remoteURL, to: tmpURL, session: session)

        switch MagicByteValidator.validate(fileURL: tmpURL, kind: .image) {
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
            try FileManager.default.moveItem(at: tmpURL, to: outURL)
            return DownloadedFile(
                path: outURL.path,
                fileSizeBytes: fileSize(at: outURL.path),
                mediaKind: .image,
                width: width,
                height: height
            )
        case .failure(let err):
            try? FileManager.default.removeItem(at: tmpURL)
            throw DownloadEngineError.validationFailed(err.localizedDescription)
        }
    }

    private static func pickBestProgressiveVideo(from urls: [String: String]) -> String? {
        for key in [
            "browser_native_hd_url",
            "playable_url_quality_hd",
            "progressive_HD",
            "browser_native_sd_url",
            "playable_url",
            "progressive_SD",
            "progressive_url",
        ] {
            if let v = urls[key] {
                return v
            }
        }
        return nil
    }

    private static func extractPostID(finalURL: String, origURL: String) -> String {
        if let comps = URLComponents(string: finalURL) {
            if let fbid = comps.queryItems?.first(where: { $0.name == "fbid" })?.value, !fbid.isEmpty {
                return fbid
            }
            if let sfbid = comps.queryItems?.first(where: { $0.name == "story_fbid" })?.value, !sfbid.isEmpty {
                return sfbid
            }
        }
        for pat in [
            #"/posts/([A-Za-z0-9]+)"#,
            #"/videos/(\d+)"#,
            #"/reel/(\d+)"#,
            #"/share/p/([A-Za-z0-9]+)"#,
        ] {
            if let hit = firstCapture(in: finalURL, pattern: pat) ?? firstCapture(in: origURL, pattern: pat) {
                return hit
            }
        }
        return "post"
    }

    private static func extractURLUsername(from finalURL: String) -> String? {
        guard let url = URL(string: finalURL) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        let reserved: Set<String> = ["share", "photo", "photo.php", "permalink.php", "watch", "reel", "groups", "stories"]
        if let first = parts.first, !reserved.contains(first) {
            return first
        }
        return nil
    }

    private static func extractOGTitle(from html: String) -> String? {
        let pattern = #"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']"#
        guard let raw = firstCapture(in: html, pattern: pattern) else { return nil }
        let unescaped = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        let candidate = unescaped.components(separatedBy: "|").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !candidate.isEmpty && candidate.lowercased() != "facebook" {
            return candidate
        }
        return nil
    }

    private static func findStoryNodes(in obj: Any, targetTokens: [String], out: inout [[String: Any]]) {
        if let dict = obj as? [String: Any] {
            for key in ["id", "story_id", "deduplication_key"] {
                if let val = dict[key] as? String,
                   targetTokens.contains(where: { !$0.isEmpty && val.contains($0) }) {
                    out.append(dict)
                    break
                }
            }
            for v in dict.values {
                findStoryNodes(in: v, targetTokens: targetTokens, out: &out)
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                findStoryNodes(in: item, targetTokens: targetTokens, out: &out)
            }
        }
    }

    private static func findBucketOwner(in obj: Any) -> String? {
        if let dict = obj as? [String: Any] {
            for k in ["story_bucket_owner", "owner", "author", "actor"] {
                if let sub = dict[k] as? [String: Any],
                   let name = sub["name"] as? String {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            if let actors = dict["actors"] as? [[String: Any]] {
                for a in actors {
                    if let name = a["name"] as? String {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    }
                }
            }
            for v in dict.values {
                if let res = findBucketOwner(in: v) { return res }
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                if let res = findBucketOwner(in: item) { return res }
            }
        }
        return nil
    }

    private static func collectStoryMedia(
        in obj: Any,
        videos: inout [(key: String, url: String)],
        images: inout [(area: Int, width: Int, height: Int, uri: String)],
        dashURLs: inout [DashStream]
    ) {
        if let dict = obj as? [String: Any] {
            for k in [
                "browser_native_hd_url",
                "browser_native_sd_url",
                "playable_url_quality_hd",
                "playable_url",
                "progressive_url",
            ] {
                if let v = dict[k] as? String, v.hasPrefix("http") {
                    videos.append((k, v))
                }
            }
            if let progList = dict["progressive_urls"] as? [[String: Any]] {
                for entry in progList {
                    if let u = entry["progressive_url"] as? String, u.hasPrefix("http") {
                        let meta = entry["metadata"] as? [String: Any]
                        let q = (meta?["quality"] as? String) ?? "unknown"
                        videos.append(("progressive_\(q)", u))
                    }
                }
            }
            if let baseURL = dict["base_url"] as? String, baseURL.hasPrefix("http") {
                let mime = (dict["mime_type"] as? String) ?? ""
                let bw = intValue(dict["bandwidth"]) ?? 0
                dashURLs.append(DashStream(mimeType: mime, bandwidth: bw, url: baseURL))
            }
            for dk in ["dash_manifest", "dash_manifest_xml_string"] {
                if let xml = dict[dk] as? String, xml.contains("<MPD") {
                    dashURLs.append(contentsOf: parseDashMPD(xml))
                }
            }
            for ik in ["image", "image_high", "full_image", "photo_image", "previewImage"] {
                if let sub = dict[ik] as? [String: Any],
                   let uri = sub["uri"] as? String, uri.hasPrefix("http") {
                    let w = intValue(sub["width"]) ?? 0
                    let h = intValue(sub["height"]) ?? 0
                    if w >= 200 || (w == 0 && !uri.contains("t15.5256") && !uri.contains("p50x50") && !uri.contains("s40x40")) {
                        images.append((w * h, w, h, uri))
                    }
                }
            }
            for v in dict.values {
                collectStoryMedia(in: v, videos: &videos, images: &images, dashURLs: &dashURLs)
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                collectStoryMedia(in: item, videos: &videos, images: &images, dashURLs: &dashURLs)
            }
        }
    }

    private static func findCurrMediaNodes(in obj: Any, targetFBID: String?, out: inout [[String: Any]]) {
        if let dict = obj as? [String: Any] {
            if dict["currMedia"] is [String: Any] ||
                dict["nextMedia"] is [String: Any] ||
                dict["prevMedia"] is [String: Any] ||
                dict["nextMediaAfterNodeId"] is [String: Any] {
                out.append(dict)
            } else if let targetFBID,
                      stringID(dict["id"]) == targetFBID,
                      (dict["image"] is [String: Any] || dict["viewer_image"] is [String: Any]) {
                out.append(dict)
            }
            for v in dict.values {
                findCurrMediaNodes(in: v, targetFBID: targetFBID, out: &out)
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                findCurrMediaNodes(in: item, targetFBID: targetFBID, out: &out)
            }
        }
    }

    private static func findStoryCandidates(in obj: Any, out: inout [[String: Any]]) {
        if let dict = obj as? [String: Any] {
            if let cs = dict["comet_sections"] as? [String: Any],
               let content = cs["content"] as? [String: Any],
               let story = content["story"] as? [String: Any] {
                out.append(story)
            }
            if let atts = dict["attachments"] as? [Any], !atts.isEmpty,
               (dict["actors"] is [Any] ||
                dict["comet_sections"] is [String: Any] ||
                dict["post_id"] is String ||
                dict["id"] is String) {
                out.append(dict)
            }
            for v in dict.values {
                findStoryCandidates(in: v, out: &out)
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                findStoryCandidates(in: item, out: &out)
            }
        }
    }

    private static func extractActorName(in obj: Any) -> String? {
        if let dict = obj as? [String: Any] {
            if let actors = dict["actors"] as? [[String: Any]] {
                for a in actors {
                    if let name = a["name"] as? String {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    }
                }
            }
            for k in ["owner", "video_owner", "author", "actor"] {
                if let sub = dict[k] as? [String: Any],
                   let name = sub["name"] as? String {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            if let cs = dict["comet_sections"] {
                if let res = extractActorName(in: cs) { return res }
            }
            for k in ["context_layout", "story", "actor_photo"] {
                if let sub = dict[k] {
                    if let res = extractActorName(in: sub) { return res }
                }
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                if let res = extractActorName(in: item) { return res }
            }
        }
        return nil
    }

    private static func pickBestImage(from media: [String: Any]) -> (uri: String, width: Int, height: Int)? {
        var bestURI: String?
        var bestArea = -1
        var bestW = 0
        var bestH = 0

        for key in ["viewer_image", "full_image", "image", "photo_image", "high_res_image", "previewImage"] {
            if let sub = media[key] as? [String: Any],
               let uri = sub["uri"] as? String, uri.hasPrefix("http") {
                let w = intValue(sub["width"]) ?? 0
                let h = intValue(sub["height"]) ?? 0
                let area = w * h
                if area > bestArea || (area == bestArea && bestURI == nil) {
                    bestArea = area
                    bestURI = uri
                    bestW = w
                    bestH = h
                }
            }
        }
        guard let bestURI else { return nil }
        return (bestURI, bestW, bestH)
    }

    private static func collectVideoURLsFromMedia(
        _ media: [String: Any],
        outURLs: inout [String: String],
        videoIDs: inout [String]
    ) {
        if (media["__typename"] as? String) == "Video",
           let idStr = stringID(media["id"]), !idStr.isEmpty {
            videoIDs.append(idStr)
        }
        var stack: [Any] = [media]
        while let cur = stack.popLast() {
            if let dict = cur as? [String: Any] {
                for k in [
                    "browser_native_hd_url",
                    "playable_url_quality_hd",
                    "browser_native_sd_url",
                    "playable_url",
                    "progressive_url",
                ] {
                    if let val = dict[k] as? String, val.hasPrefix("http"), outURLs[k] == nil {
                        outURLs[k] = val
                    }
                }
                if let progList = dict["progressive_urls"] as? [[String: Any]] {
                    for entry in progList {
                        if let u = entry["progressive_url"] as? String, u.hasPrefix("http") {
                            let meta = entry["metadata"] as? [String: Any]
                            let q = (meta?["quality"] as? String) ?? "unknown"
                            let key = "progressive_\(q)"
                            if outURLs[key] == nil {
                                outURLs[key] = u
                            }
                        }
                    }
                }
                stack.append(contentsOf: dict.values)
            } else if let arr = cur as? [Any] {
                stack.append(contentsOf: arr)
            }
        }
    }

    private static func extractNextIDs(from container: Any?, out: inout [String]) {
        guard let dict = container as? [String: Any] else { return }
        if let idStr = dict["id"] as? String,
           !idStr.isEmpty,
           idStr.allSatisfy(\.isNumber),
           !out.contains(idStr) {
            out.append(idStr)
        }
        if let edges = dict["edges"] as? [[String: Any]] {
            for edge in edges {
                if let node = edge["node"] as? [String: Any],
                   let nid = stringID(node["id"]),
                   !nid.isEmpty,
                   !out.contains(nid) {
                    out.append(nid)
                }
            }
        }
    }

    private static func collectObjectsMatchingVideoID(in obj: Any, targetID: String, out: inout [[String: Any]]) {
        if let dict = obj as? [String: Any] {
            if stringID(dict["id"]) == targetID || stringID(dict["video_id"]) == targetID {
                out.append(dict)
            }
            for v in dict.values {
                collectObjectsMatchingVideoID(in: v, targetID: targetID, out: &out)
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                collectObjectsMatchingVideoID(in: item, targetID: targetID, out: &out)
            }
        }
    }

    private static func stringID(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func fileSize(at path: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        firstCaptureGroups(in: text, pattern: pattern)?.first
    }

    private static func firstCaptureGroups(in text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1 else { return nil }
        var groups: [String] = []
        for idx in 1..<match.numberOfRanges {
            if let r = Range(match.range(at: idx), in: text) {
                groups.append(String(text[r]))
            }
        }
        return groups
    }
}

private final class DashMPDParserDelegate: NSObject, XMLParserDelegate {
    var streams: [DashStream] = []
    private var currentAdaptationMime = ""
    private var currentRepMime = ""
    private var currentRepBandwidth = 0
    private var inRepresentation = false
    private var inBaseURL = false
    private var currentBaseURL = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch localName {
        case "AdaptationSet":
            currentAdaptationMime = attributeDict["mimeType"] ?? attributeDict["contentType"] ?? ""
        case "Representation":
            inRepresentation = true
            let repMime = attributeDict["mimeType"] ?? ""
            currentRepMime = repMime.isEmpty ? currentAdaptationMime : repMime
            currentRepBandwidth = Int(attributeDict["bandwidth"] ?? "0") ?? 0
        case "BaseURL" where inRepresentation:
            inBaseURL = true
            currentBaseURL = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inBaseURL {
            currentBaseURL += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let localName = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch localName {
        case "BaseURL":
            if inBaseURL {
                let trimmed = currentBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("http") {
                    streams.append(
                        DashStream(mimeType: currentRepMime, bandwidth: currentRepBandwidth, url: trimmed)
                    )
                }
                inBaseURL = false
                currentBaseURL = ""
            }
        case "Representation":
            inRepresentation = false
        case "AdaptationSet":
            currentAdaptationMime = ""
        default:
            break
        }
    }
}
