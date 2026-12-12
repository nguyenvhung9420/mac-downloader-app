# MacDownloader

Native macOS SwiftUI media downloader built around the silent downloading workflows developed in conversation `0d8299bf-709a-4880-abf0-7fc39bbc5996`.

## Features

- **Silent background downloading** — never opens a visible browser UI.
- **Publisher-prefixed filenames** saved directly to `~/Downloads` (configurable), e.g. `Thỏ_Tắm_Nắng_pfbid..._1.jpg` or `Nguyen_Anh_29522082137411508.mp4`.
- **Native Facebook extractors in Swift**:
  - **Facebook Stories** (`/stories/...`): base64 story-token decoding, progressive HD/SD MP4s, DASH MPD XML + `ffmpeg` muxing, and story image fallback.
  - **Facebook Posts & Multi-Photo Albums** (`/share/p/`, `/posts/`, `/permalink.php`, `/photo`): authenticated redirect resolution, `comet_sections.content.story` candidate matching, `/photo/?fbid=...&set=...` full-res upgrade, and `nextMedia`/`prevMedia` traversal filtered strictly by `currMedia.container_story.legacy_story_hideable_id`.
  - **Facebook Reels & Videos** (`/share/r/`, `/reel/`, `/share/v/`, `/videos/`, `/watch/`, `fb.watch/`): `yt-dlp` with HTML JSON owner fallback.
- **Instagram, YouTube, TikTok, X/Twitter**: `gallery-dl` first for Instagram `/p/` carousels (all slides), `yt-dlp` -> `gallery-dl` fallback with automatic browser cookie retry for private/auth-gated posts.
- **Native macOS Chrome Cookie Decryption**: reads Chromium `Cookies` SQLite (supporting `meta.version >= 24` 32-byte host-hash stripping), decrypts `v10` AES-128-CBC via `CommonCrypto` and `/usr/bin/security`, plus Netscape `cookies.txt` support.
- **Magic-byte verification**: validates downloaded MP4 (`ftyp`) and images (JPEG, PNG, WEBP, GIF) so HTML login/error pages are never saved.
- **Menu bar quick access**, drag-and-drop URLs, multi-URL paste, live execution logs, and a built-in CLI tool installer (`yt-dlp`, `gallery-dl`, `ffmpeg` to `~/.local/bin`).

## Build & Run

### Option 1: Open, Sign & Archive in Xcode (Recommended for Distribution)

1. Open `/Users/hungng/Repos/MacDownloader/MacDownloader.xcodeproj` in Xcode:
   ```bash
   open /Users/hungng/Repos/MacDownloader/MacDownloader.xcodeproj
   ```
2. Select the **MacDownloader** target → **Signing & Capabilities**:
   - The registered app metadata is preconfigured: display name **La Vitrine: Mac**, Bundle Identifier **`com.hungnguy.lavitrine.mac`**, and primary language **`en-GB`** (adjust the Bundle Identifier or **Team** if needed).
   - Choose your **Team** linked to `com.hungnguy.lavitrine.mac`.
   - **App Sandbox** is enabled (`Resources/MacDownloader.entitlements`) for App Store Connect / TestFlight validation with outbound network, Downloads folder, and user-selected file read/write entitlements.
3. Run (`⌘R`), test (`⌘U`), or choose **Product → Archive** to sign and export `MacDownloader.app`.

### Option 2: Swift Package Manager / CLI Build

```bash
# Run unit tests
swift test

# Run the app directly from SwiftPM
swift run MacDownloader

# Build a standalone macOS .app bundle at build/MacDownloader.app
./scripts/build_app.sh
open build/MacDownloader.app
```

## Permissions for Private Facebook / Instagram Links

1. **Full Disk Access**: In **System Settings → Privacy & Security → Full Disk Access**, enable **MacDownloader** (or your terminal when running `swift run`) so it can read Google Chrome's `Cookies` database.
2. **Keychain Prompt**: Click **Allow** (or **Always Allow**) when macOS asks for **Chrome Safe Storage** access.
3. Alternatively, export cookies to a Netscape `cookies.txt` file and select **Netscape cookies.txt File** in **Settings → Authentication**.
