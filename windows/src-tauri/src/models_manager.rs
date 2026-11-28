use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};

use anyhow::{bail, Result};

use crate::models::{ModelCatalog, WhisperModel};
use crate::paths::AppPaths;
use crate::tools::download_file_blocking;

pub fn installed_paths(paths: &AppPaths, id: &str) -> Vec<PathBuf> {
    let Some(file) = ModelCatalog::file(id) else {
        return Vec::new();
    };
    vec![paths.models.join(file), paths.legacy_models.join(file)]
}

pub fn installed_path(paths: &AppPaths, id: &str) -> Option<PathBuf> {
    installed_paths(paths, id).into_iter().find(|p| p.is_file())
}

pub fn list(paths: &AppPaths) -> Vec<WhisperModel> {
    ModelCatalog::all()
        .into_iter()
        .map(
            |(id, name, file, size_mb, speed, quality, note)| WhisperModel {
                id: id.to_string(),
                name: name.to_string(),
                file: file.to_string(),
                size_mb,
                speed,
                quality,
                note: note.to_string(),
                installed: installed_path(paths, id).is_some(),
            },
        )
        .collect()
}

pub fn download(
    paths: &AppPaths,
    id: &str,
    cancel: &AtomicBool,
    mut progress: impl FnMut(f64),
) -> Result<PathBuf> {
    let Some((_, _, file, _, _, _, _)) = ModelCatalog::model(id) else {
        bail!("Неизвестная модель: {id}");
    };
    let destination = paths.models.join(file);
    if destination.is_file() {
        progress(1.0);
        return Ok(destination);
    }
    crate::logging::write(
        "model",
        format!("download start {id} -> {}", destination.display()),
    );
    let mut urls = vec![ModelCatalog::url(file)];
    if let Some(fallback) = ModelCatalog::fallback_url(file) {
        urls.push(fallback);
    }
    let mut last_error: Option<String> = None;
    for (index, url) in urls.iter().enumerate() {
        crate::logging::write("model", format!("attempt {} {url}", index + 1));
        let mut last_milestone = -1i32;
        let mut on_progress = |value: f64| {
            let milestone = (value * 10.0).floor() as i32;
            if milestone > last_milestone {
                last_milestone = milestone;
                crate::logging::write("model", format!("progress {:.1}%", value * 100.0));
            }
            progress(value);
        };
        match download_file_blocking(url, &destination, Some(&mut on_progress), Some(cancel)) {
            Ok(()) => {
                crate::logging::write("model", format!("download done {}", destination.display()));
                progress(1.0);
                return Ok(destination);
            }
            Err(error) => {
                crate::logging::write("model", format!("attempt failed: {error:#}"));
                if cancel.load(Ordering::SeqCst) {
                    bail!("cancelled");
                }
                last_error = Some(error.to_string());
            }
        }
    }
    if !destination.is_file() {
        bail!(
            "Не удалось скачать модель. Проверьте интернет и повторите, либо скачайте файл вручную:\n{}\nи положите его в папку {}.\nОшибка: {}",
            urls.first().cloned().unwrap_or_default(),
            paths.models.display(),
            last_error.unwrap_or_default()
        );
    }
    progress(1.0);
    Ok(destination)
}

pub fn delete(paths: &AppPaths, id: &str) -> Result<()> {
    let mut removed = false;
    for path in installed_paths(paths, id) {
        if path.is_file() {
            std::fs::remove_file(&path)?;
            removed = true;
        }
    }
    if !removed {
        bail!("Модель не найдена.");
    }
    Ok(())
}
