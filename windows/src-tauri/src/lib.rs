mod ai;
mod analysis;
mod audio;
mod clips;
mod commands;
mod diarize;
mod downloader;
mod exporter;
mod library;
mod logging;
mod models;
mod models_manager;
mod paths;
mod pipeline;
mod recorder;
mod reframer;
mod settings;
mod state;
mod tools;
mod whisper_engine;

use tauri::menu::{Menu, MenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::{Emitter, Manager};

pub fn run() {
    std::panic::set_hook(Box::new(|info| {
        crate::logging::write("panic", info.to_string());
        eprintln!("{info}");
    }));
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .setup(|app| {
            let state = state::AppState::new();
            let ai = state.ai.clone();
            app.manage(state);
            let handle = app.handle().clone();
            crate::logging::write(
                "app",
                format!(
                    "start v{} {} {}",
                    env!("CARGO_PKG_VERSION"),
                    std::env::consts::OS,
                    std::env::consts::ARCH
                ),
            );
            {
                let paths = handle.state::<state::AppState>().paths.clone();
                crate::logging::write(
                    "app",
                    format!(
                        "data={} log={}",
                        paths.root.display(),
                        crate::logging::log_path().display()
                    ),
                );
                match crate::tools::ffmpeg(&handle) {
                    Some(ff) => crate::logging::write(
                        "app",
                        format!(
                            "ffmpeg={} version={:?}",
                            ff.display(),
                            crate::tools::ffmpeg_version(&handle)
                        ),
                    ),
                    None => crate::logging::write("app", "ffmpeg not found"),
                }
            }
            let settings = handle.state::<state::AppState>().settings.clone();
            std::thread::spawn(move || {
                let settings = settings.lock().map(|s| s.clone()).ok();
                if let Some(settings) = settings {
                    ai.prepare(&handle, &settings);
                }
            });
            setup_tray(app)?;
            if let Ok(path) = std::env::var("MURMUR_TEST_FILE") {
                let handle = app.handle().clone();
                let options = {
                    let state = handle.state::<state::AppState>();
                    let settings = state.settings.lock().map(|s| s.clone()).ok();
                    settings
                        .map(|settings| {
                            let mut options = crate::models::TranscriptOptions::from_settings(&settings);
                            if std::env::var("MURMUR_TEST_DIARIZE").as_deref() != Ok("1") {
                                options.diarize = false;
                            }
                            options
                        })
                        .unwrap_or_default()
                };
                let ids = {
                    let state = handle.state::<state::AppState>();
                    let mut library = state.library.lock().unwrap_or_else(|e| e.into_inner());
                    library.add(vec![std::path::PathBuf::from(path)], None, options)
                };
                if let Some(id) = ids.first().cloned() {
                    let handle_open = handle.clone();
                    std::thread::spawn(move || {
                        std::thread::sleep(std::time::Duration::from_secs(3));
                        let _ = handle_open.emit("open-transcript", id);
                    });
                }
                crate::pipeline::start_next(handle);
            }
            if let Ok(video) = std::env::var("MURMUR_TEST_REFRAME") {
                let handle = app.handle().clone();
                std::thread::spawn(move || {
                    std::thread::sleep(std::time::Duration::from_secs(2));
                    let keys = crate::reframer::plan(
                        &handle,
                        std::path::Path::new(&video),
                        0.0,
                        5.0,
                        1920,
                        1080,
                    );
                    eprintln!("reframe test: {keys:?}");
                });
            }
            if let Ok(output) = std::env::var("MURMUR_TEST_CLIP") {
                let handle = app.handle().clone();
                std::thread::spawn(move || {
                    std::thread::sleep(std::time::Duration::from_secs(8));
                    let state = handle.state::<state::AppState>();
                    let (transcript, highlight) = {
                        let library = match state.library.lock() {
                            Ok(library) => library,
                            Err(_) => return,
                        };
                        let Some(transcript) = library
                            .transcripts
                            .iter()
                            .find(|t| t.analysis.as_ref().map(|a| !a.highlights.is_empty()).unwrap_or(false))
                            .cloned()
                        else {
                            return;
                        };
                        let Some(highlight) = transcript
                            .analysis
                            .as_ref()
                            .and_then(|a| a.highlights.first())
                            .cloned()
                        else {
                            return;
                        };
                        (transcript, highlight)
                    };
                    let options = crate::clips::ClipOptions::default();
                    let cancel = std::sync::atomic::AtomicBool::new(false);
                    let result = crate::clips::render(
                        &handle,
                        &transcript,
                        &highlight,
                        &options,
                        std::path::Path::new(&output),
                        &cancel,
                        &mut |progress| eprintln!("clip progress {:.0}%", progress * 100.0),
                    );
                    eprintln!("clip test: {result:?}");
                });
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::get_bootstrap,
            commands::list_transcripts,
            commands::get_transcript,
            commands::add_files,
            commands::cancel_transcript,
            commands::retry_transcript,
            commands::delete_transcript,
            commands::toggle_favorite,
            commands::rename_transcript,
            commands::rename_speaker,
            commands::set_ads_cut,
            commands::dismiss_ad,
            commands::update_highlight,
            commands::add_highlight,
            commands::delete_highlight,
            commands::analyze_transcript,
            commands::cancel_analysis,
            commands::translate_transcript,
            commands::cancel_translation,
            commands::chat_send,
            commands::chat_cancel,
            commands::ai_status,
            commands::ai_prepare,
            commands::ai_set_model,
            commands::ai_download_model,
            commands::ai_cancel_download,
            commands::ai_recommended,
            commands::get_models,
            commands::download_model,
            commands::cancel_model_download,
            commands::delete_model,
            commands::get_waveform,
            commands::export_transcript,
            commands::default_export_name,
            commands::save_settings,
            commands::get_settings,
            commands::get_paths,
            commands::options_from_settings,
            commands::format_seconds,
            commands::active_jobs,
            commands::quit_app,
            commands::show_main_window,
            commands::recorder_start,
            commands::recorder_stop,
            commands::recorder_levels,
            commands::probe_url,
            commands::start_download,
            commands::list_downloads,
            commands::cancel_download,
            commands::remove_download,
            commands::clear_downloads,
            commands::downloads_folder,
            commands::tools_status,
            commands::install_ytdlp,
            commands::cancel_ytdlp_install,
            commands::clip_captions,
            commands::render_clip,
            commands::cancel_clip,
            commands::clips_folder,
            commands::default_clip_name,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}

fn setup_tray(app: &tauri::App) -> tauri::Result<()> {
    let open = MenuItem::with_id(app, "open", "Открыть Murmur", true, None::<&str>)?;
    let record = MenuItem::with_id(app, "record", "Записать созвон", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "Выйти", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&open, &record, &quit])?;
    let mut builder = TrayIconBuilder::with_id("main").tooltip("Murmur").menu(&menu);
    if let Some(icon) = app.default_window_icon().cloned() {
        builder = builder.icon(icon);
    }
    builder
        .on_menu_event(|app, event| match event.id.as_ref() {
            "open" => {
                if let Some(window) = app.get_webview_window("main") {
                    let _ = window.show();
                    let _ = window.set_focus();
                }
            }
            "record" => {
                let _ = app.emit("tray-record", ());
                if let Some(window) = app.get_webview_window("main") {
                    let _ = window.show();
                    let _ = window.set_focus();
                }
            }
            "quit" => app.exit(0),
            _ => {}
        })
        .build(app)?;
    Ok(())
}
