use std::path::Path;

use anyhow::Result;
use serde_json::json;

use crate::models::{format_time, Transcript};

pub fn render(t: &Transcript, format: &str) -> Result<String> {
    let mut t = t.clone();
    t.segments = t.visible_segments();
    let out = match format {
        "txt" => t
            .segments
            .iter()
            .map(|s| s.text.as_str())
            .collect::<Vec<_>>()
            .join("\n"),
        "txtTimed" => t
            .segments
            .iter()
            .map(|s| format!("[{}] {}", format_time(s.start, false), s.text))
            .collect::<Vec<_>>()
            .join("\n"),
        "dialog" => t.dialog_text(),
        "srt" => t
            .segments
            .iter()
            .enumerate()
            .map(|(i, s)| {
                format!(
                    "{}\n{} --> {}\n{}{}\n",
                    i + 1,
                    stamp(s.start, ","),
                    stamp(s.end, ","),
                    speaker_prefix(&t, s.speaker),
                    s.text
                )
            })
            .collect::<Vec<_>>()
            .join("\n"),
        "srtTranslated" => t
            .segments
            .iter()
            .enumerate()
            .map(|(i, s)| {
                format!(
                    "{}\n{} --> {}\n{}\n",
                    i + 1,
                    stamp(s.start, ","),
                    stamp(s.end, ","),
                    s.translation.as_deref().unwrap_or(&s.text)
                )
            })
            .collect::<Vec<_>>()
            .join("\n"),
        "vtt" => {
            let mut out = String::from("WEBVTT\n\n");
            for s in &t.segments {
                let text = if t.has_speakers() {
                    s.speaker
                        .map(|sp| format!("<v {}>{}", t.speaker_name(sp), s.text))
                        .unwrap_or_else(|| s.text.clone())
                } else {
                    s.text.clone()
                };
                out.push_str(&format!(
                    "{} --> {}\n{}\n\n",
                    stamp(s.start, "."),
                    stamp(s.end, "."),
                    text
                ));
            }
            out
        }
        "md" => {
            let mut out = format!("# {}\n\n", t.title);
            if let Some(analysis) = &t.analysis {
                out.push_str(&format!("## Сводка\n\n{}\n\n", analysis.summary));
                if !analysis.key_points.is_empty() {
                    out.push_str("## Главное\n\n");
                    for point in &analysis.key_points {
                        out.push_str(&format!("- {point}\n"));
                    }
                    out.push('\n');
                }
                if !analysis.action_items.is_empty() {
                    out.push_str("## Задачи\n\n");
                    for item in &analysis.action_items {
                        out.push_str(&format!("- [ ] {item}\n"));
                    }
                    out.push('\n');
                }
                if !analysis.chapters.is_empty() {
                    out.push_str("## Главы\n\n");
                    for chapter in &analysis.chapters {
                        out.push_str(&format!(
                            "- {} {}\n",
                            format_time(chapter.start, false),
                            chapter.title
                        ));
                    }
                    out.push('\n');
                }
                out.push_str("## Расшифровка\n\n");
            }
            for (speaker, segments) in t.turns() {
                if let Some(speaker) = speaker {
                    if t.has_speakers() {
                        out.push_str(&format!("### {}\n\n", t.speaker_name(speaker)));
                    }
                }
                for s in segments {
                    out.push_str(&format!(
                        "**[{}]** {}\n\n",
                        format_time(s.start, false),
                        s.text
                    ));
                }
            }
            out
        }
        "json" => {
            let segments: Vec<_> = t
                .segments
                .iter()
                .map(|s| {
                    let mut item = json!({"start": s.start, "end": s.end, "text": s.text});
                    if t.has_speakers() {
                        if let Some(speaker) = s.speaker {
                            item["speaker"] = json!(t.speaker_name(speaker));
                        }
                    }
                    if let Some(words) = &s.words {
                        item["words"] = json!(words
                            .iter()
                            .map(|w| json!({"word": w.text.trim(), "start": w.start, "end": w.end}))
                            .collect::<Vec<_>>());
                    }
                    item
                })
                .collect();
            serde_json::to_string_pretty(&json!({
                "title": t.title,
                "language": t.detected_language.clone().unwrap_or_default(),
                "duration": t.duration.unwrap_or(0.0),
                "segments": segments
            }))?
        }
        _ => t.plain_text(),
    };
    Ok(out)
}

pub fn save(t: &Transcript, format: &str, path: &Path) -> Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::write(path, render(t, format)?)?;
    Ok(())
}

fn speaker_prefix(t: &Transcript, speaker: Option<i32>) -> String {
    if t.has_speakers() {
        speaker
            .map(|sp| format!("[{}] ", t.speaker_name(sp)))
            .unwrap_or_default()
    } else {
        String::new()
    }
}

fn stamp(seconds: f64, sep: &str) -> String {
    let ms = (seconds * 1000.0).round() as i64;
    format!(
        "{:02}:{:02}:{:02}{}{:03}",
        ms / 3_600_000,
        (ms / 60_000) % 60,
        (ms / 1000) % 60,
        sep,
        ms % 1000
    )
}

pub fn default_filename(t: &Transcript, format: &str) -> String {
    let extension = match format {
        "txtTimed" | "dialog" => "txt",
        "srtTranslated" => "srt",
        other => other,
    };
    let title: String = t.title.chars().take(80).collect();
    let safe = title.replace(['/', '\\', ':', '*', '?', '"', '<', '>', '|'], "-");
    format!("{safe}.{extension}")
}
