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
    let url = ModelCatalog::url(file);
    download_file_blocking(&url, &destination, Some(&mut progress), Some(cancel))?;
    if cancel.load(Ordering::SeqCst) {
        bail!("cancelled");
    }
    if !destination.is_file() {
        bail!("Модель не скачалась.");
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
