use std::io::Write;
use std::path::PathBuf;

/// Append a line to `%APPDATA%\Murmur\murmur.log` (or the macOS/Linux
/// equivalent). The app must stay usable when the log cannot be written, so
/// every error is ignored on purpose.
pub fn write(scope: &str, message: impl AsRef<str>) {
    let path = log_path();
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    if let Ok(metadata) = std::fs::metadata(&path) {
        if metadata.len() > 4 * 1024 * 1024 {
            let old = path.with_extension("log.old");
            let _ = std::fs::remove_file(&old);
            let _ = std::fs::rename(&path, old);
        }
    }
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&path)
    {
        let _ = writeln!(
            file,
            "{} [{}] {}",
            chrono::Local::now().format("%Y-%m-%d %H:%M:%S%.3f"),
            scope,
            message.as_ref()
        );
    }
}

pub fn log_path() -> PathBuf {
    std::env::var_os("MURMUR_DATA_DIR")
        .map(PathBuf::from)
        .or_else(|| dirs::data_dir().map(|dir| dir.join("Murmur")))
        .unwrap_or_else(|| PathBuf::from("."))
        .join("murmur.log")
}
