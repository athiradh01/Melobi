# macOS Native Lyric-Syncing & Streaming App: Project Blueprint (v9 - Complete Ecosystem)

## 1. Project Overview
A native macOS application designed to act as a complete lyric-syncing studio and personal music streaming client. It features a built-in "YouTube Music" style search engine powered by open-source APIs, allowing users to search, stream audio-only, save tracks to a persistent library, and use state-of-the-art AI to automatically align custom lyrics to millisecond-accurate timestamps.

*Note: Distributed via `.dmg`. Uses unofficial APIs to provide a seamless, ad-free streaming and downloading experience.*

## 2. Core Tech Stack
* **UI & Data Persistence:** SwiftUI, `UserDefaults` / `Codable`
* **Network & Search:** `URLSession`, Invidious API
* **Audio & Extraction:** `AVPlayer`, `yt-dlp` (macOS standalone binary)
* **AI & Machine Learning:** WhisperKit (`large-v3-turbo`) via CoreML/MLX

---

## 3. Core Features & Architecture

### A. The "Live Search & Stream" Engine
* **The Search API:** Uses public **Invidious API** instances to fetch YouTube search results (Title, Thumbnail, Duration, VideoID) seamlessly.
* **The Stream Extractor:** Uses `yt-dlp` in "extract mode" (`-g`) to bypass downloads and pull the raw `.m4a` Google Video stream URL.
* **Audio-Only Playback:** The raw stream URL is passed to a native `AVPlayer`, providing instant audio playback without rendering a video player.

### B. Persistent Music Library
* **Library Manager:** A Swift `ObservableObject` backed by `UserDefaults` that stores `InvidiousSearchResult` objects.
* **Functionality:** Users can "Like" a song from the search results, saving its metadata locally. The app features a dedicated "Liked Songs" view that persists across app restarts.

### C. AI Forced Alignment (WhisperKit)
* **Model:** Whisper `large-v3-turbo` for complex code-switching and Romanized Indic languages.
* **The Workflow:** If a user chooses to sync a streaming track, `yt-dlp` switches to "download mode" (`-o`) to quickly fetch a temporary local `.m4a` file. Whisper processes this local file against the user's text prompt.
* **Strict Inference:** `condition_on_previous_text = false` to prevent hallucinations during instrumental gaps.

### D. UI/UX: The Editor & Search Interface
* **Left Pane (Text Engine):** Lyrics input area that transitions into an interactive `[mm:ss.xx]` timestamp list.
* **Right Pane (Library & Search):** Search bar with a beautiful grid/list of thumbnails. Each result has dedicated interactive buttons: **Like**, **Download (for Syncing)**, and **Play (Stream)**.
* **Pre-roll Offset:** -300ms applied automatically to generated timestamps. Includes a global adjustment slider.

---

## 4. Implementation Plan (Phased Approach)

### Phase 1: Foundation, UI & Data Persistence
* Setup SwiftUI Split View layout.
* Implement `LibraryManager.swift` using `UserDefaults` to save and load liked songs.
* Build the "Liked Songs" SwiftUI view.

### Phase 2: The Search API & Extractor Engine
* **Search:** Implement `InvidiousAPIClient.swift` to fetch and decode JSON from the web.
* **UI Integration:** Build the `SearchMusicView` with working Like, Download, and Play buttons.
* **Extractor:** Implement `YouTubeDownloader.swift` to execute `Process()` for `yt-dlp` stream extraction and downloading.

### Phase 3: Audio Playback Integration
* Hook the extracted stream URLs into an `AVPlayer` instance.
* Build the transport controls (Play/Pause, Scrubber) in the UI.

### Phase 4: Integration of WhisperKit 
* Build the UI for the initial AI model download.
* Integrate `WhisperKit` via SPM.
* Feed the downloaded temporary audio and lyrics into the model to extract timestamps.

### Phase 5: Re-alignment & Polish
* Implement the -300ms global offset slider.
* Add manual nudging tools (double-click to edit, hotkey to snap to current time).
* Write the Regex and string formatting logic to export perfect `.lrc` files.
