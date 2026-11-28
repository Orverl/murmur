use std::path::{Path, PathBuf};

use anyhow::{anyhow, bail, Result};
use mediapipe::{FaceDetector, Image, ModelSource};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Manager};

use crate::state::AppState;
use crate::tools::{command, download_file_blocking, ffmpeg};

const MODEL_URL: &str = "https://storage.googleapis.com/mediapipe-models/face_detector/blaze_face_short_range/float16/1/blaze_face_short_range.tflite";

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CropKey {
    pub t: f64,
    pub x: f64,
    pub cut: bool,
}

pub fn model_path(app: &AppHandle) -> PathBuf {
    app.state::<AppState>()
        .paths
        .models
        .join("blaze_face_short_range.tflite")
}

pub fn ensure_model(app: &AppHandle) -> Result<PathBuf> {
    let path = model_path(app);
    if path.is_file() {
        return Ok(path);
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    download_file_blocking(MODEL_URL, &path, None, None)?;
    if !path.is_file() {
        bail!("Не удалось скачать модель поиска лиц.");
    }
    Ok(path)
}

/// Samples the video, tracks the largest face and returns a calm 9:16 crop path.
/// Returns None when no face was found; the renderer then falls back to the manual crop.
pub fn plan(
    app: &AppHandle,
    source: &Path,
    start: f64,
    end: f64,
    width: u32,
    height: u32,
) -> Option<Vec<CropKey>> {
    plan_inner(app, source, start, end, width, height)
        .ok()
        .flatten()
}

fn plan_inner(
    app: &AppHandle,
    source: &Path,
    start: f64,
    end: f64,
    width: u32,
    height: u32,
) -> Result<Option<Vec<CropKey>>> {
    if width == 0 || height == 0 {
        return Ok(None);
    }
    let window = (9.0 / 16.0) / (width as f64 / height as f64);
    if window >= 0.98 {
        return Ok(Some(vec![CropKey {
            t: 0.0,
            x: 0.5,
            cut: false,
        }]));
    }
    let model = ensure_model(app)?;
    let ffmpeg_path = ffmpeg(app).ok_or_else(|| anyhow!("Не найден ffmpeg."))?;
    let temp = std::env::temp_dir().join(format!("murmur-faces-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&temp)?;
    let duration = (end - start).max(0.5);
    let pattern = temp.join("frame_%05d.jpg");
    let result = command(&ffmpeg_path)
        .args([
            "-y",
            "-v",
            "error",
            "-nostdin",
            "-ss",
            &format!("{start:.3}"),
            "-t",
            &format!("{duration:.3}"),
        ])
        .arg("-i")
        .arg(source)
        .args(["-vf", "fps=2,scale=640:-2", "-q:v", "3"])
        .arg(&pattern)
        .output();
    if let Ok(output) = result {
        if !output.status.success() {
            let _ = std::fs::remove_dir_all(&temp);
            return Ok(None);
        }
    } else {
        let _ = std::fs::remove_dir_all(&temp);
        return Ok(None);
    }

    let mut frames: Vec<PathBuf> = std::fs::read_dir(&temp)?
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.extension().and_then(|e| e.to_str()) == Some("jpg"))
        .collect();
    frames.sort();
    if frames.is_empty() {
        let _ = std::fs::remove_dir_all(&temp);
        return Ok(None);
    }

    let mut detector = FaceDetector::builder(ModelSource::path(model))
        .build()
        .map_err(|e| anyhow!("MediaPipe: {e}"))?;
    let mut targets: Vec<(f64, Option<f64>)> = Vec::new();
    for (index, path) in frames.iter().enumerate() {
        let t = index as f64 / 2.0;
        let Ok(image) = Image::from_file(path) else {
            continue;
        };
        let size = image.size();
        let Ok(faces) = detector.detect(&image) else {
            continue;
        };
        let best = faces
            .iter()
            .filter(|face| face.bounding_box.width() > 4 && face.bounding_box.height() > 4)
            .max_by_key(|face| face.bounding_box.width() * face.bounding_box.height());
        let target = best.map(|face| {
            let cx = (face.bounding_box.left() + face.bounding_box.right()) as f64 / 2.0;
            (cx / size.width.max(1) as f64).clamp(0.0, 1.0)
        });
        targets.push((t, target));
    }
    let _ = std::fs::remove_dir_all(&temp);
    if targets.iter().all(|(_, target)| target.is_none()) {
        return Ok(None);
    }

    // Hold the last face for a few seconds when it disappears (a hand in front, a cutaway).
    let mut filled: Vec<(f64, Option<f64>)> = Vec::new();
    let mut last: Option<(f64, f64)> = None;
    for (t, target) in targets {
        if let Some(x) = target {
            last = Some((x, t));
            filled.push((t, Some(x)));
        } else if let Some((x, seen)) = last {
            if t - seen < 4.0 {
                filled.push((t, Some(x)));
            } else {
                filled.push((t, None));
            }
        } else {
            filled.push((t, None));
        }
    }

    let dead_zone = 0.12 * window / (1.0 - window).max(0.01) + 0.04;
    let mut keys: Vec<CropKey> = Vec::new();
    let mut position: Option<f64> = None;
    let mut pending: Vec<f64> = Vec::new();
    for (t, target) in filled {
        let Some(cx) = target else { continue };
        let want = ((cx - window / 2.0) / (1.0 - window)).clamp(0.0, 1.0);
        let Some(pos) = position else {
            position = Some(want);
            keys.push(CropKey {
                t: 0.0,
                x: want,
                cut: false,
            });
            continue;
        };
        pending.push(want);
        if pending.len() > 4 {
            pending.remove(0);
        }
        let avg = pending.iter().sum::<f64>() / pending.len() as f64;
        if (avg - pos).abs() > dead_zone {
            keys.push(CropKey {
                t,
                x: avg,
                cut: false,
            });
            position = Some(avg);
        }
    }
    if keys.is_empty() {
        return Ok(None);
    }
    // Pans should glide rather than jump: at least 1.2 s each.
    let mut eased: Vec<CropKey> = vec![keys[0].clone()];
    for key in keys.into_iter().skip(1) {
        if let Some(previous) = eased.last() {
            if key.t - previous.t < 1.2 {
                eased.push(CropKey {
                    t: previous.t + 1.2,
                    x: key.x,
                    cut: false,
                });
            } else {
                eased.push(key);
            }
        }
    }
    Ok(Some(eased))
}

/// FFmpeg expression for the crop position (0..1) over clip time.
pub fn crop_expression(keys: &[CropKey], fallback: f64) -> String {
    let Some(first) = keys.first() else {
        return format!("{fallback:.4}");
    };
    let mut expression = format!("{:.4}", first.x);
    let mut previous = first.x;
    for key in keys.iter().skip(1) {
        let delta = key.x - previous;
        if key.cut {
            expression = format!("({expression}+{delta:.4}*gte(t,{:.3}))", key.t);
        } else {
            let from = keys
                .iter()
                .take_while(|candidate| candidate.t < key.t)
                .last()
                .map(|candidate| candidate.t)
                .unwrap_or(0.0);
            let span = (key.t - from).max(0.05);
            let p = format!("clip((t-{from:.3})/{span:.3},0,1)");
            expression = format!("({expression}+{delta:.4}*{p}*{p}*(3-2*{p}))");
        }
        previous = key.x;
    }
    expression
}
