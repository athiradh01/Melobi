# macOS Native Lyric-Syncing App: Master Implementation Plan

This document outlines every step required to build, integrate, and package the native macOS lyric-syncing app. It accounts for the SwiftUI interface, AVFoundation audio, YouTube `yt-dlp` integration, WhisperKit AI alignment, custom AI4Bharat integration, and the pre-existing VAD module.

---

## Phase 1: Project Setup & Core Architecture (Week 1)
**Goal:** Establish the Xcode project, handle entitlements, and build the data models.

1. **Initialize Xcode Project:**
   - Create a new macOS App project using **SwiftUI** and **Swift**.
   - **Crucial Entitlements:** Since this app downloads binaries (`yt-dlp`), accesses YouTube, and is distributed via `.dmg` (not App Store), **turn OFF the App Sandbox** in the target's "Signing & Capabilities" tab. If you keep Sandbox on, running `Process()` on downloaded binaries will be blocked by macOS security.
   - Enable "Outgoing Connections (Client)" if you keep Sandbox partially enabled.

2. **Define Data Models:**
   - Create `LyricLine.swift` (Struct containing `id`, `text`, `timestamp` (TimeInterval), and `isSynced` flag).
   - Create `AppState.swift` (ObservableObject/Macro) to manage global state (current audio URL, current lyrics array, Whisper download progress).

3. **Build the LRC Parser:**
   - Write a `Regex` function to read a string, identify `[mm:ss.xx]` tags, and convert them into an array of `LyricLine` objects.
   - Write the reverse function: exporting a `[LyricLine]` array back into a formatted `.lrc` string.

---

## Phase 2: User Interface (Split-Pane Editor) (Week 2)
**Goal:** Build the visual shell of the application.

1. **Left Pane (The Text Engine):**
   - Implement a raw `TextEditor` for pasting unformatted lyrics.
   - Implement a dynamic `List` or `ScrollView` that replaces the TextEditor once lyrics are synced. Each row should display the timestamp and text.
   - Add "Double-Click to Nudge" functionality using `.onTapGesture(count: 2)`.

2. **Right Pane (The Audio & Control Engine):**
   - Add the **"Realign Lyrics / Import Music"** button.
   - Build the Audio Player UI: Play/Pause buttons, a progress scrubber (using a `Slider` bound to the audio current time).
   - Add the **Lead-in Offset Slider** (Range: 0ms to -600ms, Default: -300ms).

---

## Phase 3: The YouTube Download Engine (Week 3)
**Goal:** Implement the seamless `yt-dlp` integration for audio fetching.

1. **Binary Downloader Manager:**
   - Implement `YouTubeDownloader.swift` (from previous discussions).
   - Write logic to check if `Application Support/yt-dlp_macos` exists on app launch; if not, download it silently via `URLSession`.
   - Ensure `FileManager` applies `.posixPermissions: 0o755` to make it executable.

2. **The Extraction Pipeline:**
   - Hook up the YouTube URL text field in the UI.
   - Execute `Process()` with `-f "bestaudio[ext=m4a]"`.
   - Route the downloaded `.m4a` file URL to the AVFoundation player.

---

## Phase 4: Audio Engine & VAD Hookup (Week 4)
**Goal:** Play the audio and prepare the chunks for AI processing.

1. **AVFoundation Wrapper:**
   - Create `AudioPlayerManager.swift` using `AVPlayer` or `AVAudioEngine`.
   - Implement a high-frequency timer (e.g., `CADisplayLink` or a 0.05s `Timer`) to publish the `currentTime` to the UI so the synced lyrics highlight precisely as the song plays.

2. **Hook in Your VAD Module:**
   - Pass the local audio URL (local file or downloaded YT file) into your pre-existing VAD module.
   - Generate the array of "speech-only" timestamp chunks (e.g., `[(start: 0.5, end: 12.0), (start: 35.0, end: 50.0)]`).

---

## Phase 5: WhisperKit & Forced Alignment (Weeks 5-6)
**Goal:** Generate timestamps for Romanized/Multilingual lyrics.

1. **Model Download Manager:**
   - Build a UI progress bar for downloading the Whisper `large-v3-turbo` `.mlpackage`.
   - Save the model locally so it only downloads once.

2. **WhisperKit Integration:**
   - Import `argmaxinc/WhisperKit` via Swift Package Manager.
   - **Crucial Inference Settings:** Hardcode `condition_on_previous_text = false` and `no_speech_threshold = 0.8`.
   - **Prompt Injection:** Concatenate the raw lyrics into a single string and pass it to Whisper's `prompt` parameter.

3. **Alignment Logic:**
   - Feed only the VAD-approved audio segments into WhisperKit.
   - Extract the word-level or segment-level timestamps from WhisperKit's output.
   - Map those output timestamps back to your `LyricLine` data model.

---

## Phase 6: The Re-alignment & Nudge Math (Week 7)
**Goal:** Make the lyrics feel natural using offsets and manual controls.

1. **Global Offset Logic:**
   - Write a function that takes the raw AI timestamps and subtracts the slider's value (e.g., -300ms).
   - Ensure timestamps do not drop below `00:00.00`.
   - Tie this function to the SwiftUI Slider so the UI updates the timestamps in real-time as the user drags the slider.

2. **Individual Nudging & Snapping:**
   - Allow users to manually type a new timestamp for a specific line.
   - Add a hotkey (e.g., Spacebar or Return) while the audio is playing to instantly snap the currently selected lyric line to the `AudioPlayer.currentTime`.

---

## Phase 7: AI4Bharat Native Indic Integration (Advanced - Weeks 8-10)
**Goal:** Support pure Malayalam/Tamil/Hindi scripts.

1. **Python Conversion Environment:**
   - Outside of Xcode, setup a Python environment.
   - Download the AI4Bharat IndicConformer PyTorch weights.
   - Use Apple's `coremltools` to convert the model to an `.mlpackage`. (This will require writing custom wrapper scripts to handle the Conformer architecture).

2. **Swift Integration:**
   - Drag the `.mlpackage` into Xcode.
   - Write a custom Swift class to handle tokenization (converting Malayalam text to tokens the model understands) and passing the audio buffer into the CoreML model.
   - Route native text through this pipeline instead of WhisperKit.

---

## Phase 8: Packaging & DMG Distribution (Week 11)
**Goal:** Ready the app for users.

1. **Code Signing:**
   - Sign the app with your Apple Developer ID.
   - You must "Notarize" the app with Apple. Even outside the App Store, macOS Gatekeeper will block the app if it is not notarized.

2. **DMG Creation:**
   - Use a tool like `create-dmg` or DropDMG to build a professional drag-and-drop installer for your users.
   - Test on a fresh Mac to ensure the `yt-dlp` automatic download and AI model fetching works perfectly on a machine that has never run the code before.
