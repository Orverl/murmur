use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use uuid::Uuid;

use crate::settings::Settings;

pub const STATUS_QUEUED: &str = "queued";
pub const STATUS_PREPARING: &str = "preparing";
pub const STATUS_TRANSCRIBING: &str = "transcribing";
pub const STATUS_DIARIZING: &str = "diarizing";
pub const STATUS_DONE: &str = "done";
pub const STATUS_FAILED: &str = "failed";
pub const STATUS_CANCELLED: &str = "cancelled";

pub fn new_id() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}

pub fn now_iso() -> String {
    chrono::Utc::now().format("%Y-%m-%dT%H:%M:%SZ").to_string()
}

pub fn status_is_active(status: &str) -> bool {
    matches!(
        status,
        STATUS_QUEUED | STATUS_PREPARING | STATUS_TRANSCRIBING | STATUS_DIARIZING
    )
}

#[derive(Clone, Debug, Serialize, Deserialize, Default, PartialEq)]
pub struct Word {
    pub text: String,
    pub start: f64,
    pub end: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Segment {
    #[serde(default = "new_id")]
    pub id: String,
    pub start: f64,
    pub end: f64,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub words: Option<Vec<Word>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub speaker: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub translation: Option<String>,
}

impl Segment {
    pub fn new(start: f64, end: f64, text: String, words: Option<Vec<Word>>) -> Self {
        Self {
            id: new_id(),
            start,
            end,
            text,
            words,
            speaker: None,
            translation: None,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
pub struct Chapter {
    pub start: f64,
    pub title: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct AdRange {
    pub start: f64,
    pub end: f64,
    pub reason: String,
    pub source: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Highlight {
    #[serde(default = "new_id")]
    pub id: String,
    pub start: f64,
    pub end: f64,
    pub title: String,
    pub hook: String,
    pub score: i32,
}

impl Highlight {
    pub fn new(start: f64, end: f64, title: String, hook: String, score: i32) -> Self {
        Self {
            id: new_id(),
            start,
            end,
            title,
            hook,
            score,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Analysis {
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub key_points: Vec<String>,
    #[serde(default)]
    pub action_items: Vec<String>,
    #[serde(default)]
    pub chapters: Vec<Chapter>,
    #[serde(default)]
    pub ads: Vec<AdRange>,
    #[serde(default)]
    pub highlights: Vec<Highlight>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TranscriptOptions {
    #[serde(rename = "modelID", default = "default_model_id")]
    pub model_id: String,
    #[serde(default = "default_language")]
    pub language: String,
    #[serde(default)]
    pub translate: bool,
    #[serde(default)]
    pub high_accuracy: bool,
    #[serde(default)]
    pub prompt: String,
    #[serde(default = "default_true")]
    pub diarize: bool,
    #[serde(default)]
    pub speaker_count: i32,
}

fn default_model_id() -> String {
    "large-v3-turbo-q5".into()
}

fn default_language() -> String {
    "auto".into()
}

fn default_true() -> bool {
    true
}

impl Default for TranscriptOptions {
    fn default() -> Self {
        Self {
            model_id: default_model_id(),
            language: default_language(),
            translate: false,
            high_accuracy: false,
            prompt: String::new(),
            diarize: true,
            speaker_count: 0,
        }
    }
}

impl TranscriptOptions {
    pub fn from_settings(settings: &Settings) -> Self {
        Self {
            model_id: settings.string("modelID", "large-v3-turbo"),
            language: settings.string("language", "auto"),
            translate: settings.bool("translate", false),
            high_accuracy: settings.bool("highAccuracy", false),
            prompt: settings.string("prompt", ""),
            diarize: settings.bool("diarize", true),
            speaker_count: settings.i64("speakerCount", 0) as i32,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Transcript {
    pub id: String,
    pub title: String,
    pub source_path: String,
    #[serde(default = "now_iso")]
    pub created_at: String,
    #[serde(default)]
    pub options: TranscriptOptions,
    #[serde(default = "default_status")]
    pub status: String,
    #[serde(default)]
    pub progress: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub started_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub processing_time: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration: Option<f64>,
    #[serde(default)]
    pub has_video: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detected_language: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error_message: Option<String>,
    #[serde(default)]
    pub segments: Vec<Segment>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub speaker_names: Option<BTreeMap<String, String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notice: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub analysis: Option<Analysis>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub analysis_progress: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub analysis_error: Option<String>,
    #[serde(default, rename = "adsCutStored")]
    pub ads_cut: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub translation_language: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub translation_progress: Option<f64>,
    #[serde(default)]
    pub favorite: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mic_track_path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub system_track_path: Option<String>,
}

fn default_status() -> String {
    STATUS_QUEUED.into()
}

impl Transcript {
    pub fn new(title: String, source_path: String, options: TranscriptOptions) -> Self {
        Self {
            id: new_id(),
            title,
            source_path,
            created_at: now_iso(),
            options,
            status: STATUS_QUEUED.into(),
            progress: 0.0,
            started_at: None,
            processing_time: None,
            duration: None,
            has_video: false,
            detected_language: None,
            error_message: None,
            segments: Vec::new(),
            summary: None,
            speaker_names: None,
            notice: None,
            analysis: None,
            analysis_progress: None,
            analysis_error: None,
            ads_cut: false,
            translation_language: None,
            translation_progress: None,
            favorite: false,
            mic_track_path: None,
            system_track_path: None,
        }
    }

    pub fn kind(&self) -> &'static str {
        if self.mic_track_path.is_some() || self.system_track_path.is_some() {
            "call"
        } else if self.has_video {
            "video"
        } else {
            "audio"
        }
    }

    pub fn is_active(&self) -> bool {
        status_is_active(&self.status)
    }

    pub fn plain_text(&self) -> String {
        self.segments
            .iter()
            .map(|s| s.text.as_str())
            .collect::<Vec<_>>()
            .join(" ")
    }

    pub fn speakers(&self) -> Vec<i32> {
        let set: BTreeSet<i32> = self.segments.iter().filter_map(|s| s.speaker).collect();
        set.into_iter().collect()
    }

    pub fn has_speakers(&self) -> bool {
        self.speakers().len() > 1
    }

    pub fn speaker_name(&self, index: i32) -> String {
        if let Some(names) = &self.speaker_names {
            if let Some(name) = names.get(&index.to_string()) {
                if !name.trim().is_empty() {
                    return name.clone();
                }
            }
        }
        format!("Спикер {}", index + 1)
    }

    pub fn is_ad(&self, segment: &Segment) -> bool {
        let Some(analysis) = &self.analysis else {
            return false;
        };
        let mid = (segment.start + segment.end) / 2.0;
        analysis
            .ads
            .iter()
            .any(|ad| mid >= ad.start && mid <= ad.end)
    }

    pub fn visible_segments(&self) -> Vec<Segment> {
        if !self.ads_cut {
            return self.segments.clone();
        }
        self.segments
            .iter()
            .filter(|s| !self.is_ad(s))
            .cloned()
            .collect()
    }

    pub fn turns(&self) -> Vec<(Option<i32>, Vec<Segment>)> {
        let mut result: Vec<(Option<i32>, Vec<Segment>)> = Vec::new();
        for seg in self.visible_segments() {
            if let Some((speaker, list)) = result.last_mut() {
                if self.has_speakers() && *speaker == seg.speaker {
                    list.push(seg);
                    continue;
                }
            }
            result.push((seg.speaker, vec![seg]));
        }
        result
    }

    pub fn dialog_text(&self) -> String {
        if !self.has_speakers() {
            return self.plain_text();
        }
        self.turns()
            .into_iter()
            .map(|(speaker, segments)| {
                let text = segments
                    .iter()
                    .map(|s| s.text.as_str())
                    .collect::<Vec<_>>()
                    .join(" ");
                match speaker {
                    Some(sp) => format!("{}: {}", self.speaker_name(sp), text),
                    None => text,
                }
            })
            .collect::<Vec<_>>()
            .join("\n\n")
    }

    pub fn speed_factor(&self) -> Option<f64> {
        match (self.duration, self.processing_time) {
            (Some(duration), Some(processing)) if processing > 0.0 => Some(duration / processing),
            _ => None,
        }
    }

    pub fn segment_at(&self, time: f64) -> Option<&Segment> {
        let mut found = None;
        for s in &self.segments {
            if s.start <= time + 0.05 {
                found = Some(s);
            } else {
                break;
            }
        }
        found
    }

    pub fn from_json(value: Value) -> serde_json::Result<Self> {
        let mut transcript: Self = serde_json::from_value(value)?;
        if transcript.is_active() {
            transcript.status = STATUS_CANCELLED.into();
            transcript.segments.clear();
            transcript.progress = 0.0;
        }
        Ok(transcript)
    }

    pub fn summary(&self) -> TranscriptSummary {
        TranscriptSummary {
            id: self.id.clone(),
            title: self.title.clone(),
            source_path: self.source_path.clone(),
            created_at: self.created_at.clone(),
            status: self.status.clone(),
            progress: self.progress,
            duration: self.duration,
            has_video: self.has_video,
            kind: self.kind().to_string(),
            favorite: self.favorite,
            analysis_progress: self.analysis_progress,
            analysis_error: self.analysis_error.clone(),
            error_message: self.error_message.clone(),
            translation_progress: self.translation_progress,
            has_analysis: self.analysis.is_some(),
            has_speakers: self.has_speakers(),
            source_exists: std::path::Path::new(&self.source_path).is_file(),
        }
    }

    pub fn to_payload(&self) -> Value {
        serde_json::to_value(self).unwrap_or(Value::Null)
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TranscriptSummary {
    pub id: String,
    pub title: String,
    pub source_path: String,
    pub created_at: String,
    pub status: String,
    pub progress: f64,
    pub duration: Option<f64>,
    pub has_video: bool,
    pub kind: String,
    pub favorite: bool,
    pub analysis_progress: Option<f64>,
    pub analysis_error: Option<String>,
    pub error_message: Option<String>,
    pub translation_progress: Option<f64>,
    pub has_analysis: bool,
    pub has_speakers: bool,
    pub source_exists: bool,
}

#[derive(Clone, Debug, Serialize)]
pub struct Language {
    pub code: String,
    pub name: String,
}

pub fn languages() -> Vec<Language> {
    const DATA: &[(&str, &str)] = &[
        ("auto", "Определять автоматически"),
        ("ru", "Русский"),
        ("en", "English"),
        ("uk", "Українська"),
        ("be", "Беларуская"),
        ("kk", "Қазақша"),
        ("de", "Deutsch"),
        ("fr", "Français"),
        ("es", "Español"),
        ("it", "Italiano"),
        ("pt", "Português"),
        ("pl", "Polski"),
        ("tr", "Türkçe"),
        ("ar", "العربية"),
        ("he", "עברית"),
        ("zh", "中文"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("hi", "हिन्दी"),
        ("nl", "Nederlands"),
        ("sv", "Svenska"),
        ("cs", "Čeština"),
        ("ka", "ქართული"),
        ("hy", "Հայերեն"),
        ("az", "Azərbaycan"),
        ("uz", "Oʻzbek"),
    ];
    DATA.iter()
        .map(|(code, name)| Language {
            code: code.to_string(),
            name: name.to_string(),
        })
        .collect()
}

pub fn language_name(code: &str) -> String {
    languages()
        .into_iter()
        .find(|l| l.code == code)
        .map(|l| l.name)
        .unwrap_or_else(|| code.to_uppercase())
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WhisperModel {
    pub id: String,
    pub name: String,
    pub file: String,
    pub size_mb: i64,
    pub speed: i32,
    pub quality: i32,
    pub note: String,
    pub installed: bool,
}

pub struct ModelCatalog;

impl ModelCatalog {
    pub fn all() -> Vec<(
        &'static str,
        &'static str,
        &'static str,
        i64,
        i32,
        i32,
        &'static str,
    )> {
        vec![
            (
                "tiny",
                "Tiny",
                "ggml-tiny.bin",
                75,
                5,
                1,
                "Мгновенно, но часто ошибается",
            ),
            (
                "base",
                "Base",
                "ggml-base.bin",
                142,
                5,
                2,
                "Для черновиков и чистого звука",
            ),
            (
                "small",
                "Small",
                "ggml-small.bin",
                466,
                4,
                3,
                "Хороший баланс для слабых ПК",
            ),
            (
                "large-v3-turbo-q5",
                "Large v3 Turbo (сжатая)",
                "ggml-large-v3-turbo-q5_0.bin",
                547,
                4,
                4,
                "Почти как Turbo, в 3 раза меньше",
            ),
            (
                "large-v3-turbo",
                "Large v3 Turbo",
                "ggml-large-v3-turbo.bin",
                1550,
                4,
                5,
                "Рекомендуется — быстро и точно",
            ),
            (
                "large-v3",
                "Large v3",
                "ggml-large-v3.bin",
                2950,
                2,
                5,
                "Максимальная точность, медленнее",
            ),
        ]
    }

    pub fn model(
        id: &str,
    ) -> Option<(
        &'static str,
        &'static str,
        &'static str,
        i64,
        i32,
        i32,
        &'static str,
    )> {
        Self::all().into_iter().find(|m| m.0 == id)
    }

    pub fn file(id: &str) -> Option<&'static str> {
        Self::model(id).map(|m| m.2)
    }

    pub fn default_id() -> &'static str {
        "large-v3-turbo-q5"
    }

    pub fn url(file: &str) -> String {
        // The default model is mirrored on GitHub because Hugging Face is not
        // reachable on every network. Friends downloaded the installer from
        // GitHub, so the same host is known to work for them.
        if file == "ggml-large-v3-turbo-q5_0.bin" {
            format!(
                "https://github.com/Orverl/murmur/releases/download/models-v1/{}",
                file
            )
        } else {
            format!(
                "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/{}",
                file
            )
        }
    }

    pub fn fallback_url(file: &str) -> Option<String> {
        if file == "ggml-large-v3-turbo-q5_0.bin" {
            Some(format!(
                "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/{}",
                file
            ))
        } else {
            None
        }
    }

    pub fn size_text(size_mb: i64) -> String {
        if size_mb >= 1000 {
            format!("{:.1} ГБ", size_mb as f64 / 1024.0)
        } else {
            format!("{} МБ", size_mb)
        }
    }
}

pub fn options_to_json(options: &TranscriptOptions) -> Value {
    serde_json::to_value(options).unwrap_or(Value::Null)
}

pub fn value_to_options(value: &Value) -> TranscriptOptions {
    serde_json::from_value(value.clone()).unwrap_or_default()
}

pub fn format_time(seconds: f64, always_hours: bool) -> String {
    let s = seconds.max(0.0) as i64;
    let h = s / 3600;
    let m = (s % 3600) / 60;
    let sec = s % 60;
    if h > 0 || always_hours {
        format!("{}:{:02}:{:02}", h, m, sec)
    } else {
        format!("{}:{:02}", m, sec)
    }
}

pub fn format_duration(seconds: Option<f64>) -> String {
    let Some(seconds) = seconds else {
        return "—".into();
    };
    if !seconds.is_finite() {
        return "—".into();
    }
    let s = seconds.round() as i64;
    if s >= 3600 {
        format!("{} ч {} мин", s / 3600, (s % 3600) / 60)
    } else if s >= 60 {
        format!("{} мин {} с", s / 60, s % 60)
    } else {
        format!("{} с", s)
    }
}

pub fn options_from_map(map: &Map<String, Value>) -> TranscriptOptions {
    serde_json::from_value(Value::Object(map.clone())).unwrap_or_default()
}
