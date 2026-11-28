use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use anyhow::{anyhow, bail, Context, Result};
use bzip2::read::BzDecoder;
use sherpa_onnx::{
    FastClusteringConfig, OfflineSpeakerDiarization, OfflineSpeakerDiarizationConfig,
    OfflineSpeakerSegmentationModelConfig, OfflineSpeakerSegmentationPyannoteModelConfig,
    SpeakerEmbeddingExtractorConfig,
};
use tauri::AppHandle;

use crate::models::{new_id, Segment};
use crate::paths::AppPaths;
use crate::tools::download_file_blocking;

const SEGMENTATION_URL: &str = "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2";
const EMBEDDING_URL: &str = "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx";
const SEGMENTATION_DIR: &str = "sherpa-onnx-pyannote-segmentation-3-0";

#[derive(Clone, Debug)]
pub struct SpeakerTurn {
    pub start: f64,
    pub end: f64,
    pub speaker: i32,
}

pub fn segmentation_model_path(paths: &AppPaths) -> PathBuf {
    paths
        .diarization_models
        .join(SEGMENTATION_DIR)
        .join("model.onnx")
}

pub fn embedding_model_path(paths: &AppPaths) -> PathBuf {
    paths.diarization_models.join("campplus.onnx")
}

pub fn models_ready(paths: &AppPaths) -> bool {
    segmentation_model_path(paths).is_file() && embedding_model_path(paths).is_file()
}

pub fn ensure_models(
    paths: &AppPaths,
    cancel: Option<&AtomicBool>,
    mut progress: impl FnMut(f64),
) -> Result<()> {
    if models_ready(paths) {
        progress(1.0);
        return Ok(());
    }
    std::fs::create_dir_all(&paths.diarization_models)?;
    let seg = segmentation_model_path(paths);
    if !seg.is_file() {
        let archive = paths
            .diarization_models
            .join("pyannote-segmentation-3-0.tar.bz2");
        download_file_blocking(
            SEGMENTATION_URL,
            &archive,
            Some(&mut |p| progress(p * 0.75)),
            cancel,
        )?;
        extract_model(&archive, &seg)?;
        let _ = std::fs::remove_file(&archive);
    }
    progress(0.8);
    let emb = embedding_model_path(paths);
    if !emb.is_file() {
        download_file_blocking(
            EMBEDDING_URL,
            &emb,
            Some(&mut |p| progress(0.8 + p * 0.18)),
            cancel,
        )?;
    }
    if !models_ready(paths) {
        bail!("Не удалось подготовить модели диаризации.");
    }
    progress(1.0);
    Ok(())
}

fn extract_model(archive: &Path, destination: &Path) -> Result<()> {
    let file = std::fs::File::open(archive)?;
    let decoder = BzDecoder::new(file);
    let mut tar = tar::Archive::new(decoder);
    if let Some(parent) = destination.parent() {
        std::fs::create_dir_all(parent)?;
    }
    for entry in tar.entries()? {
        let mut entry = entry?;
        let path = entry.path()?.to_path_buf();
        if path.file_name().and_then(|n| n.to_str()) == Some("model.onnx") {
            entry.unpack(destination)?;
            return Ok(());
        }
    }
    bail!("В архиве модели не найден model.onnx")
}

pub fn diarize(
    paths: &AppPaths,
    samples: &[f32],
    speaker_count: i32,
    cancel: Option<&AtomicBool>,
    mut progress: impl FnMut(f64),
) -> Result<Vec<SpeakerTurn>> {
    ensure_models(paths, cancel, &mut progress)?;
    if let Some(flag) = cancel {
        if flag.load(Ordering::SeqCst) {
            bail!("cancelled");
        }
    }
    let config = OfflineSpeakerDiarizationConfig {
        segmentation: OfflineSpeakerSegmentationModelConfig {
            pyannote: OfflineSpeakerSegmentationPyannoteModelConfig {
                model: Some(segmentation_model_path(paths).to_string_lossy().to_string()),
                window_shift_ratio: 0.1,
            },
            ..Default::default()
        },
        embedding: SpeakerEmbeddingExtractorConfig {
            model: Some(embedding_model_path(paths).to_string_lossy().to_string()),
            ..Default::default()
        },
        clustering: FastClusteringConfig {
            num_clusters: if speaker_count > 0 { speaker_count } else { -1 },
            threshold: 0.5,
            ..Default::default()
        },
        ..Default::default()
    };
    let diarizer = OfflineSpeakerDiarization::create(&config)
        .ok_or_else(|| anyhow!("Не удалось инициализировать диаризацию."))?;
    if diarizer.sample_rate() != 16000 {
        bail!("Модель диаризации ожидает 16 кГц.");
    }
    let result = diarizer
        .process(samples)
        .ok_or_else(|| anyhow!("Не удалось разделить запись по спикерам."))?;
    let mut turns: Vec<SpeakerTurn> = result
        .sort_by_start_time()
        .into_iter()
        .map(|s| SpeakerTurn {
            start: s.start as f64,
            end: s.end as f64,
            speaker: s.speaker,
        })
        .collect();
    // Speaker ids from sherpa are arbitrary; number them by first appearance.
    let mut map = std::collections::HashMap::new();
    for turn in &mut turns {
        let next = map.len() as i32;
        let index = *map.entry(turn.speaker).or_insert(next);
        turn.speaker = index;
    }
    progress(1.0);
    Ok(turns)
}

pub fn assign_speakers(segments: Vec<Segment>, turns: &[SpeakerTurn]) -> Vec<Segment> {
    if turns.is_empty() {
        return segments;
    }
    fn speaker_at(turns: &[SpeakerTurn], start: f64, end: f64) -> Option<i32> {
        let end = end.max(start + 0.01);
        let mut best: Option<(f64, i32)> = None;
        for turn in turns {
            if turn.end > start && turn.start < end {
                let overlap = turn.end.min(end) - turn.start.max(start);
                if best.map(|(b, _)| overlap > b).unwrap_or(true) {
                    best = Some((overlap, turn.speaker));
                }
            }
        }
        if let Some((_, speaker)) = best {
            return Some(speaker);
        }
        let mid = (start + end) / 2.0;
        let nearest = turns.iter().min_by(|a, b| {
            distance(a, mid)
                .partial_cmp(&distance(b, mid))
                .unwrap_or(std::cmp::Ordering::Equal)
        })?;
        (distance(nearest, mid) < 1.0).then_some(nearest.speaker)
    }
    fn distance(turn: &SpeakerTurn, time: f64) -> f64 {
        if time < turn.start {
            turn.start - time
        } else if time > turn.end {
            time - turn.end
        } else {
            0.0
        }
    }
    fn smooth(labels: &mut [Option<i32>]) {
        if labels.len() <= 3 {
            return;
        }
        let mut i = 0;
        while i < labels.len() {
            let mut j = i;
            while j < labels.len() && labels[j] == labels[i] {
                j += 1;
            }
            if j - i < 3 {
                let replacement = if i > 0 {
                    labels[i - 1]
                } else if j < labels.len() {
                    labels[j]
                } else {
                    labels[i]
                };
                for label in &mut labels[i..j] {
                    *label = replacement;
                }
            }
            i = j;
        }
    }

    let mut out = Vec::new();
    let mut last_speaker: Option<i32> = None;
    for segment in segments {
        let Some(words) = segment.words.clone() else {
            let speaker = speaker_at(turns, segment.start, segment.end).or(last_speaker);
            last_speaker = speaker;
            let mut copy = segment;
            copy.speaker = speaker;
            out.push(copy);
            continue;
        };
        if words.is_empty() {
            let speaker = speaker_at(turns, segment.start, segment.end).or(last_speaker);
            last_speaker = speaker;
            let mut copy = segment;
            copy.speaker = speaker;
            out.push(copy);
            continue;
        }
        let mut labels: Vec<Option<i32>> = words
            .iter()
            .map(|w| speaker_at(turns, w.start, w.end))
            .collect();
        for i in 0..labels.len() {
            if labels[i].is_none() {
                labels[i] = if i > 0 { labels[i - 1] } else { last_speaker };
            }
        }
        smooth(&mut labels);
        let mut start = 0usize;
        let mut i = 1usize;
        while i <= words.len() {
            if i == words.len() || labels[i] != labels[start] {
                let chunk = &words[start..i];
                if let (Some(first), Some(last)) = (chunk.first(), chunk.last()) {
                    let text = chunk
                        .iter()
                        .map(|w| w.text.as_str())
                        .collect::<Vec<_>>()
                        .join("")
                        .trim()
                        .to_string();
                    out.push(Segment {
                        id: new_id(),
                        start: first.start,
                        end: last.end,
                        text,
                        words: Some(chunk.to_vec()),
                        speaker: labels[start],
                        translation: None,
                    });
                }
                start = i;
            }
            i += 1;
        }
        last_speaker = labels.last().copied().flatten().or(last_speaker);
    }
    renumber(out)
}

fn renumber(segments: Vec<Segment>) -> Vec<Segment> {
    let mut map: std::collections::HashMap<i32, i32> = std::collections::HashMap::new();
    segments
        .into_iter()
        .map(|mut s| {
            if let Some(speaker) = s.speaker {
                let next = map.len() as i32;
                let index = *map.entry(speaker).or_insert(next);
                s.speaker = Some(index);
            }
            s
        })
        .collect()
}

pub fn assign_call_speakers(segments: Vec<Segment>, mic: &[f32], system: &[f32]) -> Vec<Segment> {
    fn energy(samples: &[f32], start: f64, end: f64) -> f32 {
        let i0 = (start.max(0.0) * 16000.0) as usize;
        let i1 = ((end.max(start) * 16000.0) as usize).min(samples.len());
        if i1 <= i0 {
            return 0.0;
        }
        let mut sum = 0.0f64;
        let mut count = 0usize;
        let mut i = i0;
        while i < i1 {
            sum += (samples[i] as f64) * (samples[i] as f64);
            count += 1;
            i += 4;
        }
        if count == 0 {
            0.0
        } else {
            (sum / count as f64) as f32
        }
    }
    segments
        .into_iter()
        .map(|mut segment| {
            let me = energy(mic, segment.start, segment.end);
            let them = energy(system, segment.start, segment.end);
            segment.speaker = if me > them * 2.0 {
                Some(0)
            } else {
                Some(segment.speaker.unwrap_or(0) + 1)
            };
            segment
        })
        .collect()
}

pub fn download_with_progress(
    url: &str,
    destination: &Path,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(f64),
) -> Result<()> {
    download_file_blocking(url, destination, Some(progress), Some(cancel))
}
