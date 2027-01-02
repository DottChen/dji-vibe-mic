<p align="center">
  <a href="https://github.com/lovin-studio/dji-vibe-mic/releases/latest">
    <img src="docs/images/hero.png" width="100%" alt="VibeMic — DJI wireless shortcuts, daily voice journaling, system audio capture, and on-device speaker AI for Mac.">
  </a>
</p>

<h1 align="center">VibeMic</h1>

<p align="center">
  <strong>Turn your DJI Wireless Mic into a programmable Mac shortcut controller, an always-on daily voice journal, and an on-device speaker recognition studio.</strong>
</p>

<p align="center">
  <a href="https://github.com/lovin-studio/dji-vibe-mic/releases/download/v0.3.9/VibeMic-0.3.9-macOS-arm64.dmg"><strong>Download VibeMic v0.3.9 (.dmg)</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/lovin-studio/dji-vibe-mic/releases/download/v0.3.9/VibeMic-0.3.9-macOS-arm64.zip">Download .zip</a>
  &nbsp;·&nbsp;
  <sub>Apple Silicon · macOS 26+ · Signed &amp; Notarized by Apple</sub>
</p>

<!-- badges:start -->
<p align="center">
  <a href="https://github.com/lovin-studio/dji-vibe-mic/releases/tag/v0.3.9"><img src="https://img.shields.io/badge/release-v0.3.9-2e86f5" alt="Release v0.3.9"></a>
  <a href="https://github.com/lovin-studio/dji-vibe-mic/stargazers"><img src="https://img.shields.io/github/stars/lovin-studio/dji-vibe-mic?style=flat&color=26282b" alt="GitHub stars"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-26282b" alt="macOS 26+ Apple Silicon">
  <img src="https://img.shields.io/badge/Apple-Signed%20%26%20Notarized-2da44e" alt="Signed and Notarized by Apple">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-26282b" alt="MIT license"></a>
</p>
<!-- badges:end -->

<p align="center">
  <strong>English</strong> &nbsp;|&nbsp;
  <a href="README.zh-CN.md">简体中文</a> &nbsp;|&nbsp;
  <a href="https://github.com/lovin-studio/dji-vibe-mic/releases">Releases</a> &nbsp;|&nbsp;
  <a href="TESTING.md">Testing</a> &nbsp;|&nbsp;
  <a href="NOTICE.md">Credits &amp; Licenses</a>
</p>

---

## Why VibeMic

Most wireless microphone apps stop at battery icons or basic push-to-talk. **VibeMic** turns the DJI wireless mic already clipped to your collar into a complete native macOS voice workflow — built in Swift, AppKit, Metal, CoreAudio, and CoreML with zero cloud lock-in:

- **Hardware Button Shortcuts** — Map the transmitter's Link and Power buttons to any macOS shortcut, including Left/Right sided modifiers, double-tap modifiers, and system-reserved combos like `⌃Space`, `⌘Space`, `⌥Space`, and `fn+Space`.
- **Always-On Daily Voice Journal** — Automatically records human speech from your DJI mic (and optionally remote voices from meetings/videos over system audio), trims silence and music with Apple's neural `SoundAnalysis` classifier, and builds a searchable daily timeline + Markdown report.
- **Loudspeaker Echo Cancellation & Music Exclusion** — Real-time PBFDAF adaptive echo cancellation (~42 dB ERLE) plus automatic music-app exclusion (Spotify, Apple Music, QQ Music, NetEase Cloud Music) lets you talk freely with music or calls on speakers without recording song lyrics or echoes.
- **On-Device CoreML Speaker AI & Continuous Voiceprint Calibration** — Runs Pyannote Segmentation 3.0 + WeSpeaker ResNet34-LM locally on Apple Neural Engine (~140 segments/sec) to separate speakers, recognize named voices automatically, and continuously calibrate from your confirmations and corrections.
- **Bring Your Own ASR & AI Summary Engine** — Transcribe offline with macOS 26 `SpeechAnalyzer` or cloud APIs (Gemini, OpenAI, Doubao), and generate daily Markdown summaries using your local CLIs (`claude`, `codex`, `agy`) or direct API keys stored in macOS Keychain.

---

## Feature Tour

### 1. Hardware Shortcuts & Real-Time 3D Control Stage

Map the physical buttons on your DJI transmitter to dictate, send messages, undo, or trigger any launcher or dictation app — complete with an interactive Metal 3D preview for all 6 supported DJI models.

<p align="center">
  <img src="docs/images/shortcuts.png" width="840" alt="VibeMic Shortcuts tab showing the interactive Metal 3D DJI Mic 3 transmitter, Link and Power button mappings, and live TX/RX battery telemetry.">
</p>

| Transmitter Gesture | Default Shortcut | Hardware Behavior |
| --- | --- | --- |
| **Tap Link** | `fn` | Fires immediately on release over USB HID without waiting for a double-tap. |
| **Tap Power** *(Mic 3)* | `↩` (Return) | Captures power-button state transitions over DJI's USB control channel and restores recording state automatically. |
| **Double-tap Power** *(Mic 3)* | `⌘Z` | Captures noise-cancellation toggle transitions and restores the previous state cleanly. |

**Full macOS Shortcut Recorder:**
- **Physical Left/Right Modifier Distinction** — Records exact `L⌃`/`R⌃`, `L⌥`/`R⌥`, `L⇧`/`R⇧`, `L⌘`/`R⌘`, and `fn` keycodes with hardware `NX_DEVICE` side bits.
- **Double-Tap Modifiers & F-Keys** — Supports double-tapping standalone `Control`, `Option`, `Shift`, `Command`, `Fn`, or `F1–F20` (e.g., `L⌃ L⌃`, `R⌥ R⌥`, `fn fn`).
- **System & Global Hotkey Capture** — Uses a head-insert `CGEventTap` while recording so macOS WindowServer hotkeys (`⌃Space` Input Source, `⌘Space` Spotlight, `⌥Space` Raycast/Alfred/dictation, `fn+Space`, `⇧Space`) capture cleanly without triggering system actions.
- **Focus & Safety Guards** — Never sends Return into password fields (`AXSecureTextField`) or while you are actively typing/clicking; individual switches let you disable any gesture to keep its native mic behavior.

#### Supported DJI Wireless Mic Models

| Model | USB Auto-Detect & 3D Preview | USB Audio & Daily Journal | Link Button Shortcut | Power Shortcuts & TX/RX Telemetry | Internal Recording Auto-Import |
| --- | :---: | :---: | :---: | :---: | :---: |
| **DJI Mic 3** | ✅ | ✅ | ✅ | ✅ | ✅ |
| **DJI Mic Mini** | ✅ | ✅ | ✅ | — | — |
| **DJI Mic Mini 2** | ✅ | ✅ | ✅ | — | — |
| **DJI Mic Mini 2S** | ✅ | ✅ | ✅ | — | — |
| **DJI Mic 2** | ✅ | ✅ | ✅ | — | ✅ |
| **DJI Mic** | ✅ | ✅ | ✅ | — | ✅ |

> [!IMPORTANT]
> **DJI Mic 3 Power Gestures:** Pause listening before recording audio directly onto the transmitter's internal storage that you want to keep. Power gestures are inferred from recording/noise-cancellation state transitions, and DJI Mic 3 must be in **Mono or Stereo** mode (Quad-channel mode is detected and flagged in Diagnostics).

---

### 2. Daily Voice Journal, Timeline Playback & Transmitter Auto-Import

VibeMic listens silently in the background whenever your DJI transmitter is connected, capturing **only human speech** without changing your macOS default input device.

<p align="center">
  <img src="docs/images/daily-journal.png" width="840" alt="VibeMic Daily Journal tab with date switcher, multi-source timeline, speaker avatars, live waveform meters, and one-click Markdown actions.">
</p>

- **Neural Human-Speech Gating** — Combines Apple's native `SoundAnalysis` classifier with a tuned 120–5200 Hz speech gate and pre/post-roll buffers so background music, singing lyrics, keyboard clicks, and fan noise are ignored while opening and closing syllables stay intact.
- **Date Switcher & Searchable Timeline** — Switch across any recorded day (`< YYYY-MM-DD · Today ▾ >`); the timeline, daily KPIs, merged audio, Markdown report, and AI summary all stay in sync.
- **Inline Audio Playback & Scrubber** — Click play on any timeline entry to hear that exact segment directly from `<YYYY-MM-DD>-merged.m4a` with a live progress bar and scrubbable expanded waveform slider.
- **Automatic DJI Transmitter Internal Import** — Plug your DJI transmitter or charging case in via USB-C: VibeMic auto-detects the mounted volume, prefers enhanced `_enh.wav` files over `_orig.wav`, ignores `< 2s` accidental button clicks, deduplicates spans already captured live, transcribes new outdoor memos, and merges them in exact chronological order.
- **Zero-Clutter Daily Archive** — Every day produces one compact merged `.m4a` audio file and one clean, speaker-attributed Markdown journal (`YYYY-MM-DD.md`).

---

### 3. System Audio Speech Capture & Real-Time Loudspeaker Echo Cancellation

Capture both sides of Zoom, Meet, Teams, Discord, FaceTime, or podcasts — whether you wear headphones or play audio through Mac loudspeakers.

<p align="center">
  <img src="docs/images/speaker-timeline.png" width="760" alt="Expanded multi-speaker meeting turn in VibeMic showing color-coded speaker pills (Alex, Dott), timestamps, and click-to-calibrate badges.">
</p>

- **CoreAudio Process Tap (No Virtual Driver, No Screen Recording)** — Uses macOS's native System Audio Recording Only permission to capture system speech directly alongside your wireless mic.
- **Automatic Music App Exclusion** — Automatically excludes QQ Music, Spotify, Apple Music, NetEase Cloud Music, and other music players from system audio capture so songs and vocals never pollute your timeline.
- **Real-Time PBFDAF Acoustic Echo Canceller** — Runs a Partitioned Block Frequency-Domain Adaptive Filter (42+ dB ERLE, dual-clock PLL, Hann overlap-add post-filter) using a full-mix loudspeaker reference tap so loudspeaker playback is subtracted from your lapel mic in real time while preserving your voice during double-talk.
- **Two-Layer Echo Deduplication** — A secondary transcript-level echo filter catches any residual loudspeaker bleed across overlapping `Live` and `Sys` segments, automatically pruning duplicate lines in both chronological directions.

---

### 4. On-Device CoreML Speaker Diarization & Continuous Voiceprint Calibration

Identify *who* said *what* across meetings and days — running 100% locally on Apple Silicon with zero cloud diarization bills and zero voiceprints leaving your Mac.

<p align="center">
  <img src="docs/images/transcription-voiceprints.png" width="840" alt="VibeMic Transcription & Summary tab showing Gemini 3.5 Transcribe, Speaker Voiceprints with sample and calibration counts, and Local Claude CLI summary engine.">
</p>

- **Pyannote 3.0 + WeSpeaker ResNet34-LM on Apple Neural Engine** — Lightweight (~13 MB total) CoreML models download automatically on first use and run concurrently (`async let`) with cloud/local ASR so speaker labels and embeddings land on the very first write with zero added latency.
- **Active-Speech Tiled Embeddings (v2)** — Strips silence via adaptive energy VAD, RMS-normalizes loudness (`-22 dBFS`), and crossfade-tiles active speech across the 10-second WeSpeaker window to eliminate utterance-level CMVN distortion across short (1.5s) and long (10s+) clips.
- **Named Voiceprints & Fast 4-Worker ANE Backfill** — Record a 5-second voice sample in Settings or click any speaker pill on the timeline to name & save their voice. Historical backfill runs across 4 concurrent ANE workers (~140 segments/sec) and caches compact Base64 Float32 vectors in `<dayKey>/.voiceprints.json` so subsequent re-matching takes `< 10 ms`.
- **Continuous Human-in-the-Loop Calibration** — Every click on a timeline speaker pill makes recognition smarter:
  - **Multi-Prototype Learning** — Stores up to **12 diverse exemplars** per person (handling collar mic vs. remote audio, different rooms, and bilingual speech) instead of blurring everything into one fragile mean.
  - **Negative Feedback & Hard Negatives** — Switching a mislabeled speaker (`Dott → Alex`) or clicking **Not Dott** records a hard negative, undoes any bad prototype from that exact `segmentID`, adaptively tightens the rejected speaker's threshold, and automatically fixes other auto-labeled clips of that same voice across history.
  - **Manual Locks** — Any speaker you explicitly confirm or rename on a clip is locked (`manualSpeakers`) so future auto-recalibration never overrides your edits.

---

### 5. Multi-Engine Transcription & AI Daily Summaries

Choose complete offline privacy, ultra-fast streaming cloud ASR, or your existing local AI coding CLIs — with live API key verification and macOS Keychain storage.

#### Transcription Engines

| Engine | Models Supported | Speaker Attribution | API Key |
| --- | --- | --- | --- |
| **Apple On-Device** | `SpeechAnalyzer` (macOS 26 native offline) | Local CoreML ANE | None (100% offline) |
| **Doubao ASR (Volcengine)** | `Seed-ASR 2.0/2.5 Streaming`, `Flash ASR 1.0 (HTTP)`, `Streaming ASR 1.0` | Local CoreML ANE (parallel) | Keychain (`X-Api-Key` or `AppID:Token`) |
| **Google Gemini API** | `gemini-3.5-transcribe`, `gemini-3.8-flash`, `gemini-4-hydrogen` | Cloud + CoreML Voiceprints | Keychain (`AIza…`) |
| **OpenAI API** | `gpt-transcribe`, `gpt-4o-transcribe-diarize` | Cloud Diarize + CoreML Voiceprints | Keychain (`sk-…`) |

#### Daily Summary Engines

| Mode | Engines | Models & Reasoning Effort |
| --- | --- | --- |
| **Local CLIs** *(no extra API key)* | **Claude CLI**, **Codex CLI**, **agy CLI** | `Claude Sonnet/Opus 5.6`, `Fable 5.2`, `Haiku 5.5` · `GPT-6.3 Astra / 6.2 Sol / 6.1 Terra / 6 Luna` · `Gemini 4 Hydrogen / Neon / Carbon / Helium` |
| **Cloud APIs** | **Anthropic**, **OpenAI**, **Google Gemini** | Direct REST API with decoupled Reasoning Effort (`Low` / `Medium` / `High` / `XHigh`) |
| **Transcript Only** | `None` | Skips LLM summarization and keeps raw speaker-attributed Markdown journals |

---

### 6. Live Hardware Telemetry, USB Diagnostics & Auto-Updates

<p align="center">
  <img src="docs/images/device-audio.png" width="840" alt="VibeMic Device & Audio tab showing the 6-model visual selector, live TX1 and RX battery/storage cards, and 4-row USB Interface Diagnostics.">
</p>

- **Real-Time TX/RX Telemetry** — Live 6-step battery gauges (with charging indicator), active noise-reduction mode, internal TX storage bar, and USB Product ID monitoring right in the sidebar footer, menu bar, and Device pane.
- **4-Row USB Interface Diagnostics** — Independently verifies **USB Audio**, **HID Buttons**, **DJI Control Channel**, and **Channel Mode** (`Mono/Stereo` vs. unsupported `Quad`), with clear troubleshooting guidance if a hub or cable drops an interface.
- **Smart Auto Mic Switch** — Optionally switches macOS default audio input to your DJI receiver when plugged in and restores your previous mic on disconnect (while respecting manual switches made in between).
- **Bilingual UI & One-Click Updates** — Instant **English / 中文** switching across window and menu bar, plus a built-in GitHub Release updater.

---

## Architecture & Audio Pipeline

```mermaid
flowchart LR
    subgraph Inputs["Audio & Hardware Inputs"]
        HID["DJI USB HID & Control<br/>(libusb + IOKit)"]
        MIC["DJI Wireless Mic<br/>(Live 16 kHz Capture)"]
        SYS["System Audio Tap<br/>(CoreAudio · Excludes Music Apps)"]
        TX["DJI TX USB-C Storage<br/>(_enh.wav Auto-Import)"]
    end

    subgraph DSP["Real-Time Signal Processing"]
        AEC["PBFDAF Acoustic Echo Canceller<br/>(42 dB ERLE + Double-Talk Guard)"]
        VAD["Apple SoundAnalysis Neural Gate<br/>(Speech vs. Music / Singing / Noise)"]
    end

    subgraph Intelligence["Parallel On-Device + Cloud Pipeline"]
        ASR["Transcription<br/>(SpeechAnalyzer / Doubao / Gemini / OpenAI)"]
        DIAR["CoreML ANE Speaker AI<br/>(Pyannote 3.0 + Tiled WeSpeaker v2)"]
        CAL["Continuous Calibration Store<br/>(12 Prototypes + Hard Negatives)"]
    end

    subgraph Outputs["Local Archive & Actions"]
        KEYS["macOS Shortcuts<br/>(CGEvent + L/R Side Bits)"]
        ARCHIVE["Daily Timeline · Merged M4A<br/>& Structured Markdown"]
        SUM["AI Daily Summary<br/>(Local CLIs or Cloud APIs)"]
    end

    HID --> KEYS
    SYS --> AEC
    MIC --> AEC --> VAD
    SYS --> VAD
    TX --> VAD
    VAD --> ASR
    VAD --> DIAR
    DIAR <--> CAL
    ASR --> ARCHIVE
    DIAR --> ARCHIVE
    ARCHIVE --> SUM
```

---

## Installation & Quick Start

### Option A: Download Signed & Notarized App (Recommended)

1. Download [**VibeMic-0.3.9-macOS-arm64.dmg**](https://github.com/lovin-studio/dji-vibe-mic/releases/download/v0.3.9/VibeMic-0.3.9-macOS-arm64.dmg) *(Apple Silicon, macOS 26.0+, Developer ID signed & Apple notarized)*.
2. Open the `.dmg` and drag **VibeMic.app** into `/Applications`.
3. Launch **VibeMic** from Applications (it lives quietly in your menu bar and opens the control studio on first launch).

### Option B: Install via Your Coding Agent

```text
Install VibeMic from https://github.com/lovin-studio/dji-vibe-mic on my Mac (latest notarized release or local build). Leave listening paused and keep my existing microphone settings.
```

### macOS Permissions Explained

VibeMic only requests permissions for features you actually turn on:

| Permission | Required For | Optional? |
| --- | --- | --- |
| **Accessibility** | Checking active focus and posting mapped keyboard shortcuts | Required for shortcuts |
| **Input Monitoring** | Reading DJI Link button USB HID events & capturing system hotkeys (`⌃Space`, `⌘Space`) during shortcut recording | Required for shortcuts |
| **Microphone** | Capturing speech from your DJI wireless mic for Daily Journal & 5s voiceprint enrollment | Optional (Daily Journal only) |
| **System Audio Recording** | Capturing remote meeting/video speech & feeding the loudspeaker AEC reference *(no Screen Recording required)* | Optional (System Audio only) |

### DJI Mic 3 Receiver Checklist (for Power Gestures)

If you only use the **Link** button, disable both Power mappings and no receiver changes are needed. To use **Tap Power** and **Double-tap Power** on DJI Mic 3:
1. Connect the DJI Mic 3 receiver (`2ca3:4015`) over USB in **Mono or Stereo** mode (not Quad-channel).
2. Enable both button controls on the receiver and disable **Loop Recording**, **Auto Record on Power-On**, and **Low-Battery Auto Record**.
3. Ensure the transmitter has free internal storage, then click **Start Listening** in VibeMic.

---

## Local Storage & Privacy

VibeMic is **local-first by design** — no account, no analytics, no telemetry:

```text
~/Documents/VibeMic/
├── .imported-internal.json          # Deduplication registry for imported DJI TX clips
└── 2027-01-02/
    ├── 2027-01-02.md                # Daily Markdown journal (summary + speaker-attributed timeline)
    ├── 2027-01-02-merged.m4a        # Chronologically merged speech-only AAC audio
    ├── .daily-state.json            # Lightweight segment metadata & manual speaker locks (~20 KB)
    └── .voiceprints.json            # Compact v2 Base64 WeSpeaker cache for <10 ms re-matching

~/Library/Application Support/VibeMic/
├── voiceprints.json                 # Local named speaker prototypes & calibration feedback
└── Models/SpeakerDiarization/       # On-device CoreML Pyannote 3.0 & WeSpeaker v2 weights (~13 MB)
```

- All cloud API keys are stored exclusively in **macOS Keychain** (`io.github.dji-vibe-mic.mic3.daily`).
- Speaker diarization and voiceprint matching run **100% on-device** on Apple Neural Engine; voiceprints are never transmitted to any server.
- Audio is only sent to a cloud ASR provider if you explicitly choose Doubao, Gemini, or OpenAI; choosing **Apple On-Device (`SpeechAnalyzer`)** + a local CLI or `Transcript Only` keeps the entire pipeline offline.

---

## Build, Preview & Test from Source

Requires macOS 26+, Xcode Command Line Tools (Swift 6.2+ and C++17). The build scripts verify and compile the bundled `libusb-1.0.30` source completely offline.

```sh
git clone https://github.com/lovin-studio/dji-vibe-mic.git
cd dji-vibe-mic

# 1. Run core C++/Swift unit tests (USB discovery, bindings, pulse timing)
./test.sh

# 2. Build .build/VibeMic.app (bundles libusb + Metal 3D models)
./build.sh

# 3. Run full app self-test suite (shortcuts, AEC, VAD, voiceprint calibration, parsers)
".build/VibeMic.app/Contents/MacOS/VibeMic" --self-test

# 4. Run real Apple Silicon CoreML ANE diarization & voiceprint accuracy tests
".build/VibeMic.app/Contents/MacOS/VibeMic" --test-local-diarizer

# 5. Run end-to-end audio pipeline test (SoundAnalysis, M4A merge, SpeechAnalyzer, Markdown)
".build/VibeMic.app/Contents/MacOS/VibeMic" --test-daily-pipeline

# 6. Launch full UI in offline preview mode (no hardware or permissions needed)
open ".build/VibeMic.app" --args --preview
```

> [!TIP]
> You can explore every tab, rotate all 6 DJI 3D models, click **Demo**, inspect the multi-speaker timeline, and test the interface without plugging in a microphone using `--preview`.

---

## Credits & License

VibeMic is an independent community project by [Lovin](https://github.com/lovin-studio) with no affiliation with DJI. Released under the [MIT License](LICENSE).

Built upon the shoulders of outstanding open-source work (see [NOTICE.md](NOTICE.md) for full license texts):

- [**Misakago/dji-vibe-mic**](https://github.com/Misakago/dji-vibe-mic) *(MIT)* — Original DJI USB HID input, keyboard safety guards, shortcut recorder concepts, and 6-model Cycles/Metal 3D hardware assets.
- [**SanMurakami/mic3-bridge**](https://github.com/SanMurakami/mic3-bridge) *(MIT)* — DJI Mic 3 USB control channel and telemetry parsers.
- [**pyannote/segmentation-3.0**](https://huggingface.co/pyannote/segmentation-3.0) *(MIT)*, [**WeSpeaker**](https://github.com/wenet-e2e/wespeaker) *(CC-BY-4.0)*, and [**FluidInference/speaker-diarization-coreml**](https://huggingface.co/FluidInference/speaker-diarization-coreml) *(CC-BY-4.0)* — On-device neural speaker diarization and voiceprint CoreML models.
- [**Tabler Icons**](https://github.com/tabler/tabler-icons) *(MIT)* — Crisp vector iconography ported natively to SwiftUI paths.
- [**libusb**](https://github.com/libusb/libusb) *(LGPL 2.1+)* — Dynamically linked USB transport library.

<p align="center">
  <sub>DJI names, models, and hardware trademarks belong to their respective owners. Independent open-source project · <a href="LICENSE">MIT License</a></sub>
</p>
