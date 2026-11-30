import Foundation

public enum JobStatus: String, Codable, Sendable {
    case queued
    case resolving
    case downloading
    case muxing
    case completed
    case failed
    case cancelled

    public var isActive: Bool {
        switch self {
        case .queued, .resolving, .downloading, .muxing:
            return true
        case .completed, .failed, .cancelled:
            return false
        }
    }

    public var displayTitle: String {
        switch self {
        case .queued: return "Queued"
        case .resolving: return "Resolving..."
        case .downloading: return "Downloading"
        case .muxing: return "Muxing..."
        case .completed: return "Completed"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }
}

public enum MediaKind: String, Codable, Sendable {
    case video
    case image
    case audio
    case other

    public static func from(fileExtension ext: String) -> MediaKind {
        switch ext.lowercased() {
        case "mp4", "mov", "mkv", "webm", "m4v":
            return .video
        case "jpg", "jpeg", "png", "webp", "gif", "heic":
            return .image
        case "m4a", "mp3", "aac", "wav", "opus", "flac":
            return .audio
        default:
            return .other
        }
    }
}

public struct DownloadedFile: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let path: String
    public let filename: String
    public let fileSizeBytes: Int64
    public let mediaKind: MediaKind
    public let width: Int?
    public let height: Int?

    public init(
        id: UUID = UUID(),
        path: String,
        filename: String? = nil,
        fileSizeBytes: Int64,
        mediaKind: MediaKind? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.id = id
        self.path = path
        let url = URL(fileURLWithPath: path)
        self.filename = filename ?? url.lastPathComponent
        self.fileSizeBytes = fileSizeBytes
        self.mediaKind = mediaKind ?? MediaKind.from(fileExtension: url.pathExtension)
        self.width = width
        self.height = height
    }

    public var fileURL: URL {
        URL(fileURLWithPath: path)
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

public struct DownloadJob: Codable, Identifiable, Sendable {
    public let id: UUID
    public var originalURL: String
    public var resolvedURL: String?
    public var platform: MediaPlatform
    public var status: JobStatus
    public var progress: Double?
    public var statusMessage: String
    public var publisher: String?
    public var savedFiles: [DownloadedFile]
    public var logs: [String]
    public var errorMessage: String?
    public let createdAt: Date
    public var completedAt: Date?

    public init(
        id: UUID = UUID(),
        originalURL: String,
        resolvedURL: String? = nil,
        platform: MediaPlatform? = nil,
        status: JobStatus = .queued,
        progress: Double? = nil,
        statusMessage: String = "Waiting in queue...",
        publisher: String? = nil,
        savedFiles: [DownloadedFile] = [],
        logs: [String] = [],
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.originalURL = originalURL
        self.resolvedURL = resolvedURL
        self.platform = platform ?? MediaPlatform.classify(urlString: originalURL)
        self.status = status
        self.progress = progress
        self.statusMessage = statusMessage
        self.publisher = publisher
        self.savedFiles = savedFiles
        self.logs = logs
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}
