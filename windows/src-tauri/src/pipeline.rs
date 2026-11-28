use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;

use serde_json::json;
use tauri::{AppHandle, Emitter, Manager};

use crate::models::{
    now_iso, status_is_active, Segment, Transcript, STATUS_CANCELLED, STATUS_DIARIZING,
    STATUS_DONE, STATUS_FAILED, STATUS_PREPARING, STATUS_QUEUED, STATUS_TRANSCRIBING,
};
use crate::state::AppState;

pub fn start_next(app: AppHandle) {
    let state = app.state::<AppState>();
    let (id, transcript, cancel) = {
        let mut library = match state.library.lock() {
            Ok(library) => library,
            Err(_) => return,
        };
        if library.working {
            return;
        }
        let Some(id) = library.queue.first().cloned() else {
            return;
        };
        library.queue.remove(0);
        let Some(transcript) = library.get(&id).cloned() else {
            return;
        };
        if transcript.status != STATUS_QUEUED {
            drop(library);
            start_next(app);
            return;
        }
        library.working = true;
        let cancel = Arc::new(AtomicBool::new(false));
        library.cancels.insert(id.clone(), cancel.clone());
        library.update(
            &id,
            |t| {
                t.status = STATUS_PREPARING.into();
                t.progress = 0.0;
                t.started_at = Some(now_iso());
                t.error_message = None;
                t.notice = None;
            },
            true,
        );
        (id, transcript, cancel)
    };

    emit_status(&app, &id, STATUS_PREPARING, 0.0);
    let _ = app.emit("library-changed", ());
    let app_for_thread = app.clone();
    std::thread::spawn(move || {
        run(app_for_thread.clone(), transcript, cancel);
        finish(app_for_thread);
    });
}

fn finish(app: AppHandle) {
    if let Ok(mut library) = app.state::<AppState>().library.lock() {
        library.working = false;
    }
    start_next(app);
}

fn run(app: AppHandle, transcript: Transcript, cancel: Arc<AtomicBool>) {
    let id = transcript.id.clone();
    let state = app.state::<AppState>();
    let paths = state.paths.clone();
    let settings = state
        .settings
        .lock()
        .map(|s| s.clone())
        .unwrap_or_else(|_| crate::settings::Settings::load(&paths));
    let started = Instant::now();
    crate::logging::write(
        "pipeline",
        format!(
            "start {} model={} source={}",
            id, transcript.options.model_id, transcript.source_path
        ),
    );

    let result = (|| -> anyhow::Result<()> {
        let model_path =
            crate::models_manager::installed_path(&paths, &transcript.options.model_id)
                .ok_or_else(|| {
                    let name = crate::models::ModelCatalog::model(&transcript.options.model_id)
                        .map(|m| m.1.to_string())
                        .unwrap_or_else(|| transcript.options.model_id.clone());
                    anyhow::anyhow!("Модель «{name}» не скачана. Откройте Настройки → Модели.")
                })?;
        crate::logging::write("pipeline", format!("model {}", model_path.display()));

        let probe = crate::audio::probe(&app, std::path::Path::new(&transcript.source_path))?;
        crate::logging::write(
            "pipeline",
            format!(
                "probe duration={:.2} video={} audio={}",
                probe.duration, probe.has_video, probe.has_audio
            ),
        );
        let audio = crate::audio::decode_mono(
            &app,
            std::path::Path::new(&transcript.source_path),
            16_000,
            None,
        )?;
        crate::logging::write(
            "pipeline",
            format!(
                "decoded samples={} ({:.1}s)",
                audio.len(),
                audio.len() as f64 / 16_000.0
            ),
        );
        let duration = if probe.duration > 0.0 {
            probe.duration
        } else {
            crate::audio::duration_of(&audio, 16_000)
        };
        update_transcript(
            &app,
            &id,
            |t| {
                t.duration = Some(duration);
                t.has_video = probe.has_video;
                t.status = STATUS_TRANSCRIBING.into();
                t.progress = 0.0;
            },
            false,
        );
        emit_status(&app, &id, STATUS_TRANSCRIBING, 0.0);
        crate::logging::write("pipeline", "whisper start");

        let app_progress = app.clone();
        let id_progress = id.clone();
        let transcription = crate::whisper_engine::transcribe(
            &model_path,
            &audio,
            &transcript.options,
            cancel.clone(),
            move |progress| {
                progress_update(&app_progress, &id_progress, STATUS_TRANSCRIBING, progress);
            },
        )?;
        if cancel.load(Ordering::SeqCst) {
            anyhow::bail!("cancelled");
        }
        crate::logging::write(
            "pipeline",
            format!(
                "whisper done segments={} language={:?}",
                transcription.segments.len(),
                transcription.language
            ),
        );
        let language = transcription.language.clone();
        let mut segments: Vec<Segment> = transcription.segments;
        update_transcript(
            &app,
            &id,
            |t| {
                t.detected_language = language.clone();
                t.segments = segments.clone();
            },
            false,
        );
        let _ = app.emit(
            "segments-replaced",
            json!({ "id": id, "segments": segments }),
        );

        let mut notice: Option<String> = None;
        if transcript.options.diarize && !segments.is_empty() {
            emit_status(&app, &id, STATUS_DIARIZING, 0.0);
            crate::logging::write("pipeline", "diarize start");
            let app_progress = app.clone();
            let id_progress = id.clone();
            match crate::diarize::diarize(
                &paths,
                &audio,
                transcript.options.speaker_count,
                Some(&cancel),
                |progress| {
                    progress_update(&app_progress, &id_progress, STATUS_DIARIZING, progress);
                },
            ) {
                Ok(turns) => {
                    crate::logging::write(
                        "pipeline",
                        format!("diarize done turns={}", turns.len()),
                    );
                    segments = crate::diarize::assign_speakers(segments, &turns);
                }
                Err(error) => {
                    crate::logging::write("pipeline", format!("diarize error: {error:#}"));
                    if error.to_string() == "cancelled" {
                        return Err(error);
                    }
                    notice = Some(format!("Не удалось разделить по спикерам: {error}"));
                }
            }
        }
        if cancel.load(Ordering::SeqCst) {
            anyhow::bail!("cancelled");
        }

        let mut speaker_names: Option<std::collections::BTreeMap<String, String>> = None;
        if let (Some(mic), Some(system)) =
            (&transcript.mic_track_path, &transcript.system_track_path)
        {
            let mic_samples =
                crate::audio::decode_mono(&app, std::path::Path::new(mic), 16_000, None)
                    .unwrap_or_default();
            let system_samples =
                crate::audio::decode_mono(&app, std::path::Path::new(system), 16_000, None)
                    .unwrap_or_default();
            segments =
                crate::diarize::assign_call_speakers(segments, &mic_samples, &system_samples);
            let mut names = std::collections::BTreeMap::new();
            names.insert("0".to_string(), "Я".to_string());
            speaker_names = Some(names);
        } else if transcript.mic_track_path.is_some() {
            for segment in &mut segments {
                segment.speaker = Some(0);
            }
            let mut names = std::collections::BTreeMap::new();
            names.insert("0".to_string(), "Я".to_string());
            speaker_names = Some(names);
        }

        let processing = started.elapsed().as_secs_f64();
        crate::logging::write(
            "pipeline",
            format!("done {id} in {processing:.1}s segments={}", segments.len()),
        );
        update_transcript(
            &app,
            &id,
            |t| {
                t.segments = segments.clone();
                t.status = STATUS_DONE.into();
                t.progress = 1.0;
                t.processing_time = Some(processing);
                t.started_at = None;
                t.notice = notice.clone();
                if speaker_names.is_some() {
                    t.speaker_names = speaker_names.clone();
                }
            },
            true,
        );
        let _ = app.emit(
            "segments-replaced",
            json!({ "id": id, "segments": segments }),
        );
        emit_status(&app, &id, STATUS_DONE, 1.0);
        let _ = app.emit("library-changed", ());
        let _ = app.emit(
            "toast",
            json!({ "message": "Расшифровка готова", "kind": "success" }),
        );
        if settings.bool("autoAnalyze", true) {
            let _ = app.emit("auto-analyze", json!({ "id": id }));
        }
        Ok(())
    })();

    if let Err(error) = result {
        crate::logging::write("pipeline", format!("error {id}: {error:#}"));
        let message = error.to_string();
        if message == "cancelled" || cancel.load(Ordering::SeqCst) {
            update_transcript(
                &app,
                &id,
                |t| {
                    t.status = STATUS_CANCELLED.into();
                    t.progress = 0.0;
                    t.started_at = None;
                },
                true,
            );
            emit_status(&app, &id, STATUS_CANCELLED, 0.0);
        } else {
            update_transcript(
                &app,
                &id,
                |t| {
                    t.status = STATUS_FAILED.into();
                    t.progress = 0.0;
                    t.error_message = Some(message.clone());
                    t.started_at = None;
                },
                true,
            );
            emit_status(&app, &id, STATUS_FAILED, 0.0);
            let _ = app.emit("toast", json!({ "message": message, "kind": "error" }));
        }
        let _ = app.emit("library-changed", ());
    }

    if let Ok(mut library) = app.state::<AppState>().library.lock() {
        library.cancels.remove(&id);
    }
}

pub fn emit_status(app: &AppHandle, id: &str, status: &str, progress: f64) {
    let _ = app.emit(
        "pipeline-progress",
        json!({ "id": id, "status": status, "progress": progress }),
    );
    let _ = app.emit("transcript-changed", id);
}

fn progress_update(app: &AppHandle, id: &str, status: &str, progress: f64) {
    if let Ok(mut library) = app.state::<AppState>().library.lock() {
        library.update(id, |t| t.progress = t.progress.max(progress), false);
    }
    let _ = app.emit(
        "pipeline-progress",
        json!({ "id": id, "status": status, "progress": progress }),
    );
}

fn update_transcript(app: &AppHandle, id: &str, change: impl FnOnce(&mut Transcript), save: bool) {
    if let Ok(mut library) = app.state::<AppState>().library.lock() {
        library.update(id, change, save);
    }
    let _ = app.emit("transcript-changed", id);
}

pub fn is_busy(app: &AppHandle) -> bool {
    app.state::<AppState>()
        .library
        .lock()
        .map(|l| l.working)
        .unwrap_or(false)
}

pub fn has_active(app: &AppHandle) -> bool {
    app.state::<AppState>()
        .library
        .lock()
        .map(|l| l.transcripts.iter().any(|t| status_is_active(&t.status)))
        .unwrap_or(false)
}
