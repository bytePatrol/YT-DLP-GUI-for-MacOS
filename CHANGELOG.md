# Changelog

All notable changes to YouTube 4K Downloader will be documented in this file.

## [19.0.2] - 2026-12-10

### 🔐 Signed & Notarized Release
- **Signed & notarized:** the app and DMG are signed with a Developer ID (Hardened Runtime, secure timestamps), notarized by Apple, and stapled. Gatekeeper opens them normally, with no `xattr`, "Open Anyway" or right-click workarounds.
- **Requires macOS 12 (Monterey) or later on Apple Silicon.** Release builds use a relocatable CPython 3.13 (python-build-standalone) with Tcl/Tk 9.0, so they no longer require the build Mac's own macOS version.
- **LSMinimumSystemVersion fix:** `Info.plist` now declares `12.0` instead of `10.13`, so macOS 10.13–11 show a clear "requires macOS 12" message instead of failing at launch.
- **Dated DMG name:** release DMGs are named `YouTube_4K_Downloader_v<version>_<YYYY-MM-DD>.dmg` and are signed, notarized and stapled under that final name.
- **Release verification:** `scripts/verify-release.sh` now also gates on the shipped `Info.plist` version, on `LSMinimumSystemVersion` (it must cover every bundled binary's minimum macOS), and on the DMG file name.
- App bundle ID is unchanged.

## [19.0.1] - 2026-06-03 (signed & notarized re-release 2026-12-10)

### 🔐 Signed & Notarized
- The app and DMG are now signed with a Developer ID (Hardened Runtime, secure timestamps) and notarized by Apple with stapled tickets. Gatekeeper opens them without warnings or workarounds; the `xattr` / "Open Anyway" instructions have been removed from the README and the DMG.
- New release tooling: `scripts/release-macos.sh` (build, inside-out signing, notarize + staple app and DMG), `scripts/sign-macos.sh` (no `codesign --deep`), and `scripts/verify-release.sh` (signature, notarization, Gatekeeper incl. quarantined copy, linkage and smoke tests). Release evidence goes to the git-ignored `release/` directory.
- Release builds use a relocatable CPython 3.13 (python-build-standalone) with Tcl/Tk 9.0, lowering the effective minimum to macOS 12 (the previous v19.0.1 DMG required macOS 26). App version and bundle ID are unchanged.
- Build fixes: detect current Homebrew Python layouts and Tcl/Tk 9.x, strip build-machine `LC_RPATH` entries, drop the `DYLD_*` launcher wrapper (ignored under Hardened Runtime; Tcl/Tk are found relative to the executable).


### ⚡ Performance & Compatibility
- **Native Apple Silicon Support**: Detects CPU architecture during build and downloads native `arm64` FFmpeg/FFprobe binaries (or `amd64` for Intel Macs). This prevents Rosetta emulation requirement on Apple Silicon Macs.
- **Source Cleanup**: Removed leftover git conflict markers from the Python main script.

## [19.0.0] - 2026-01-30

### 🎨 Complete UI Redesign

A ground-up redesign following professional interface design principles for a cleaner, more polished experience.

**Visual Design**
- Single cyan accent color (#22d3ee) for focused visual hierarchy
- Borders-only depth strategy (no shadows) for a clean, modern look
- 8px spacing system throughout for consistent rhythm
- Four-level text hierarchy (primary/secondary/tertiary/muted)
- SF Pro Display and SF Mono fonts for professional typography

**Responsive Layout**
- Thumbnail dynamically scales with window size (200px to 480px)
- Title text wraps intelligently based on available space
- Quality cards in organized 3-column grid
- Efficient use of space on both small and large screens

**Streamlined Controls**
- Download button moved inline with quality header (saves vertical space)
- Trim controls moved from Settings to main screen for per-video trimming
- Collapsible trim inputs appear only when needed

### 🔧 Reliability Improvements

**Increased Timeouts**
- Analysis timeout increased from 30s to 90s (helps with slow connections and rate limiting)
- Playlist timeout increased from 60s to 120s (supports larger playlists)
- Better error messages with actionable troubleshooting steps

**Per-Video Trimming**
- Trim checkbox on main screen (no need to go to Settings)
- Start/End time fields appear when trim is enabled
- Settings automatically reset when analyzing a new video
- Supports MM:SS and HH:MM:SS formats

### Removed
- Trim tab removed from Settings (now on main screen)

---

## [18.5.0] - 2026-01-29

### 🍪 Burner Account Cookie Management

Comprehensive cookie management system to protect your personal YouTube account!

**Browser Profile Detection**
- Automatically detects browser profiles for Chrome, Firefox, Edge, and Safari
- Shows profile names and identifies which are likely personal accounts
- Select specific profiles instead of just selecting a browser

**New Cookies Tab in Settings**
- Dedicated "Cookies" tab (first tab for easy access)
- Browser and profile dropdowns with auto-detection
- Visual warnings for "Default" profiles (likely personal accounts)
- Cookie status display with last test time
- "Test Cookies" button to verify authentication
- "Open Browser Profile" button for quick sign-in

**Burner Account Setup Guide**
- In-app step-by-step guide for creating burner accounts
- Separate instructions for Chrome/Edge, Firefox, and Safari
- Tips for using temporary email services
- Warnings about protecting your personal account

**Technical Improvements**
- Profile-specific cookie extraction using yt-dlp's `BROWSER:PROFILE` syntax
- Firefox profile directory detection (handles random prefixes like `ef91sfop.yt-burner`)
- Faster format fallback - switches to alternative format after first failure instead of third
- Improved cookie test that recognizes "signature solving" warnings as success

### Fixed
- Update dialog buttons now display correctly (was using undefined color)
- App icon displays properly (was showing ¥ symbol)
- Various emoji encoding issues throughout the UI

---

## [18.1.x] - January 2026

### 18.1.4 - YouTube 403 Fix
- Fixed YouTube blocking `android_sdkless` client causing 403 errors
- Added yt-dlp nightly build support for latest YouTube fixes
- Improved retry logic with longer delays (10s, 20s, 30s, 45s, 60s)
- Better error messages with actionable solutions

### 18.1.3 - Unified Retry System
- All downloads use unified retry system with 6 attempts
- Progressive delays between retries
- True 4K downloads (fixed issue where 4K was actually upscaled 1080p)
- Better progress feedback during encoding

### 18.1.2 - Playlist Reliability
- Automatic retry for failed playlist videos
- Detailed error reporting (age-restricted, private, region-locked)
- Temp file cleanup before retries

### 18.1.1 - Mix Playlist Handling
- Detects YouTube Mix playlists (auto-generated "Radio" playlists)
- Automatic fallback to single video mode for Mix playlists

### 18.1.0 - Full Playlist Support
- Download entire YouTube playlists with video selection
- Smart URL detection for playlist vs single video
- Playlist selection dialog with Select All/Deselect All
- Quality selection for all videos at once
- Audio-only playlist mode
- Organized output with numbered filenames

---

## [18.0.x] - January 2026

### 18.0.8 - Smart Error Detection
- Intelligently detects why videos can't be downloaded
- Clear instructions for age-restricted, private, and region-locked content

### 18.0.7 - Chapter Downloads
- Download videos split by their chapters
- Chapter selection dialog
- Audio-only chapter extraction

### 18.0.6 - Auto-Update yt-dlp
- Update yt-dlp directly from within the app
- One-click stable or nightly updates
- No admin required

### 18.0.0 - Complete Redesign
- Modern dark mode interface with iOS-inspired design
- Glass morphism design with beautiful translucent effects
- Collapsible activity log
- History browser for past downloads
- SponsorBlock integration
- Subtitle support
- GPU/CPU encoding options

---

For full version history, see the [GitHub releases](https://github.com/bytePatrol/YT-DLP-GUI-for-MacOS/releases).
