import Foundation

public enum BrowserCookieSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case chrome
    case brave
    case edge
    case chromium
    case vivaldi
    case firefox
    case safari
    case cookiesFile
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chrome: return "Google Chrome"
        case .brave: return "Brave"
        case .edge: return "Microsoft Edge"
        case .chromium: return "Chromium"
        case .vivaldi: return "Vivaldi"
        case .firefox: return "Firefox"
        case .safari: return "Safari"
        case .cookiesFile: return "Netscape cookies.txt File"
        case .none: return "None (Public Only)"
        }
    }

    public var ytDlpBrowserName: String? {
        switch self {
        case .chrome: return "chrome"
        case .brave: return "brave"
        case .edge: return "edge"
        case .chromium: return "chromium"
        case .vivaldi: return "vivaldi"
        case .firefox: return "firefox"
        case .safari: return "safari"
        case .cookiesFile, .none: return nil
        }
    }

    public var galleryDlBrowserName: String? {
        ytDlpBrowserName
    }

    public var chromiumSupportSubpath: String? {
        switch self {
        case .chrome: return "Google/Chrome"
        case .brave: return "BraveSoftware/Brave-Browser"
        case .edge: return "Microsoft Edge"
        case .chromium: return "Chromium"
        case .vivaldi: return "Vivaldi"
        case .firefox, .safari, .cookiesFile, .none: return nil
        }
    }

    public var macKeyringName: String? {
        switch self {
        case .chrome: return "Chrome"
        case .brave: return "Brave"
        case .edge: return "Microsoft Edge"
        case .chromium: return "Chromium"
        case .vivaldi: return "Vivaldi"
        case .firefox, .safari, .cookiesFile, .none: return nil
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var outputDirectory: String
    public var cookieSource: BrowserCookieSource
    public var browserProfile: String
    public var cookiesFilePath: String
    public var customYtDlpPath: String
    public var customGalleryDlPath: String
    public var customFFmpegPath: String
    public var maxConcurrentDownloads: Int
    public var overwriteExisting: Bool
    public var autoDetectClipboard: Bool

    public static var defaultOutputDirectory: String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Downloads", isDirectory: true)
                .path
    }

    public init(
        outputDirectory: String = AppSettings.defaultOutputDirectory,
        cookieSource: BrowserCookieSource = .chrome,
        browserProfile: String = "",
        cookiesFilePath: String = "",
        customYtDlpPath: String = "",
        customGalleryDlPath: String = "",
        customFFmpegPath: String = "",
        maxConcurrentDownloads: Int = 2,
        overwriteExisting: Bool = true,
        autoDetectClipboard: Bool = false
    ) {
        self.outputDirectory = outputDirectory
        self.cookieSource = cookieSource
        self.browserProfile = browserProfile
        self.cookiesFilePath = cookiesFilePath
        self.customYtDlpPath = customYtDlpPath
        self.customGalleryDlPath = customGalleryDlPath
        self.customFFmpegPath = customFFmpegPath
        self.maxConcurrentDownloads = min(max(maxConcurrentDownloads, 1), 4)
        self.overwriteExisting = overwriteExisting
        self.autoDetectClipboard = autoDetectClipboard
    }
}
