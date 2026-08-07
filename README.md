# Melobi (Offline Audio Player)

**Resonance** is a modern, high-performance, and entirely offline audio and audiobook player built natively for macOS using Swift and SwiftUI. Designed for power users and library localists, the app avoids cloud-syncing and subscriptions, giving you complete control over your local `.mp3`, `.flac`, `.m4a`, and `.m4b` files through a beautiful, keyboard-navigable interface.

---

## ✨ Core Features

### 🎵 Music & Playlists
- **Blazing Fast Local Library:** Powered by `GRDB` (SQLite), Resonance effortlessly scans local folders, extracts metadata, and categorizes your library with zero-latency searching.
- **Custom Playlist Ordering:** Full manual control over Liked Songs and Playlists. Use drag-and-drop to rearrange your sequence with persistent database ordering.
- **Shuffle Play Everywhere:** Native "Shuffle Play" functionality integrated into every playlist and the Liked Songs library.

### 📖 Advanced Audiobook Support
- **Chapter Navigation:** Native `.m4b` parsing with full chapter lists and instant seeking.
- **Progress Persistence:** Automatically saves your listening position for every book, allowing you to resume exactly where you left off.
- **Dedicated UI:** Custom audiobook views optimized for long-form listening.

### 🎤 Lyrics Engine (Velvet Echo)
- **Real-time Synchronization:** Integrated lyrics engine with support for `.lrc` files and real-time synchronization.
- **Auto-Scrolling:** Smooth, automatic scrolling that keeps the current line centered.
- **Lyric Variants:** Support for multiple lyric versions (e.g., Romanized, Translated) within the same track.

### 🎛️ High-Fidelity Equalizer
- **Dual Audio Engine:** Dynamically switches between `AVPlayer` (for battery-efficient audiobook/off-mode playback) and `AVAudioEngine` (for active hardware DSP processing).
- **6-Band Parametric EQ:** Professional-grade equalizer with a responsive graphic UI, featuring horizontal/vertical grid lines and exact dB labeling.
- **Peak Limiting Protection:** Integrated `AVAudioUnitEffect` peak limiter to prevent audio clipping during heavy bass boosts.
- **Harman Target Curve:** Exclusive built-in 'Harman Curve' preset, alongside 15+ other acoustic configurations.
- **Persistent States:** Slider positions and presets are automatically saved via `UserDefaults` and instantly applied on launch.

### 💎 Luminous Glassmorphic UI
- **Ambient Visuals:** Dynamic ambient gradient "blobs" that respond to the active theme.
- **Glassmorphism:** A premium macOS experience with translucent sidebars, blurred backgrounds, and sleek 
### 🎤 Lyrics Engine (Velvet Echo & LRCLIB Integration)
- **Real-Time Synchronization:** Integrated lyrics engine supporting local `.lrc` files and real-time synchronized playback.
- **Online Lyrics Fetching:** Automatic LRCLIB lookup for tracks missing local lyrics, fetching both time-synced and plain lyrics automatically.
- **1-Click `.lrc` Download & Export:** Save online time-synced `.lrc` files directly to the track folder for offline playback, or export `.lrc` files anywhere via `NSSavePanel`.
- **Lyrics Source Controls & "No Lyrics" Option:** Explicitly select between Local `.lrc`, LRCLIB Synced, LRCLIB Plain, or toggle "No Lyrics" off directly from the header toolbar.
- **Auto-Scrolling & Editing:** Smooth auto-scrolling with manual scroll override, plus a built-in interactive `.lrc` lyrics editor.

### 🖼️ Floating Mini Player
- **Compact Window:** Dedicated floating mini-player window with album artwork, title/artist info, volume slider, and playback controls.

---

## 🛠 Project Architecture

The project follows a clean, modular architecture separated by responsibility:

### 📂 Directory Structure
- **`Sources/App.swift`**: The main entry point and app lifecycle management.
- **`Sources/Database/`**: Contains `AppDatabase.swift` for SQLite migrations and GRDB setup.
- **`Sources/Models/`**: `Entities.swift` defines core data structures like `Track`, `Playlist`, and `Audiobook`.
- **`Sources/Services/`**:
    - `AudioEngine.swift`: Core AVFoundation & AVAudioEngine dual-engine playback system.
    - `LRCLIBClient.swift`: Online lyrics fetching client connecting to LRCLIB.
    - `LibraryScanner.swift`: Background file system monitoring and indexing.
    - `MetadataExtractor.swift`: ID3 tag parser, artwork extractor, and audiobook chapter reader.
    - `LRCParser.swift`: Parsing and formatting logic for synchronized `.lrc` files.
    - `MiniPlayerWindowController.swift`: Manages the floating mini-player window state.
- **`Sources/ViewModels/`**:
    - `LibraryStore.swift`: Central state manager for library, playlists, and audiobooks.
    - `LyricsState.swift`: Real-time lyrics synchronization, variant selection, and local caching.
    - `MiniPlayerSettings.swift`: User settings and toggles for the mini-player window.
    - `ThemeManager.shared`: App visual theme and palette manager.
- **`Sources/Views/`**: All SwiftUI components, including `LyricsPanel.swift`, `MiniPlayerView.swift`, and `DesignTokens.swift`.

---

## 🏗 Technical Stack

- **Language:** Swift 6 (Concurrency-first)
- **UI Framework:** SwiftUI 5+
- **Database:** [GRDB.swift](https://github.com/groue/GRDB.swift) for robust SQLite management.
- **Audio:** `AVFoundation` & `AVAudioEngine` for low-latency playback, native EQ, and FLAC sample-exact timing.
- **Lyrics Provider:** LRCLIB API integration.
- **Design:** Custom-built "Luminous" design system using HSL-based color tokens.

---

## 🚀 Getting Started

1. **Clone & Open:** Clone the repository and open the folder in Xcode 15 or 16.
2. **Build:** Run the `Resonance` target on your Mac (`swift run` or via Xcode).
3. **Import:** Head to the **Library** section to add your local music or audiobook folders.
4. **Enjoy:** Start listening with full offline privacy.

---

*Created as a lightweight, keyboard-accessible alternative for managing offline music and audiobooks on the Mac.*

---

## 📈 Recent Updates

### 🎵 FLAC Audio Engine & Lyrics Enhancements
- **FLAC Sample-Exact Timing:** Resolved audio engine frame rate calculations by aligning `AVAudioFile.fileFormat.sampleRate` with `AVAudioPlayerNode`'s cumulative `sampleTime`. Fixes progress bar jumping and timeline freezing during FLAC playback.
- **Online LRCLIB Integration:** Automated fetching of time-synced and plain lyrics from LRCLIB when no local `.lrc` file is found.
- **1-Click `.lrc` Download & Export:** Download online `.lrc` files straight into the song folder for offline use, or export via native file picker (`NSSavePanel`).
- **"No Lyrics" Selection Support:** Added a clear "No Lyrics" toggle option while keeping top header controls accessible.
- **Floating Mini Player Window:** Added a compact, floating mini-player overlay with playback controls, volume slider, and artwork.
- **Harman Curve Tuning & EQ Refinements:** Dual engine switching between `AVPlayer` and `AVAudioEngine` with 6-band parametric EQ, Harman target curve preset, and peak limiting protection.
