<div align="center">

<img src="docs/icon.png" width="128" alt="Murmur">

# Murmur

**Transcribe audio and video, record calls, run a local AI and cut Shorts — free, right on your Mac.**

No cloud, no subscriptions, no limits. Your recordings never leave your computer.

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)](#requirements)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1–M5-6E5BF5)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/license-MIT-2EA44F)](LICENSE)

[**Download**](../../releases/latest) · [Features](#features) · [Install](#install) · [Build](#build-from-source) · [Русский](README.md)

<img src="docs/screenshots/overview.png" width="900" alt="Recording overview">

</div>

> The interface is currently in Russian. English localization is welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).

## Features

- **Fast local transcription** — faster than real time on Apple Silicon (whisper.cpp + Metal), 100 languages, speaker detection, word-level highlighting during playback, export to TXT / SRT / VTT / Markdown / JSON.
- **Local AI** via [Ollama](https://ollama.com) (set up from inside the app): summary, key points, action items, chapters and YouTube timestamps, chat with your recording with clickable timestamps, translation to 14 languages, ad-read detection (plus SponsorBlock for YouTube).
- **Clips for Shorts / Reels / TikTok** — AI picks the best moments; the virtual camera follows whoever is speaking (lip movement matched to audio), respects the source's own cuts, and ignores hands and backgrounds. Four caption styles including karaoke, smooth push-ins, 1080×1920 export.
- **Call recording** — Zoom, Telegram, WhatsApp, Meet, FaceTime, Discord: system audio (or a single app) and your microphone on separate tracks, so "me" is always labelled correctly. Works with messengers that block screen recording, since only audio is captured.
- **Download from 1000+ sites** with [yt-dlp](https://github.com/yt-dlp/yt-dlp): YouTube, VK, Rutube, TikTok, Instagram, X, SoundCloud… up to 4K, M4A/MP3, subtitles, playlists, "transcribe right away".
- Light & dark themes, 7 accent colours, menu bar extra, keyboard shortcuts, notifications, a searchable library with filters and favourites.

<table>
<tr>
<td><img src="docs/screenshots/clips.png" alt="Clip editor"></td>
<td><img src="docs/screenshots/transcript.png" alt="Transcript"></td>
</tr>
</table>

## Install

1. Download `Murmur-x.y.z.zip` from [**Releases**](../../releases/latest) and unzip it.
2. Move **Murmur.app** to Applications.
3. First launch: **right-click → Open → Open** (the app isn't signed with a paid Apple Developer ID). If macOS still refuses:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Murmur.app
   ```

### Requirements
macOS 15+, Apple Silicon recommended, 8 GB RAM (16 GB for AI features), ~1.5 GB for the speech model and ~5 GB for the optional AI model.

## Build from source

Requires Xcode 16+.

```bash
git clone https://github.com/Idinahuisergey/murmur.git
cd murmur
./build.sh          # fetches whisper.cpp, builds build/Murmur.app
open build/Murmur.app
```

Stack: SwiftUI · whisper.cpp · FluidAudio (pyannote + WeSpeaker) · Ollama (Qwen3) · yt-dlp · Core Audio process taps · AVFoundation · Vision.

## Privacy

Everything stays in `~/Library/Application Support/Murmur`. Network access is limited to downloading models and yt-dlp when you ask for them, downloading the links you paste, and looking up a YouTube video id on SponsorBlock. No analytics, no tracking, no accounts.

## Responsible use

Tell people when you record a call — it's required by law in many places. Only download content you have the right to download.

## License

[MIT](LICENSE). Third-party components keep their own licenses — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
