# Murmur для Windows

Windows-версия приложения: локальная расшифровка аудио и видео, запись созвонов,
спикеры, библиотека, ИИ-разбор через Ollama, скачивание по ссылкам и вертикальные
клипы с субтитрами.

## Стек

- Rust + Tauri 2
- React + TypeScript
- MediaPipe Face Detector для авто-кадрирования клипов
- whisper.cpp (`whisper-rs`) для распознавания речи
- sherpa-onnx (pyannote + CAM++) для диаризации
- WASAPI loopback для записи системного звука
- ffmpeg для декодирования, монтажа и рендера клипов
- Ollama для локального ИИ

## Сборка

Нужны Node.js 22+, Rust stable и MSVC Build Tools.

```powershell
cd windows
npm ci
npm run tauri build -- --config src-tauri/tauri.windows.conf.json
```

Установщик появится в `src-tauri/target/release/bundle/nsis/`.

Перед сборкой положите `ffmpeg.exe`, `ffprobe.exe`, а также DLL и import-библиотеки
sherpa-onnx (`sherpa-onnx-c-api.dll`, `onnxruntime.dll` и `.lib`-файлы) в `src-tauri/bin/`.
В CI это делает workflow `.github/workflows/windows.yml`: скачивает официальную
сборку ffmpeg с gyan.dev и shared-сборку sherpa-onnx с GitHub Releases.

## Разработка

```powershell
cd windows
npm install
npm run tauri dev
```

На macOS запись созвонов недоступна (WASAPI есть только в Windows), остальные
функции работают.

## Данные

`%APPDATA%\Murmur` — расшифровки, модели и записи.
`%USERPROFILE%\Videos\Murmur Clips` — готовые клипы.
Модель распознавания скачивается из Hugging Face по нажатию, ИИ-модель — через Ollama.
