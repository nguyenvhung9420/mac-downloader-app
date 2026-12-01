import Foundation

public enum MediaPlatform: String, Codable, CaseIterable, Sendable {
    case facebookStory
    case facebookPost
    case facebookReel
    case facebookVideo
    case instagramPost
    case instagramReel
    case threads
    case youtube
    case tiktok
    case twitterX
    case other

    public static func classify(urlString: String) -> MediaPlatform {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("facebook.com/stories/") {
            return .facebookStory
        }
        if lower.contains("facebook.com") && (
            lower.contains("/share/p/") ||
            lower.contains("/posts/") ||
            lower.contains("/permalink.php") ||
            lower.contains("/photo")
        ) {
            return .facebookPost
        }
        if lower.contains("facebook.com") && (
            lower.contains("/share/r/") ||
            lower.contains("/reel/")
        ) {
            return .facebookReel
        }
        if (lower.contains("facebook.com") && (
            lower.contains("/share/v/") ||
            lower.contains("/videos/") ||
            lower.contains("/watch")
        )) || lower.contains("fb.watch/") {
            return .facebookVideo
        }
        if lower.contains("instagram.com/p/") {
            return .instagramPost
        }
        if lower.contains("instagram.com/reel/") ||
            lower.contains("instagram.com/reels/") ||
            lower.contains("instagram.com/stories/") {
            return .instagramReel
        }
        if lower.contains("threads.com") || lower.contains("threads.net") {
            return .threads
        }
        if lower.contains("youtube.com") || lower.contains("youtu.be/") {
            return .youtube
        }
        if lower.contains("tiktok.com") {
            return .tiktok
        }
        if lower.contains("x.com/") || lower.contains("twitter.com/") {
            return .twitterX
        }
        return .other
    }

    public var displayName: String {
        switch self {
        case .facebookStory: return "Facebook Story"
        case .facebookPost: return "Facebook Post"
        case .facebookReel: return "Facebook Reel"
        case .facebookVideo: return "Facebook Video"
        case .instagramPost: return "Instagram Post"
        case .instagramReel: return "Instagram Reel"
        case .threads: return "Threads"
        case .youtube: return "YouTube"
        case .tiktok: return "TikTok"
        case .twitterX: return "X / Twitter"
        case .other: return "Web Media"
        }
    }

    public var systemImage: String {
        switch self {
        case .facebookStory: return "circle.dashed.inset.filled"
        case .facebookPost: return "photo.on.rectangle.angled"
        case .facebookReel: return "play.rectangle.fill"
        case .facebookVideo: return "video.fill"
        case .instagramPost: return "square.stack.fill"
        case .instagramReel: return "film.fill"
        case .threads: return "at"
        case .youtube: return "play.tv.fill"
        case .tiktok: return "music.note"
        case .twitterX: return "bubble.left.and.bubble.right.fill"
        case .other: return "arrow.down.doc.fill"
        }
    }

    public var accentToken: String {
        switch self {
        case .facebookStory, .facebookPost, .facebookReel, .facebookVideo:
            return "blue"
        case .instagramPost, .instagramReel:
            return "pink"
        case .threads:
            return "purple"
        case .youtube:
            return "red"
        case .tiktok:
            return "teal"
        case .twitterX:
            return "indigo"
        case .other:
            return "gray"
        }
    }
}
