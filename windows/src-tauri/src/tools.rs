use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use anyhow::{anyhow, bail, Context, Result};
use sha2::{Digest, Sha256};
use tauri::{AppHandle, Manager};

use crate::paths::AppPaths;

pub const YTDLP_BASE: &str = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/";

#[cfg(windows)]
pub const CREATE_NO_WINDOW: u32 = 0x08000000;
#[cfg(not(windows))]
pub const CREATE_NO_WINDOW: u32 = 0;

pub fn resource_bin(app: &AppHandle) -> Option<PathBuf> {
    let dir = app.path().resource_dir().ok()?;
    Some(dir.join("bin"))
}

fn candidate_dirs(app: &AppHandle) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(dir) = resource_bin(app) {
        dirs.push(dir);
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(parent) = exe.parent() {
            dirs.push(parent.join("bin"));
            dirs.push(parent.to_path_buf());
        }
    }
    dirs.push(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("bin"));
    dirs
}

fn find_tool(app: &AppHandle, name: &str) -> Option<PathBuf> {
    let exe = if cfg!(windows) {
        format!("{name}.exe")
    } else {
        name.to_string()
    };
    for dir in candidate_dirs(app) {
        let candidate = dir.join(&exe);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    // PATH
    if let Ok(path) = std::env::var("PATH") {
        for dir in std::env::split_paths(&path) {
            let candidate = dir.join(&exe);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    // Homebrew, the usual dev fallback on macOS.
    for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
        let candidate = Path::new(dir).join(&exe);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

pub fn ffmpeg(app: &AppHandle) -> Option<PathBuf> {
    find_tool(app, "ffmpeg")
}

pub fn ffprobe(app: &AppHandle) -> Option<PathBuf> {
    find_tool(app, "ffprobe")
}

pub fn require_ffmpeg(app: &AppHandle) -> Result<PathBuf> {
    ffmpeg(app).ok_or_else(|| {
        anyhow!("Не найден ffmpeg. Переустановите Murmur или положите ffmpeg.exe в папку bin.")
    })
}

pub fn require_ffprobe(app: &AppHandle) -> Result<PathBuf> {
    ffprobe(app).ok_or_else(|| {
        anyhow!("Не найден ffprobe. Переустановите Murmur или положите ffprobe.exe в папку bin.")
    })
}

pub fn command(path: &Path) -> Command {
    let mut cmd = Command::new(path);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    cmd.stdin(Stdio::null());
    cmd
}

pub fn run_capture(path: &Path, args: &[&str]) -> Result<std::process::Output> {
    let mut cmd = command(path);
    cmd.args(args).stdout(Stdio::piped()).stderr(Stdio::piped());
    cmd.output()
        .with_context(|| format!("запустить {}", path.display()))
}

pub fn ffmpeg_available(app: &AppHandle) -> bool {
    ffmpeg(app).is_some()
}

pub fn ffmpeg_version(app: &AppHandle) -> Option<String> {
    let path = ffmpeg(app)?;
    let output = run_capture(&path, &["-version"]).ok()?;
    if !output.status.success() {
        return None;
    }
    String::from_utf8_lossy(&output.stdout)
        .lines()
        .next()
        .map(str::to_string)
}

pub fn ytdlp_path(paths: &AppPaths) -> PathBuf {
    if cfg!(windows) {
        paths.tools.join("yt-dlp.exe")
    } else {
        paths.tools.join("yt-dlp_macos")
    }
}

pub fn ytdlp_installed(paths: &AppPaths) -> bool {
    let p = ytdlp_path(paths);
    p.is_file()
}

pub fn ytdlp_version(paths: &AppPaths) -> Option<String> {
    if !ytdlp_installed(paths) {
        return None;
    }
    let output = run_capture(&ytdlp_path(paths), &["--version"]).ok()?;
    if !output.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&output.stdout).trim().to_string())
}

pub fn sha256_file(path: &Path) -> Result<String> {
    let mut file = std::fs::File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = [0u8; 1024 * 256];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(format!("{:x}", hasher.finalize()))
}

pub fn download_file_blocking(
    url: &str,
    destination: &Path,
    mut progress: Option<&mut dyn FnMut(f64)>,
    cancel: Option<&AtomicBool>,
) -> Result<()> {
    if let Some(parent) = destination.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let client = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(20))
        .timeout(Duration::from_secs(60 * 30))
        .user_agent("Murmur/0.1")
        .build()?;
    let mut response = client.get(url).send()?.error_for_status()?;
    let total = response.content_length().unwrap_or(0);
    let tmp = destination.with_extension(format!(
        "{}.download",
        destination
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("bin")
    ));
    let mut file = std::fs::File::create(&tmp)?;
    let mut written: u64 = 0;
    let mut buffer = vec![0u8; 1024 * 256];
    loop {
        if let Some(flag) = cancel {
            if flag.load(Ordering::SeqCst) {
                let _ = std::fs::remove_file(&tmp);
                bail!("cancelled");
            }
        }
        let read = response.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        file.write_all(&buffer[..read])?;
        written += read as u64;
        if let Some(callback) = progress.as_mut() {
            if total > 0 {
                (**callback)((written as f64 / total as f64).clamp(0.0, 1.0));
            }
        }
    }
    file.flush()?;
    drop(file);
    if total > 0 && written < total {
        let _ = std::fs::remove_file(&tmp);
        bail!("Загрузка прервана: получено {} из {} байт", written, total);
    }
    std::fs::rename(&tmp, destination)?;
    Ok(())
}

pub fn install_ytdlp(
    paths: &AppPaths,
    progress: Option<&mut dyn FnMut(f64)>,
    cancel: Option<&AtomicBool>,
) -> Result<PathBuf> {
    let name = if cfg!(windows) {
        "yt-dlp.exe"
    } else {
        "yt-dlp_macos"
    };
    let client = reqwest::blocking::Client::builder()
        .timeout(Duration::from_secs(120))
        .user_agent("Murmur/0.1")
        .build()?;
    let sums = client
        .get(format!("{}{}", YTDLP_BASE, "SHA2-256SUMS"))
        .send()?
        .error_for_status()?
        .text()?;
    let expected = sums
        .lines()
        .find_map(|line| {
            let mut parts = line.split_whitespace();
            let hash = parts.next()?;
            let file = parts.next()?;
            (file == name).then(|| hash.to_lowercase())
        })
        .ok_or_else(|| anyhow!("Не удалось получить контрольную сумму релиза yt-dlp."))?;

    let target = ytdlp_path(paths);
    let tmp = target.with_extension("download");
    download_file_blocking(&format!("{}{}", YTDLP_BASE, name), &tmp, progress, cancel)?;
    let hash = sha256_file(&tmp)?;
    if hash != expected {
        let _ = std::fs::remove_file(&tmp);
        bail!("Контрольная сумма yt-dlp не совпала — файл не установлен.");
    }
    if target.exists() {
        let _ = std::fs::remove_file(&target);
    }
    std::fs::rename(&tmp, &target)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o755));
    }
    Ok(target)
}

pub fn ollama_binary() -> Option<PathBuf> {
    if let Ok(path) = std::env::var("PATH") {
        for dir in std::env::split_paths(&path) {
            let candidate = dir.join(if cfg!(windows) {
                "ollama.exe"
            } else {
                "ollama"
            });
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    if cfg!(windows) {
        let candidates = [
            dirs::data_local_dir().map(|p| p.join("Programs").join("Ollama").join("ollama.exe")),
            std::env::var_os("ProgramFiles")
                .map(|p| PathBuf::from(p).join("Ollama").join("ollama.exe")),
            std::env::var_os("ProgramFiles(x86)")
                .map(|p| PathBuf::from(p).join("Ollama").join("ollama.exe")),
        ];
        for candidate in candidates.into_iter().flatten() {
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    } else {
        for candidate in [
            "/opt/homebrew/bin/ollama",
            "/usr/local/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama",
        ] {
            let path = PathBuf::from(candidate);
            if path.is_file() {
                return Some(path);
            }
        }
    }
    None
}
