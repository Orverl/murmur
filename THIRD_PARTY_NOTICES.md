# Third-party notices

Murmur's own code is MIT-licensed (see [LICENSE](LICENSE)). It builds on the projects below, each under its own license.

## Bundled with the app

| Component | License | Link |
|---|---|---|
| whisper.cpp / ggml | MIT | https://github.com/ggml-org/whisper.cpp |
| FluidAudio | Apache License 2.0 | https://github.com/FluidInference/FluidAudio |

FluidAudio pulls in its own dependencies through Swift Package Manager; their licenses are listed in that repository.

## Downloaded at runtime (only when the user asks)

| Component | License | Link |
|---|---|---|
| Whisper speech models (ggml format) | MIT (OpenAI) | https://huggingface.co/ggerganov/whisper.cpp |
| Speaker diarization models (pyannote segmentation, WeSpeaker embeddings, CoreML conversions by FluidInference) | See model cards | https://huggingface.co/FluidInference |
| yt-dlp | The Unlicense | https://github.com/yt-dlp/yt-dlp |
| Qwen3 language models (via Ollama) | Apache License 2.0 | https://ollama.com/library/qwen3 |

## Used externally, not bundled

| Component | License | Link |
|---|---|---|
| Ollama | MIT | https://github.com/ollama/ollama |
| ffmpeg (optional, if installed) | LGPL / GPL | https://ffmpeg.org |
| SponsorBlock API | Data: CC BY-NC-SA 4.0 | https://sponsor.ajay.app |

If you redistribute Murmur, keep this file and the licenses of the components above.
