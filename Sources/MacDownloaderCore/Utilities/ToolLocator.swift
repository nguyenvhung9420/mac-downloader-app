import Foundation

public struct ToolStatus: Identifiable, Equatable, Sendable {
    public let name: String
    public let path: String?
    public let version: String?
    public var isAvailable: Bool { path != nil }
    public var id: String { name }

    public init(name: String, path: String?, version: String?) {
        self.name = name
        self.path = path
        self.version = version
    }
}

public enum BrowserDatabaseAccess: Equatable, Sendable {
    case accessible(path: String)
    case permissionDenied(path: String)
    case notFound(path: String)
    case notApplicable
}

public enum ToolLocator {
    public static func findBinary(named name: String, customPath: String? = nil) -> String? {
        let fm = FileManager.default
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty,
           fm.isExecutableFile(atPath: custom) {
            return custom
        }

        let home = fm.homeDirectoryForCurrentUser.path
        var candidates = [
            "\(home)/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/Library/Python/3.13/bin/\(name)",
            "\(home)/Library/Python/3.12/bin/\(name)",
            "\(home)/Library/Python/3.11/bin/\(name)",
            "\(home)/Library/Python/3.10/bin/\(name)",
            "\(home)/Library/Python/3.9/bin/\(name)",
            "/usr/bin/\(name)",
        ]

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/\(name)")
            }
        }

        for candidate in candidates {
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func checkAllTools(settings: AppSettings) async -> [ToolStatus] {
        let specs: [(name: String, custom: String, versionFlag: String)] = [
            ("yt-dlp", settings.customYtDlpPath, "--version"),
            ("gallery-dl", settings.customGalleryDlPath, "--version"),
            ("ffmpeg", settings.customFFmpegPath, "-version"),
        ]

        var results: [ToolStatus] = []
        for spec in specs {
            guard let path = findBinary(named: spec.name, customPath: spec.custom) else {
                results.append(ToolStatus(name: spec.name, path: nil, version: nil))
                continue
            }
            let version = await readToolVersion(path: path, flag: spec.versionFlag)
            results.append(ToolStatus(name: spec.name, path: path, version: version))
        }
        return results
    }

    private static func readToolVersion(path: String, flag: String) async -> String? {
        do {
            let result = try await ProcessRunner.run(executablePath: path, arguments: [flag])
            guard result.exitCode == 0 else { return nil }
            let firstLine = result.stdout
                .components(separatedBy: .newlines)
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return firstLine?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    public static func checkChromiumDatabaseAccess(source: BrowserCookieSource) -> BrowserDatabaseAccess {
        guard let subpath = source.chromiumSupportSubpath else {
            return .notApplicable
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let basePath = "\(home)/Library/Application Support/\(subpath)"
        let fm = FileManager.default

        do {
            _ = try fm.contentsOfDirectory(atPath: basePath)
            let defaultCookies = "\(basePath)/Default/Cookies"
            if fm.fileExists(atPath: defaultCookies) {
                return fm.isReadableFile(atPath: defaultCookies)
                    ? .accessible(path: defaultCookies)
                    : .permissionDenied(path: defaultCookies)
            }
            return .accessible(path: basePath)
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain &&
                (error.code == NSFileReadNoPermissionError || error.code == NSFileNoSuchFileError && errno == EPERM) {
                return .permissionDenied(path: basePath)
            }
            if error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)) {
                return .permissionDenied(path: basePath)
            }
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain &&
               (underlying.code == Int(EPERM) || underlying.code == Int(EACCES)) {
                return .permissionDenied(path: basePath)
            }
            return .notFound(path: basePath)
        }
    }
}
