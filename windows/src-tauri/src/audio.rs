use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Stdio;

use anyhow::{anyhow, bail, Context, Result};
use serde_json::Value;
use tauri::AppHandle;

use crate::paths::AppPaths;
use crate::tools::{command, ffprobe, require_ffmpeg};

#[derive(Clone, Debug, Default)]
pub struct MediaProbe {
    pub duration: f64,
    pub has_video: bool,
    pub has_audio: bool,
    pub width: u32,
    pub height: u32,
}

pub fn probe(app: &AppHandle, path: &Path) -> Result<MediaProbe> {
    let ffprobe = ffprobe(app).ok_or_else(|| anyhow!("Не найден ffprobe."))?;
    let output = command(&ffprobe)
        .args([
            "-v",
            "error",
            "-print_format",
            "json",
            "-show_format",
            "-show_streams",
        ])
        .arg(path)
        .output()
        .with_context(|| format!("ffprobe {}", path.display()))?;
    if !output.status.success() {
        bail!(
            "Не удалось прочитать файл: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        );
    }
    let json: Value = serde_json::from_slice(&output.stdout)?;
    let duration = json
        .get("format")
        .and_then(|f| f.get("duration"))
        .and_then(Value::as_str)
        .and_then(|s| s.parse::<f64>().ok())
        .unwrap_or(0.0);
    let mut has_video = false;
    let mut has_audio = false;
    let mut width = 0;
    let mut height = 0;
    if let Some(streams) = json.get("streams").and_then(Value::as_array) {
        for stream in streams {
            match stream.get("codec_type").and_then(Value::as_str) {
                Some("video") => {
                    has_video = true;
                    width = stream.get("width").and_then(Value::as_u64).unwrap_or(0) as u32;
                    height = stream.get("height").and_then(Value::as_u64).unwrap_or(0) as u32;
                }
                Some("audio") => has_audio = true,
                _ => {}
            }
        }
    }
    if !has_audio {
        bail!("В файле нет звуковой дорожки.");
    }
    Ok(MediaProbe {
        duration,
        has_video,
        has_audio,
        width,
        height,
    })
}

pub fn decode_mono(
    app: &AppHandle,
    path: &Path,
    sample_rate: u32,
    range: Option<(f64, f64)>,
) -> Result<Vec<f32>> {
    let ffmpeg = require_ffmpeg(app)?;
    let mut cmd = command(&ffmpeg);
    cmd.arg("-v").arg("error").arg("-nostdin");
    if let Some((start, end)) = range {
        cmd.arg("-ss").arg(format!("{:.3}", start.max(0.0)));
        cmd.arg("-t").arg(format!("{:.3}", (end - start).max(0.1)));
    }
    cmd.arg("-i")
        .arg(path)
        .args(["-vn", "-ac", "1", "-ar"])
        .arg(sample_rate.to_string())
        .args(["-f", "f32le", "-"]);
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = cmd
        .spawn()
        .with_context(|| format!("запустить ffmpeg для {}", path.display()))?;
    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow!("ffmpeg stdout"))?;
    // Drain stderr in parallel. If ffmpeg writes more than a pipe buffer while
    // we are reading stdout, it blocks and the whole pipeline stays at 0%.
    let stderr_reader = child.stderr.take().map(|mut stderr| {
        std::thread::spawn(move || {
            let mut buffer = Vec::new();
            let _ = stderr.read_to_end(&mut buffer);
            buffer
        })
    });
    let mut bytes = Vec::new();
    stdout.read_to_end(&mut bytes)?;
    let status = child.wait()?;
    let stderr = stderr_reader
        .and_then(|handle| handle.join().ok())
        .unwrap_or_default();
    if !status.success() {
        bail!(
            "Не удалось прочитать звук: {}",
            String::from_utf8_lossy(&stderr).trim()
        );
    }
    let mut samples = Vec::with_capacity(bytes.len() / 4);
    for chunk in bytes.chunks_exact(4) {
        samples.push(f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]));
    }
    Ok(samples)
}

pub fn peaks(
    app: &AppHandle,
    paths: &AppPaths,
    transcript_id: &str,
    source: &Path,
    bins: usize,
) -> Result<Vec<f32>> {
    let cache = paths.waveform_cache(transcript_id);
    if let Ok(bytes) = std::fs::read(&cache) {
        if bytes.len() == bins * 4 {
            let mut peaks = Vec::with_capacity(bins);
            for chunk in bytes.chunks_exact(4) {
                peaks.push(f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]));
            }
            return Ok(peaks);
        }
    }
    let samples = decode_mono(app, source, 8000, None)?;
    if samples.is_empty() {
        return Ok(vec![0.0; bins]);
    }
    let per_bin = (samples.len() / bins).max(1);
    let mut peaks = vec![0.0f32; bins];
    for (i, sample) in samples.iter().enumerate() {
        let bin = (i / per_bin).min(bins - 1);
        let value = sample.abs();
        if value > peaks[bin] {
            peaks[bin] = value;
        }
    }
    let top = peaks.iter().copied().fold(0.001f32, f32::max);
    for peak in &mut peaks {
        *peak = (*peak / top).sqrt();
    }
    let mut bytes = Vec::with_capacity(bins * 4);
    for peak in &peaks {
        bytes.extend_from_slice(&peak.to_le_bytes());
    }
    if let Some(parent) = cache.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let _ = std::fs::write(cache, bytes);
    Ok(peaks)
}

pub fn mix_tracks(app: &AppHandle, tracks: &[PathBuf], output: &Path) -> Result<()> {
    let ffmpeg = require_ffmpeg(app)?;
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let mut cmd = command(&ffmpeg);
    cmd.args(["-y", "-v", "error", "-nostdin"]);
    for track in tracks {
        cmd.arg("-i").arg(track);
    }
    match tracks.len() {
        0 => bail!("Нет дорожек для сохранения."),
        1 => {
            cmd.args(["-c:a", "aac", "-b:a", "192k"]);
        }
        _ => {
            let mut filter = String::new();
            for i in 0..tracks.len() {
                filter.push_str(&format!("[{}:a]volume=1[a{}];", i, i));
            }
            let inputs: String = (0..tracks.len()).map(|i| format!("[a{}]", i)).collect();
            filter.push_str(&format!(
                "{}amix=inputs={}:duration=longest:normalize=0",
                inputs,
                tracks.len()
            ));
            cmd.args(["-filter_complex", &filter, "-c:a", "aac", "-b:a", "192k"]);
        }
    }
    cmd.arg(output);
    let output_result = cmd.output()?;
    if !output_result.status.success() {
        bail!(
            "Не удалось свести дорожки: {}",
            String::from_utf8_lossy(&output_result.stderr).trim()
        );
    }
    Ok(())
}

pub fn duration_of(samples: &[f32], sample_rate: u32) -> f64 {
    samples.len() as f64 / sample_rate as f64
}
