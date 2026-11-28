use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::Arc;

use serde::Serialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager, State};

use crate::ai::{recommended_models, AiStatus, ChatMessage};
use crate::clips::{CaptionGroup, ClipOptions};
use crate::downloader::{DownloadJob, DownloadOptions, MediaInfo};
use crate::models::{
    languages, format_time, Analysis, Highlight, Transcript, TranscriptOptions, TranscriptSummary,
    STATUS_QUEUED,
};
use crate::settings::Settings;
use crate::state::AppState;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PathsPayload {
    pub root: String,
    pub clips: String,
    pub downloads: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Bootstrap {
    pub transcripts: Vec<TranscriptSummary>,
    pub settings: Value,
    pub languages: Vec<crate::models::Language>,
    pub models: Vec<crate::models::WhisperModel>,
    pub ai: AiStatus,
    pub platform: String,
    pub version: String,
    pub paths: PathsPayload,
    pub ai_recommended: Vec<(String, String, String, String)>,
}

fn lock_error() -> String {
    "Не удалось получить доступ к библиотеке".into()
}

fn update_library(
    library: &Arc<std::sync::Mutex<crate::library::Library>>,
    id: &str,
    change: impl FnOnce(&mut Transcript),
    save: bool,
) {
    if let Ok(mut lib) = library.lock() {
        lib.update(id, change, save);
    }
}

fn emit_changed(app: &AppHandle, id: &str) {
    let _ = app.emit("transcript-changed", id);
}

#[tauri::command]
pub fn get_bootstrap(state: State<'_, AppState>) -> Result<Bootstrap, String> {
    let library = state.library.lock().map_err(|_| lock_error())?;
    let settings = state.settings.lock().map_err(|_| lock_error())?;
    let custom_downloads = settings.download_folder().map(|p| p.to_string_lossy().to_string());
    let downloads = state.paths.download_folder(custom_downloads.as_deref());
    Ok(Bootstrap {
        transcripts: library.summaries(),
        settings: settings.all(),
        languages: languages(),
        models: crate::models_manager::list(&state.paths),
        ai: state.ai.status(),
        platform: std::env::consts::OS.to_string(),
        version: env!("CARGO_PKG_VERSION").to_string(),
        paths: PathsPayload {
            root: state.paths.root.to_string_lossy().to_string(),
            clips: state.paths.clips.to_string_lossy().to_string(),
            downloads: downloads.to_string_lossy().to_string(),
        },
        ai_recommended: recommended_models(),
    })
}

#[tauri::command]
pub fn list_transcripts(state: State<'_, AppState>) -> Result<Vec<TranscriptSummary>, String> {
    Ok(state.library.lock().map_err(|_| lock_error())?.summaries())
}

#[tauri::command]
pub fn get_transcript(state: State<'_, AppState>, id: String) -> Result<Option<Transcript>, String> {
    Ok(state.library.lock().map_err(|_| lock_error())?.get(&id).cloned())
}

#[tauri::command]
pub fn add_files(
    app: AppHandle,
    state: State<'_, AppState>,
    paths: Vec<String>,
    options: Option<TranscriptOptions>,
) -> Result<Vec<String>, String> {
    let files: Vec<PathBuf> = paths
        .into_iter()
        .map(PathBuf::from)
        .filter(|p| p.is_file())
        .collect();
    if files.is_empty() {
        return Err("Не выбраны файлы.".into());
    }
    let options = match options {
        Some(options) => options,
        None => {
            let settings = state.settings.lock().map_err(|_| lock_error())?;
            TranscriptOptions::from_settings(&settings)
        }
    };
    let ids = {
        let mut library = state.library.lock().map_err(|_| lock_error())?;
        library.add(files, None, options)
    };
    let _ = app.emit("library-changed", ());
    let _ = app.emit("toast", json!({ "message": "Добавлено в очередь", "kind": "info" }));
    crate::pipeline::start_next(app);
    Ok(ids)
}

#[tauri::command]
pub fn cancel_transcript(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.cancel(&id);
    }
    emit_changed(&app, &id);
    let _ = app.emit("library-changed", ());
    Ok(())
}

#[tauri::command]
pub fn retry_transcript(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    options: Option<TranscriptOptions>,
) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.retry(&id, options);
    }
    emit_changed(&app, &id);
    let _ = app.emit("library-changed", ());
    crate::pipeline::start_next(app);
    Ok(())
}

#[tauri::command]
pub fn delete_transcript(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        let _ = library.remove_transcript(&id);
    }
    let _ = app.emit("library-changed", ());
    let _ = app.emit("transcript-deleted", id);
    Ok(())
}

#[tauri::command]
pub fn toggle_favorite(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.update(&id, |t| t.favorite = !t.favorite, true);
    }
    emit_changed(&app, &id);
    let _ = app.emit("library-changed", ());
    Ok(())
}

#[tauri::command]
pub fn rename_transcript(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    title: String,
) -> Result<(), String> {
    let title = title.trim().to_string();
    if title.is_empty() {
        return Err("Название не может быть пустым.".into());
    }
    if let Ok(mut library) = state.library.lock() {
        library.update(&id, |t| t.title = title, true);
    }
    emit_changed(&app, &id);
    let _ = app.emit("library-changed", ());
    Ok(())
}

#[tauri::command]
pub fn rename_speaker(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    speaker: i32,
    name: String,
) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.update(
            &id,
            |t| {
                let mut names = t.speaker_names.clone().unwrap_or_default();
                names.insert(speaker.to_string(), name.trim().to_string());
                t.speaker_names = Some(names);
            },
            true,
        );
    }
    emit_changed(&app, &id);
    Ok(())
}

#[tauri::command]
pub fn set_ads_cut(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    cut: bool,
) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.update(&id, |t| t.ads_cut = cut, true);
    }
    emit_changed(&app, &id);
    Ok(())
}

#[tauri::command]
pub fn dismiss_ad(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    time: f64,
) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.update(
            &id,
            |t| {
                if let Some(analysis) = &mut t.analysis {
                    analysis.ads.retain(|ad| !(ad.start <= time && time <= ad.end));
                }
            },
            true,
        );
    }
    emit_changed(&app, &id);
    Ok(())
}

#[tauri::command]
pub fn update_highlight(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    highlight: Highlight,
) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.update(
            &id,
            |t| {
                let analysis = t.analysis.get_or_insert_with(Analysis::default);
                if let Some(existing) = analysis.highlights.iter_mut().find(|h| h.id == highlight.id) {
                    *existing = highlight;
                } else {
                    analysis.highlights.push(highlight);
                }
            },
            true,
        );
    }
    emit_changed(&app, &id);
    Ok(())
}

#[tauri::command]
pub fn add_highlight(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    start: f64,
    end: f64,
) -> Result<Highlight, String> {
    let highlight = Highlight::new(start, end.max(start + 5.0), "Свой клип".into(), String::new(), 5);
    if let Ok(mut library) = state.library.lock() {
        library.update(
            &id,
            |t| {
                let analysis = t.analysis.get_or_insert_with(Analysis::default);
                analysis.highlights.insert(0, highlight.clone());
            },
            true,
        );
    }
    emit_changed(&app, &id);
    Ok(highlight)
}

#[tauri::command]
pub fn delete_highlight(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    highlight_id: String,
) -> Result<(), String> {
    if let Ok(mut library) = state.library.lock() {
        library.update(
            &id,
            |t| {
                if let Some(analysis) = &mut t.analysis {
                    analysis.highlights.retain(|h| h.id != highlight_id);
                }
            },
            true,
        );
    }
    emit_changed(&app, &id);
    Ok(())
}

#[tauri::command]
pub fn analyze_transcript(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    let (snapshot, settings) = {
        let library = state.library.lock().map_err(|_| lock_error())?;
        let transcript = library.get(&id).cloned().ok_or("Запись не найдена.")?;
        if transcript.segments.is_empty() {
            return Err("Сначала нужна расшифровка.".into());
        }
        let settings = state.settings.lock().map_err(|_| lock_error())?.clone();
        (transcript, settings)
    };
    if !state.ai.is_ready() {
        return Err("Локальный ИИ не готов. Проверьте Ollama в настройках.".into());
    }
    let ai = state.ai.clone();
    let library = state.library.clone();
    let cancel = ai.register_cancel(&id);
    update_library(&library, &id, |t| {
        t.analysis_progress = Some(0.0);
        t.analysis_error = None;
    }, false);
    emit_changed(&app, &id);
    std::thread::spawn(move || {
        let model = ai.model();
        let app_progress = app.clone();
        let id_progress = id.clone();
        let library_progress = library.clone();
        let result = crate::analysis::analyze(
            &snapshot,
            &model,
            &ai,
            &settings,
            &cancel,
            &mut |progress| {
                update_library(&library_progress, &id_progress, |t| t.analysis_progress = Some(progress), false);
                let _ = app_progress.emit("analysis-progress", json!({ "id": id_progress, "progress": progress }));
            },
        );
        match result {
            Ok(analysis) => {
                update_library(&library, &id, |t| {
                    t.analysis = Some(analysis);
                    t.analysis_progress = None;
                    t.analysis_error = None;
                }, true);
                emit_changed(&app, &id);
                let _ = app.emit("library-changed", ());
                let _ = app.emit("toast", json!({ "message": "ИИ-разбор готов", "kind": "success" }));
            }
            Err(error) => {
                let message = error.to_string();
                update_library(&library, &id, |t| {
                    t.analysis_progress = None;
                    if message != "cancelled" {
                        t.analysis_error = Some(message.clone());
                    }
                }, true);
                emit_changed(&app, &id);
                if message != "cancelled" {
                    let _ = app.emit("toast", json!({ "message": message, "kind": "error" }));
                }
            }
        }
        ai.clear_cancel(&id);
    });
    Ok(())
}

#[tauri::command]
pub fn cancel_analysis(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    state.ai.cancel(&id);
    if let Ok(mut library) = state.library.lock() {
        library.update(&id, |t| t.analysis_progress = None, false);
    }
    emit_changed(&app, &id);
    Ok(())
}

#[tauri::command]
pub fn translate_transcript(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    language: String,
) -> Result<(), String> {
    let (snapshot, settings) = {
        let mut library = state.library.lock().map_err(|_| lock_error())?;
        let snapshot = library.get(&id).cloned().ok_or("Запись не найдена.")?;
        if snapshot.segments.is_empty() {
            return Err("Сначала нужна расшифровка.".into());
        }
        library.update(
            &id,
            |t| {
                t.translation_language = Some(language.clone());
                t.translation_progress = Some(0.0);
                for segment in &mut t.segments {
                    segment.translation = None;
                }
            },
            true,
        );
        let settings = state.settings.lock().map_err(|_| lock_error())?.clone();
        (snapshot, settings)
    };
    if !state.ai.is_ready() {
        return Err("Локальный ИИ не готов.".into());
    }
    let ai = state.ai.clone();
    let library = state.library.clone();
    let key = format!("translate:{id}");
    let cancel = ai.register_cancel(&key);
    emit_changed(&app, &id);
    std::thread::spawn(move || {
        let model = ai.model();
        let app_progress = app.clone();
        let id_progress = id.clone();
        let library_progress = library.clone();
        let result = crate::analysis::translate(
            &snapshot.segments,
            &language,
            &model,
            &ai,
            &settings,
            &cancel,
            &mut |batch, progress| {
                update_library(&library_progress, &id_progress, |t| {
                    for segment in &mut t.segments {
                        if let Some(text) = batch.get(&segment.id) {
                            segment.translation = Some(text.clone());
                        }
                    }
                    t.translation_progress = Some(progress);
                }, false);
                let _ = app_progress.emit("translation-progress", json!({ "id": id_progress, "progress": progress }));
                let _ = app_progress.emit("transcript-changed", &id_progress);
            },
        );
        match result {
            Ok(()) => {
                update_library(&library, &id, |t| t.translation_progress = None, true);
                emit_changed(&app, &id);
                let _ = app.emit("toast", json!({ "message": "Перевод готов", "kind": "success" }));
            }
            Err(error) => {
                let message = error.to_string();
                update_library(&library, &id, |t| {
                    t.translation_progress = None;
                    if message != "cancelled" {
                        t.notice = Some(format!("Перевод прерван: {message}"));
                    }
                }, true);
                emit_changed(&app, &id);
            }
        }
        ai.clear_cancel(&key);
    });
    Ok(())
}

#[tauri::command]
pub fn cancel_translation(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    state.ai.cancel(&format!("translate:{id}"));
    if let Ok(mut library) = state.library.lock() {
        library.update(&id, |t| t.translation_progress = None, false);
    }
    emit_changed(&app, &id);
    Ok(())
}

#[tauri::command]
pub fn chat_send(
    app: AppHandle,
    state: State<'_, AppState>,
    request_id: String,
    transcript_id: String,
    messages: Vec<ChatMessage>,
) -> Result<(), String> {
    let (transcript, settings) = {
        let library = state.library.lock().map_err(|_| lock_error())?;
        let transcript = library.get(&transcript_id).cloned().ok_or("Запись не найдена.")?;
        let settings = state.settings.lock().map_err(|_| lock_error())?.clone();
        (transcript, settings)
    };
    if !state.ai.is_ready() {
        return Err("Локальный ИИ не готов.".into());
    }
    let ai = state.ai.clone();
    let cancel = ai.register_cancel(&request_id);
    std::thread::spawn(move || {
        let lines = crate::analysis::TranscriptLines::new(&transcript, 20.0);
        let context = crate::analysis::retrieval_context(
            messages.last().map(|m| m.content.as_str()).unwrap_or(""),
            &lines,
            10_000,
        );
        let system = crate::analysis::chat_system_prompt(&transcript, &context);
        let mut full = vec![ChatMessage { role: "system".into(), content: system }];
        full.extend(messages);
        let model = ai.model();
        let app_delta = app.clone();
        let request = request_id.clone();
        let result = ai.chat(&settings, &model, &full, Some(&cancel), &mut |delta| {
            let _ = app_delta.emit("chat-delta", json!({ "requestId": request, "text": delta }));
        });
        match result {
            Ok(()) => {
                let _ = app.emit("chat-done", json!({ "requestId": request_id }));
            }
            Err(error) => {
                let message = error.to_string();
                let _ = app.emit("chat-error", json!({ "requestId": request_id, "message": message }));
            }
        }
        ai.clear_cancel(&request_id);
    });
    Ok(())
}

#[tauri::command]
pub fn chat_cancel(state: State<'_, AppState>, request_id: String) -> Result<(), String> {
    state.ai.cancel(&request_id);
    Ok(())
}

#[tauri::command]
pub fn ai_status(state: State<'_, AppState>) -> AiStatus {
    state.ai.status()
}

#[tauri::command]
pub fn ai_prepare(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    let settings = state.settings.lock().map_err(|_| lock_error())?.clone();
    let ai = state.ai.clone();
    std::thread::spawn(move || ai.prepare(&app, &settings));
    Ok(())
}

#[tauri::command]
pub fn ai_set_model(app: AppHandle, state: State<'_, AppState>, model: String) -> Result<(), String> {
    state.ai.set_model(&model);
    {
        let mut settings = state.settings.lock().map_err(|_| lock_error())?;
        settings.set("ollamaModel", Value::String(model)).map_err(|e| e.to_string())?;
    }
    let settings = state.settings.lock().map_err(|_| lock_error())?.clone();
    let ai = state.ai.clone();
    std::thread::spawn(move || ai.prepare(&app, &settings));
    Ok(())
}

#[tauri::command]
pub fn ai_download_model(
    app: AppHandle,
    state: State<'_, AppState>,
    model: String,
) -> Result<(), String> {
    let settings = state.settings.lock().map_err(|_| lock_error())?.clone();
    let ai = state.ai.clone();
    let cancel = ai.register_cancel("ai-download");
    std::thread::spawn(move || {
        if let Err(error) = ai.download_model(&app, &settings, &model, cancel) {
            let message = error.to_string();
            if message != "cancelled" {
                let _ = app.emit("toast", json!({ "message": message, "kind": "error" }));
            }
        }
        ai.clear_cancel("ai-download");
    });
    Ok(())
}

#[tauri::command]
pub fn ai_cancel_download(state: State<'_, AppState>) -> Result<(), String> {
    state.ai.cancel("ai-download");
    Ok(())
}

#[tauri::command]
pub fn ai_recommended() -> Vec<(String, String, String, String)> {
    recommended_models()
}

#[tauri::command]
pub fn get_models(state: State<'_, AppState>) -> Vec<crate::models::WhisperModel> {
    crate::models_manager::list(&state.paths)
}

#[tauri::command]
pub fn download_model(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    let paths = state.paths.clone();
    let model_cancels = state.model_cancels.clone();
    let flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
    if let Ok(mut cancels) = model_cancels.lock() {
        if cancels.contains_key(&id) {
            return Err("Модель уже скачивается.".into());
        }
        cancels.insert(id.clone(), flag.clone());
    }
    let _ = app.emit("model-progress", json!({ "id": id, "progress": 0.0 }));
    std::thread::spawn(move || {
        let app_progress = app.clone();
        let id_progress = id.clone();
        let result = crate::models_manager::download(&paths, &id, &flag, move |progress| {
            let _ = app_progress.emit("model-progress", json!({ "id": id_progress, "progress": progress }));
        });
        if let Err(error) = result {
            let message = error.to_string();
            if message != "cancelled" {
                let _ = app.emit("toast", json!({ "message": message, "kind": "error" }));
            }
        }
        let _ = app.emit("models-changed", ());
        if let Ok(mut cancels) = model_cancels.lock() {
            cancels.remove(&id);
        }
    });
    Ok(())
}

#[tauri::command]
pub fn cancel_model_download(state: State<'_, AppState>, id: String) -> Result<(), String> {
    if let Ok(cancels) = state.model_cancels.lock() {
        if let Some(flag) = cancels.get(&id) {
            flag.store(true, Ordering::SeqCst);
        }
    }
    Ok(())
}

#[tauri::command]
pub fn delete_model(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    crate::models_manager::delete(&state.paths, &id).map_err(|e| e.to_string())?;
    let _ = app.emit("models-changed", ());
    Ok(())
}

#[tauri::command]
pub async fn get_waveform(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
) -> Result<Vec<f32>, String> {
    let (source, paths) = {
        let library = state.library.lock().map_err(|_| lock_error())?;
        let transcript = library.get(&id).ok_or("Запись не найдена.")?;
        (transcript.source_path.clone(), state.paths.clone())
    };
    let app_clone = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        crate::audio::peaks(&app_clone, &paths, &id, std::path::Path::new(&source), 1200)
            .map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
pub fn export_transcript(
    state: State<'_, AppState>,
    id: String,
    format: String,
    path: String,
) -> Result<(), String> {
    let library = state.library.lock().map_err(|_| lock_error())?;
    let transcript = library.get(&id).ok_or("Запись не найдена.")?;
    crate::exporter::save(transcript, &format, std::path::Path::new(&path)).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn default_export_name(state: State<'_, AppState>, id: String, format: String) -> Result<String, String> {
    let library = state.library.lock().map_err(|_| lock_error())?;
    let transcript = library.get(&id).ok_or("Запись не найдена.")?;
    Ok(crate::exporter::default_filename(transcript, &format))
}

#[tauri::command]
pub fn save_settings(
    app: AppHandle,
    state: State<'_, AppState>,
    values: Value,
) -> Result<(), String> {
    let Value::Object(map) = values else {
        return Err("Некорректные настройки.".into());
    };
    {
        let mut settings = state.settings.lock().map_err(|_| lock_error())?;
        settings.merge(map.clone()).map_err(|e| e.to_string())?;
    }
    if let Some(model) = map.get("ollamaModel").and_then(Value::as_str) {
        state.ai.set_model(model);
    }
    let _ = app.emit("settings-changed", ());
    Ok(())
}

#[tauri::command]
pub fn get_settings(state: State<'_, AppState>) -> Result<Value, String> {
    Ok(state.settings.lock().map_err(|_| lock_error())?.all())
}

#[tauri::command]
pub fn get_paths(state: State<'_, AppState>) -> Result<PathsPayload, String> {
    let settings = state.settings.lock().map_err(|_| lock_error())?;
    let custom_downloads = settings.download_folder().map(|p| p.to_string_lossy().to_string());
    let downloads = state.paths.download_folder(custom_downloads.as_deref());
    Ok(PathsPayload {
        root: state.paths.root.to_string_lossy().to_string(),
        clips: state.paths.clips.to_string_lossy().to_string(),
        downloads: downloads.to_string_lossy().to_string(),
    })
}

#[tauri::command]
pub fn options_from_settings(state: State<'_, AppState>) -> Result<TranscriptOptions, String> {
    let settings = state.settings.lock().map_err(|_| lock_error())?;
    Ok(TranscriptOptions::from_settings(&settings))
}

#[tauri::command]
pub fn format_seconds(seconds: f64, always_hours: bool) -> String {
    format_time(seconds, always_hours)
}

#[tauri::command]
pub fn active_jobs(state: State<'_, AppState>) -> Result<Value, String> {
    let library = state.library.lock().map_err(|_| lock_error())?;
    Ok(json!({
        "queued": library.queue.len(),
        "working": library.working,
        "active": library.transcripts.iter().filter(|t| t.is_active()).count()
    }))
}

#[tauri::command]
pub fn quit_app(app: AppHandle) {
    app.exit(0);
}

#[tauri::command]
pub fn show_main_window(app: AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.show();
        let _ = window.set_focus();
    }
}

fn recorder_payload(session: Option<&crate::recorder::RecorderSession>, state: &str) -> Value {
    match session {
        Some(session) => {
            let (mic, system) = session.levels();
            json!({
                "state": state,
                "elapsed": session.elapsed(),
                "micLevel": mic,
                "systemLevel": system,
                "error": session.error()
            })
        }
        None => json!({ "state": state, "elapsed": 0.0, "micLevel": 0.0, "systemLevel": 0.0 }),
    }
}

#[tauri::command]
pub fn recorder_start(
    app: AppHandle,
    state: State<'_, AppState>,
    mic: bool,
    system: bool,
) -> Result<Value, String> {
    let mut slot = state.recorder.lock().map_err(|_| lock_error())?;
    if slot.is_some() {
        return Err("Запись уже идёт.".into());
    }
    let session = crate::recorder::RecorderSession::start(&state.paths, mic, system)
        .map_err(|e| e.to_string())?;
    let payload = recorder_payload(Some(&session), "recording");
    *slot = Some(session);
    let _ = app.emit("recorder-state", payload.clone());
    Ok(payload)
}

#[tauri::command]
pub fn recorder_levels(state: State<'_, AppState>) -> Result<Value, String> {
    let slot = state.recorder.lock().map_err(|_| lock_error())?;
    Ok(recorder_payload(slot.as_ref(), if slot.is_some() { "recording" } else { "idle" }))
}

#[tauri::command]
pub fn recorder_stop(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {    let session = {
        let mut slot = state.recorder.lock().map_err(|_| lock_error())?;
        slot.take()
    };
    let Some(session) = session else {
        return Err("Запись не идёт.".into());
    };
    let _ = app.emit("recorder-state", json!({ "state": "finishing", "elapsed": session.elapsed(), "micLevel": 0.0, "systemLevel": 0.0 }));
    let app_finish = app.clone();
    let library = state.library.clone();
    let settings = state.settings.clone();
    std::thread::spawn(move || {
        let result = session.stop(&app_finish);
        match result {
            Ok(finished) => {
                let options = settings
                    .lock()
                    .map(|s| {
                        let mut options = TranscriptOptions::from_settings(&s);
                        options.diarize = true;
                        options
                    })
                    .unwrap_or_default();
                let title = format!("Созвон {}", chrono::Local::now().format("%d.%m.%Y %H:%M"));
                let mut transcript = Transcript::new(
                    title,
                    finished.output.to_string_lossy().to_string(),
                    options,
                );
                transcript.mic_track_path = finished.mic.map(|p| p.to_string_lossy().to_string());
                transcript.system_track_path = finished.system.map(|p| p.to_string_lossy().to_string());
                let id = transcript.id.clone();
                {
                    if let Ok(mut lib) = library.lock() {
                        lib.add_transcript(transcript);
                    }
                }
                let _ = app_finish.emit("recorder-state", json!({ "state": "idle" }));
                let _ = app_finish.emit("library-changed", ());
                let _ = app_finish.emit("recorder-finished", json!({ "id": id }));
                let _ = app_finish.emit("toast", json!({ "message": "Запись сохранена, начинаю расшифровку", "kind": "success" }));
                crate::pipeline::start_next(app_finish.clone());
            }
            Err(error) => {
                let message = error.to_string();
                let _ = app_finish.emit("recorder-state", json!({ "state": "idle" }));
                let _ = app_finish.emit("recorder-error", json!({ "message": message.clone() }));
                let _ = app_finish.emit("toast", json!({ "message": message, "kind": "error" }));
            }
        }
    });
    Ok(())
}

#[tauri::command]
pub async fn probe_url(
    state: State<'_, AppState>,
    url: String,
) -> Result<MediaInfo, String> {
    let paths = state.paths.clone();
    tauri::async_runtime::spawn_blocking(move || {
        crate::downloader::probe(&paths, &url).map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
pub fn start_download(
    app: AppHandle,
    state: State<'_, AppState>,
    info: MediaInfo,
    options: DownloadOptions,
) -> Result<String, String> {
    let transcript_options = {
        let settings = state.settings.lock().map_err(|_| lock_error())?;
        TranscriptOptions::from_settings(&settings)
    };
    crate::downloader::start(
        app,
        state.paths.clone(),
        state.downloads.clone(),
        state.download_pids.clone(),
        state.library.clone(),
        info,
        options,
        transcript_options,
    )
}

#[tauri::command]
pub fn list_downloads(state: State<'_, AppState>) -> Result<Vec<DownloadJob>, String> {
    Ok(state.downloads.lock().map_err(|_| lock_error())?.jobs.clone())
}

#[tauri::command]
pub fn cancel_download(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    let pid = state.download_pids.lock().ok().and_then(|map| map.get(&id).copied());
    if let Some(pid) = pid {
        crate::downloader::kill_pid(pid);
    }
    if let Ok(mut store) = state.downloads.lock() {
        if let Some(job) = store.get_mut(&id) {
            job.status = "cancelled".into();
            job.stage = None;
            job.speed = None;
            job.eta = None;
        }
        store.save();
    }
    let _ = app.emit("downloads-changed", ());
    Ok(())
}

#[tauri::command]
pub fn remove_download(app: AppHandle, state: State<'_, AppState>, id: String) -> Result<(), String> {
    let pid = state.download_pids.lock().ok().and_then(|map| map.get(&id).copied());
    if let Some(pid) = pid {
        crate::downloader::kill_pid(pid);
    }
    if let Ok(mut store) = state.downloads.lock() {
        store.remove(&id);
    }
    let _ = app.emit("downloads-changed", ());
    Ok(())
}

#[tauri::command]
pub fn clear_downloads(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    if let Ok(mut store) = state.downloads.lock() {
        store.clear_finished();
    }
    let _ = app.emit("downloads-changed", ());
    Ok(())
}

#[tauri::command]
pub fn downloads_folder(state: State<'_, AppState>) -> Result<String, String> {
    let settings = state.settings.lock().map_err(|_| lock_error())?;
    let custom = settings.download_folder().map(|p| p.to_string_lossy().to_string());
    Ok(state.paths.download_folder(custom.as_deref()).to_string_lossy().to_string())
}

#[tauri::command]
pub fn tools_status(app: AppHandle, state: State<'_, AppState>) -> Value {
    json!({
        "ytdlp": crate::tools::ytdlp_installed(&state.paths),
        "ytdlpVersion": crate::tools::ytdlp_version(&state.paths),
        "ffmpeg": crate::tools::ffmpeg(&app).is_some(),
        "ffmpegVersion": crate::tools::ffmpeg_version(&app),
    })
}

#[tauri::command]
pub fn install_ytdlp(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    let flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
    if let Ok(mut slot) = state.ytdlp_cancel.lock() {
        if slot.is_some() {
            return Err("Установка уже идёт.".into());
        }
        *slot = Some(flag.clone());
    }
    let paths = state.paths.clone();
    let cancels = state.ytdlp_cancel.clone();
    std::thread::spawn(move || {
        let app_progress = app.clone();
        let result = crate::tools::install_ytdlp(
            &paths,
            Some(&mut |progress| {
                let _ = app_progress.emit("ytdlp-progress", json!({ "progress": progress }));
            }),
            Some(&flag),
        );
        match result {
            Ok(_) => {
                let _ = app.emit("toast", json!({ "message": "Загрузчик yt-dlp установлен", "kind": "success" }));
            }
            Err(error) => {
                let message = error.to_string();
                if message != "cancelled" {
                    let _ = app.emit("toast", json!({ "message": message, "kind": "error" }));
                }
            }
        }
        let _ = app.emit("tools-changed", ());
        if let Ok(mut slot) = cancels.lock() {
            *slot = None;
        }
    });
    Ok(())
}

#[tauri::command]
pub fn cancel_ytdlp_install(state: State<'_, AppState>) -> Result<(), String> {
    if let Ok(slot) = state.ytdlp_cancel.lock() {
        if let Some(flag) = slot.as_ref() {
            flag.store(true, Ordering::SeqCst);
        }
    }
    Ok(())
}

#[tauri::command]
pub fn clip_captions(
    state: State<'_, AppState>,
    id: String,
    highlight_id: String,
    options: ClipOptions,
) -> Result<Vec<CaptionGroup>, String> {
    let library = state.library.lock().map_err(|_| lock_error())?;
    let transcript = library.get(&id).ok_or("Запись не найдена.")?;
    let highlight = transcript
        .analysis
        .as_ref()
        .and_then(|a| a.highlights.iter().find(|h| h.id == highlight_id))
        .ok_or("Клип не найден.")?;
    Ok(crate::clips::caption_groups(transcript, highlight, &options))
}

#[tauri::command]
pub fn render_clip(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
    highlight_id: String,
    options: ClipOptions,
    path: String,
) -> Result<String, String> {
    let (transcript, highlight) = {
        let library = state.library.lock().map_err(|_| lock_error())?;
        let transcript = library.get(&id).cloned().ok_or("Запись не найдена.")?;
        let highlight = transcript
            .analysis
            .as_ref()
            .and_then(|a| a.highlights.iter().find(|h| h.id == highlight_id))
            .cloned()
            .ok_or("Клип не найден.")?;
        (transcript, highlight)
    };
    let output = if path.trim().is_empty() {
        state.paths.clips.join(crate::clips::clip_filename(&transcript, &highlight))
    } else {
        PathBuf::from(path)
    };
    let cancel = Arc::new(std::sync::atomic::AtomicBool::new(false));
    if let Ok(mut cancels) = state.clip_cancels.lock() {
        cancels.insert(highlight_id.clone(), cancel.clone());
    }
    let app_thread = app.clone();
    let cancels = state.clip_cancels.clone();
    let clip_id = highlight_id.clone();
    let output_thread = output.clone();
    std::thread::spawn(move || {
        let app_progress = app_thread.clone();
        let id_progress = clip_id.clone();
        let result = crate::clips::render(
            &app_thread,
            &transcript,
            &highlight,
            &options,
            &output_thread,
            &cancel,
            &mut |progress| {
                let _ = app_progress.emit("clip-progress", json!({ "id": id_progress, "progress": progress }));
            },
        );
        match result {
            Ok(()) => {
                let _ = app_thread.emit("clip-done", json!({ "id": clip_id, "path": output_thread.to_string_lossy() }));
                let _ = app_thread.emit("toast", json!({ "message": "Клип готов", "kind": "success" }));
            }
            Err(error) => {
                let message = error.to_string();
                if message != "cancelled" {
                    let _ = app_thread.emit("clip-error", json!({ "id": clip_id, "message": message.clone() }));
                    let _ = app_thread.emit("toast", json!({ "message": message, "kind": "error" }));
                }
            }
        }
        if let Ok(mut cancels) = cancels.lock() {
            cancels.remove(&clip_id);
        }
    });
    Ok(output.to_string_lossy().to_string())
}

#[tauri::command]
pub fn cancel_clip(state: State<'_, AppState>, id: String) -> Result<(), String> {
    if let Ok(cancels) = state.clip_cancels.lock() {
        if let Some(flag) = cancels.get(&id) {
            flag.store(true, Ordering::SeqCst);
        }
    }
    Ok(())
}

#[tauri::command]
pub fn clips_folder(state: State<'_, AppState>) -> String {
    state.paths.clips.to_string_lossy().to_string()
}

#[tauri::command]
pub fn default_clip_name(state: State<'_, AppState>, id: String, highlight_id: String) -> Result<String, String> {
    let library = state.library.lock().map_err(|_| lock_error())?;
    let transcript = library.get(&id).ok_or("Запись не найдена.")?;
    let highlight = transcript
        .analysis
        .as_ref()
        .and_then(|a| a.highlights.iter().find(|h| h.id == highlight_id))
        .ok_or("Клип не найден.")?;
    Ok(crate::clips::clip_filename(transcript, highlight))
}
