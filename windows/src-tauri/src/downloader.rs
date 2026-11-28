use std::collections::HashMap;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};

use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tauri::{AppHandle, Emitter, Manager};

use crate::library::Library;
use crate::models::{new_id, now_iso, TranscriptOptions};
use crate::paths::AppPaths;
use crate::state::AppState;
use crate::tools::{command, ffmpeg, ytdlp_installed, ytdlp_path};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaInfo {
    pub url: String,
    pub title: String,
    pub uploader: Option<String>,
    pub duration: Option<f64>,
    pub thumbnail: Option<String>,
    pub site: Option<String>,
    pub is_playlist: bool,
    pub entry_count: i64,
    pub heights: Vec<i64>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadOptions {
    pub kind: String,
    pub max_height: i64,
    pub audio_format: String,
    pub subtitles: bool,
    pub whole_playlist: bool,
    pub transcribe: bool,
}

impl Default for DownloadOptions {
    fn default() -> Self {
        Self {
            kind: "video".into(),
            max_height: 0,
            audio_format: "m4a".into(),
            subtitles: false,
            whole_playlist: false,
            transcribe: true,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadJob {
    pub id: String,
    pub url: String,
    pub title: String,
    pub uploader: Option<String>,
    pub thumbnail: Option<String>,
    pub duration: Option<f64>,
    pub options: DownloadOptions,
    pub created_at: String,
    pub status: String,
    pub progress: f64,
    pub speed: Option<String>,
    pub eta: Option<String>,
    pub stage: Option<String>,
    pub files: Vec<String>,
    pub error: Option<String>,
}

impl DownloadJob {
    fn new(info: &MediaInfo, options: DownloadOptions) -> Self {
        Self {
            id: new_id(),
            url: info.url.clone(),
            title: info.title.clone(),
            uploader: info.uploader.clone(),
            thumbnail: info.thumbnail.clone(),
            duration: info.duration,
            options,
            created_at: now_iso(),
            status: "downloading".into(),
            progress: 0.0,
            speed: None,
            eta: None,
            stage: None,
            files: Vec::new(),
            error: None,
        }
    }
}

pub struct DownloadStore {
    pub jobs: Vec<DownloadJob>,
    path: PathBuf,
}

impl DownloadStore {
    pub fn load(paths: &AppPaths) -> Self {
        let path = paths.root.join("downloads.json");
        let mut jobs: Vec<DownloadJob> = std::fs::read_to_string(&path)
            .ok()
            .and_then(|text| serde_json::from_str(&text).ok())
            .unwrap_or_default();
        for job in &mut jobs {
            if job.status == "downloading" || job.status == "processing" {
                job.status = "cancelled".into();
            }
        }
        Self { jobs, path }
    }

    pub fn save(&self) {
        if let Ok(data) = serde_json::to_vec_pretty(&self.jobs) {
            let _ = std::fs::write(&self.path, data);
        }
    }

    pub fn get(&self, id: &str) -> Option<&DownloadJob> {
        self.jobs.iter().find(|j| j.id == id)
    }

    pub fn get_mut(&mut self, id: &str) -> Option<&mut DownloadJob> {
        self.jobs.iter_mut().find(|j| j.id == id)
    }

    pub fn remove(&mut self, id: &str) {
        self.jobs.retain(|j| j.id != id);
        self.save();
    }

    pub fn clear_finished(&mut self) {
        self.jobs
            .retain(|j| j.status == "downloading" || j.status == "processing");
        self.save();
    }
}

pub fn probe(paths: &AppPaths, url: &str) -> Result<MediaInfo> {
    if !ytdlp_installed(paths) {
        bail!("Загрузчик yt-dlp не установлен.");
    }
    let output = command(&ytdlp_path(paths))
        .args([
            "-J",
            "--flat-playlist",
            "--no-warnings",
            "--playlist-items",
            "1:200",
            url,
        ])
        .output()?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        bail!(
            "{}",
            last_error(&stderr)
                .unwrap_or_else(|| "Не удалось получить информацию по ссылке.".into())
        );
    }
    let json: Value = serde_json::from_slice(&output.stdout)?;
    let is_playlist = json.get("_type").and_then(Value::as_str) == Some("playlist");
    let entries = json
        .get("entries")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let formats = json
        .get("formats")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let mut heights: Vec<i64> = formats
        .iter()
        .filter(|f| f.get("vcodec").and_then(Value::as_str) != Some("none"))
        .filter_map(|f| f.get("height").and_then(Value::as_i64))
        .collect();
    heights.sort_unstable();
    heights.dedup();
    heights.reverse();
    let thumbnail = json
        .get("thumbnail")
        .and_then(Value::as_str)
        .map(str::to_string)
        .or_else(|| {
            json.get("thumbnails")
                .and_then(Value::as_array)
                .and_then(|a| a.last())
                .and_then(|t| t.get("url"))
                .and_then(Value::as_str)
                .map(str::to_string)
        })
        .or_else(|| {
            entries
                .first()
                .and_then(|e| e.get("thumbnails"))
                .and_then(Value::as_array)
                .and_then(|a| a.last())
                .and_then(|t| t.get("url"))
                .and_then(Value::as_str)
                .map(str::to_string)
        });
    Ok(MediaInfo {
        url: url.to_string(),
        title: json
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or(url)
            .to_string(),
        uploader: json
            .get("uploader")
            .or_else(|| json.get("channel"))
            .and_then(Value::as_str)
            .map(str::to_string),
        duration: json.get("duration").and_then(Value::as_f64),
        thumbnail,
        site: json
            .get("extractor_key")
            .and_then(Value::as_str)
            .map(str::to_string),
        is_playlist,
        entry_count: if is_playlist {
            json.get("playlist_count")
                .and_then(Value::as_i64)
                .unwrap_or(entries.len() as i64)
        } else {
            1
        },
        heights,
    })
}

pub fn arguments(job: &DownloadJob, folder: &Path, ffmpeg_dir: Option<&Path>) -> Vec<String> {
    let mut args: Vec<String> = vec![
        "--newline".into(),
        "--progress".into(),
        "--no-warnings".into(),
        "--no-mtime".into(),
        "--progress-template".into(),
        "download:MURMUR|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s"
            .into(),
        "--print".into(),
        "after_move:MURMURFILE|%(filepath)s".into(),
        "-o".into(),
        folder
            .join("%(title).150B [%(id)s].%(ext)s")
            .to_string_lossy()
            .to_string(),
        if job.options.whole_playlist {
            "--yes-playlist".into()
        } else {
            "--no-playlist".into()
        },
    ];
    if let Some(ffmpeg) = ffmpeg_dir {
        args.push("--ffmpeg-location".into());
        args.push(ffmpeg.to_string_lossy().to_string());
    }
    match job.options.kind.as_str() {
        "audio" => {
            args.extend(["-f".into(), "ba[ext=m4a]/ba/b".into()]);
            if job.options.audio_format == "mp3" {
                args.extend([
                    "-x".into(),
                    "--audio-format".into(),
                    "mp3".into(),
                    "--audio-quality".into(),
                    "0".into(),
                ]);
            } else {
                args.extend(["-x".into(), "--audio-format".into(), "m4a".into()]);
            }
        }
        _ => {
            let height = if job.options.max_height > 0 {
                format!("[height<={}]", job.options.max_height)
            } else {
                String::new()
            };
            args.extend([
                "-f".into(),
                format!("bv*{height}[ext=mp4]+ba[ext=m4a]/bv*{height}+ba/b{height}"),
                "--merge-output-format".into(),
                "mp4".into(),
            ]);
        }
    }
    args.extend(["--embed-metadata".into(), "--embed-thumbnail".into()]);
    if job.options.subtitles {
        args.extend([
            "--write-subs".into(),
            "--write-auto-subs".into(),
            "--sub-langs".into(),
            "ru.*,en.*,-live_chat".into(),
            "--convert-subs".into(),
            "srt".into(),
        ]);
    }
    args.push(job.url.clone());
    args
}



pub fn last_error(text: &str) -> Option<String> {
    text.lines()
        .rev()
        .find(|line| line.starts_with("ERROR:"))
        .map(|line| line.trim_start_matches("ERROR:").trim().to_string())
}

pub fn start(
    app: AppHandle,
    paths: AppPaths,
    store: Arc<Mutex<DownloadStore>>,
    pids: Arc<Mutex<HashMap<String, u32>>>,
    library: Arc<Mutex<Library>>,
    info: MediaInfo,
    options: DownloadOptions,
    transcript_options: TranscriptOptions,
) -> Result<String, String> {
    if !ytdlp_installed(&paths) {
        return Err("Загрузчик yt-dlp не установлен.".into());
    }
    let job = DownloadJob::new(&info, options);
    let id = job.id.clone();
    {
        let mut store = store
            .lock()
            .map_err(|_| "Очередь загрузок недоступна".to_string())?;
        store.jobs.insert(0, job.clone());
        store.save();
    }
    let _ = app.emit("downloads-changed", ());
    let app_thread = app.clone();
    let store_thread = store.clone();
    let pids_thread = pids.clone();
    let library_thread = library.clone();
    let paths_thread = paths.clone();
    std::thread::spawn(move || {
        run_job(
            app_thread,
            paths_thread,
            store_thread,
            pids_thread,
            library_thread,
            job,
            transcript_options,
        );
    });
    Ok(id)
}

fn run_job(
    app: AppHandle,
    paths: AppPaths,
    store: Arc<Mutex<DownloadStore>>,
    pids: Arc<Mutex<HashMap<String, u32>>>,
    library: Arc<Mutex<Library>>,
    job: DownloadJob,
    transcript_options: TranscriptOptions,
) {
    let id = job.id.clone();
    let folder = {
        let state = app.state::<AppState>();
        let settings = state.settings.lock().ok();
        match settings {
            Some(settings) => {
                let custom = settings
                    .download_folder()
                    .map(|p| p.to_string_lossy().to_string());
                state.paths.download_folder(custom.as_deref())
            }
            None => paths.downloads.clone(),
        }
    };
    let _ = std::fs::create_dir_all(&folder);
    let ffmpeg_dir = crate::tools::ffmpeg(&app).and_then(|p| p.parent().map(Path::to_path_buf));
    let args = arguments(&job, &folder, ffmpeg_dir.as_deref());
    let mut command = command(&ytdlp_path(&paths));
    command
        .args(&args)
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped());
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(error) => {
            fail(&app, &store, &id, error.to_string());
            return;
        }
    };
    if let Ok(mut map) = pids.lock() {
        map.insert(id.clone(), child.id());
    }
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let stderr_reader = stderr.map(|stderr| {
        std::thread::spawn(move || {
            let mut errors = Vec::new();
            let reader = BufReader::new(stderr);
            for line in reader.lines().map_while(Result::ok) {
                if line.starts_with("ERROR:") {
                    errors.push(line.trim_start_matches("ERROR:").trim().to_string());
                }
            }
            errors
        })
    });
    let mut errors: Vec<String> = Vec::new();
    if let Some(stdout) = stdout {
        let reader = BufReader::new(stdout);
        for line in reader.lines().map_while(Result::ok) {
            handle_line(&app, &store, &id, &line, &mut errors, &folder);
        }
    }
    if let Some(handle) = stderr_reader {
        if let Ok(stderr_errors) = handle.join() {
            errors.extend(stderr_errors);
        }
    }
    let status = child.wait().ok().and_then(|s| s.code()).unwrap_or(-1);
    if let Ok(mut map) = pids.lock() {
        map.remove(&id);
    }
    let cancelled = {
        let store = store.lock().ok();
        store
            .and_then(|store| store.get(&id).map(|j| j.status == "cancelled"))
            .unwrap_or(false)
    };
    let files = {
        let store = store.lock().ok();
        store
            .and_then(|store| store.get(&id).map(|j| j.files.clone()))
            .unwrap_or_default()
    };
    if cancelled {
        update(&app, &store, &id, |job| {
            job.status = "cancelled".into();
            job.stage = None;
            job.speed = None;
            job.eta = None;
        });
        return;
    }
    if status == 0 || !files.is_empty() {
        update(&app, &store, &id, |job| {
            job.status = "done".into();
            job.progress = 1.0;
            job.stage = None;
            job.speed = None;
            job.eta = None;
        });
        if job.options.transcribe {
            let paths: Vec<PathBuf> = files
                .iter()
                .map(PathBuf::from)
                .filter(|p| p.extension().and_then(|e| e.to_str()) != Some("srt"))
                .collect();
            if !paths.is_empty() {
                if let Ok(mut library) = library.lock() {
                    library.add(paths, None, transcript_options);
                }
                let _ = app.emit("library-changed", ());
                crate::pipeline::start_next(app.clone());
            }
        }
    } else {
        fail(
            &app,
            &store,
            &id,
            errors
                .last()
                .cloned()
                .unwrap_or_else(|| format!("yt-dlp завершился с ошибкой ({status})")),
        );
    }
}

fn handle_line(
    app: &AppHandle,
    store: &Arc<Mutex<DownloadStore>>,
    id: &str,
    line: &str,
    errors: &mut Vec<String>,
    folder: &Path,
) {
    if let Some(rest) = line.strip_prefix("MURMUR|") {
        let parts: Vec<&str> = rest.split('|').collect();
        let percent = parts
            .first()
            .map(|p| p.trim().trim_end_matches('%'))
            .and_then(|p| p.parse::<f64>().ok())
            .unwrap_or(0.0);
        update(app, store, id, |job| {
            job.status = "downloading".into();
            job.progress = (percent / 100.0).clamp(0.0, 1.0);
            job.speed = parts
                .get(1)
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty() && s != "NA");
            job.eta = parts
                .get(2)
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty() && s != "NA");
            job.stage = None;
        });
    } else if let Some(path) = line.strip_prefix("MURMURFILE|") {
        let path = path.trim();
        if !path.is_empty() {
            update(app, store, id, |job| {
                if !job.files.iter().any(|f| f == path) {
                    job.files.push(path.to_string());
                }
            });
        }
    } else if line.starts_with("[Merger]")
        || line.starts_with("[ExtractAudio]")
        || line.starts_with("[EmbedThumbnail]")
        || line.starts_with("[Metadata]")
    {
        update(app, store, id, |job| {
            job.status = "processing".into();
            job.stage = Some(if line.starts_with("[Merger]") {
                "Склейка видео и звука…".into()
            } else if line.starts_with("[ExtractAudio]") {
                "Конвертация звука…".into()
            } else {
                "Обложка и метаданные…".into()
            });
        });
    } else if line.starts_with("[download] Downloading item") {
        update(app, store, id, |job| {
            job.stage = Some(line.replace("[download] Downloading item", "Видео"))
        });
    } else if line.starts_with("ERROR:") {
        errors.push(line.trim_start_matches("ERROR:").trim().to_string());
    }
    let _ = folder;
}

fn update(
    app: &AppHandle,
    store: &Arc<Mutex<DownloadStore>>,
    id: &str,
    change: impl FnOnce(&mut DownloadJob),
) {
    if let Ok(mut store) = store.lock() {
        if let Some(job) = store.get_mut(id) {
            change(job);
            store.save();
        }
    }
    let _ = app.emit("downloads-changed", ());
}

fn fail(app: &AppHandle, store: &Arc<Mutex<DownloadStore>>, id: &str, message: String) {
    update(app, store, id, |job| {
        job.status = "failed".into();
        job.error = Some(message.clone());
        job.stage = None;
        job.speed = None;
        job.eta = None;
    });
    let _ = app.emit(
        "toast",
        serde_json::json!({ "message": message, "kind": "error" }),
    );
}

pub fn kill_pid(pid: u32) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new("taskkill")
            .args(["/PID", &pid.to_string(), "/T", "/F"])
            .creation_flags(0x08000000)
            .status();
    }
    #[cfg(not(windows))]
    {
        let _ = std::process::Command::new("kill")
            .args(["-TERM", &pid.to_string()])
            .status();
    }
}
