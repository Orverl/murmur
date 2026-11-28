use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};

use crate::models::{format_time, Highlight, Transcript, Word};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipOptions {
    pub style: String,
    pub position: String,
    pub text_scale: f64,
    pub title: String,
    pub show_title: bool,
    pub fade: bool,
    pub zoom_style: String,
    pub follow: bool,
    pub crop_x: f64,
}

impl Default for ClipOptions {
    fn default() -> Self {
        Self {
            style: "karaoke".into(),
            position: "lower".into(),
            text_scale: 1.0,
            title: String::new(),
            show_title: true,
            fade: true,
            zoom_style: "smooth".into(),
            follow: true,
            crop_x: 0.5,
        }
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptionWord {
    pub text: String,
    pub start: f64,
    pub end: f64,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptionGroup {
    pub start: f64,
    pub end: f64,
    pub words: Vec<CaptionWord>,
}

pub fn words_for_range(t: &Transcript, start: f64, end: f64) -> Vec<Word> {
    let mut words = Vec::new();
    for segment in t.visible_segments() {
        if segment.end <= start || segment.start >= end {
            continue;
        }
        if let Some(segment_words) = &segment.words {
            words.extend(
                segment_words
                    .iter()
                    .filter(|w| w.end > start && w.start < end)
                    .cloned(),
            );
        } else {
            let parts: Vec<&str> = segment.text.split_whitespace().collect();
            if parts.is_empty() {
                continue;
            }
            let step = (segment.end - segment.start) / parts.len() as f64;
            for (i, part) in parts.iter().enumerate() {
                let s = segment.start + i as f64 * step;
                let e = s + step;
                if e > start && s < end {
                    words.push(Word {
                        text: format!(" {part}"),
                        start: s,
                        end: e,
                    });
                }
            }
        }
    }
    words
}

pub fn caption_groups(
    t: &Transcript,
    highlight: &Highlight,
    options: &ClipOptions,
) -> Vec<CaptionGroup> {
    let words = words_for_range(t, highlight.start, highlight.end);
    let uppercase = options.style == "karaoke" || options.style == "bold";
    let mut groups: Vec<CaptionGroup> = Vec::new();
    let mut current: Vec<CaptionWord> = Vec::new();
    let duration = (highlight.end - highlight.start).max(0.5);

    fn flush(groups: &mut Vec<CaptionGroup>, current: &mut Vec<CaptionWord>, next: Option<f64>) {
        let Some(first) = current.first() else { return };
        let Some(last) = current.last() else { return };
        let end = next.unwrap_or(last.end).min(last.end + 0.6);
        groups.push(CaptionGroup {
            start: first.start,
            end: end.max(first.start + 0.25),
            words: std::mem::take(current),
        });
    }

    for word in words {
        let mut text = word.text.trim().to_string();
        if uppercase {
            text = text.to_uppercase();
        }
        if text.is_empty() {
            continue;
        }
        let start = (word.start - highlight.start).max(0.0);
        let end = ((word.end - highlight.start).min(duration)).max(start + 0.05);
        if let Some(last) = current.last() {
            let chars: usize = current
                .iter()
                .map(|w| w.text.chars().count())
                .sum::<usize>()
                + text.chars().count();
            let pause = start - last.end > 0.6;
            let punct = last
                .text
                .chars()
                .last()
                .map(|c| ".!?,:;…".contains(c))
                .unwrap_or(false);
            if current.len() >= 3 || chars > 18 || pause || punct {
                flush(&mut groups, &mut current, Some(start));
            }
        }
        current.push(CaptionWord { text, start, end });
    }
    flush(&mut groups, &mut current, None);
    groups
}

pub fn render(
    app: &tauri::AppHandle,
    t: &Transcript,
    highlight: &Highlight,
    options: &ClipOptions,
    output: &Path,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(f64),
) -> Result<()> {
    let ffmpeg = crate::tools::require_ffmpeg(app)?;
    let source = PathBuf::from(&t.source_path);
    if !source.is_file() {
        bail!("Исходный файл не найден.");
    }
    let probe = crate::audio::probe(app, &source)?;
    let duration = (highlight.end - highlight.start)
        .max(0.5)
        .min(probe.duration.max(0.5));
    let start = highlight
        .start
        .max(0.0)
        .min((probe.duration - duration).max(0.0));
    let end = (start + duration).min(probe.duration.max(start + duration));
    let duration = (end - start).max(0.5);
    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let temp = std::env::temp_dir().join(format!("murmur-clip-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&temp)?;
    let ass = temp.join("clip.ass");
    let groups = caption_groups(t, highlight, options);
    write_ass(&ass, &groups, options, duration, highlight)?;

    let mut cmd = crate::tools::command(&ffmpeg);
    cmd.current_dir(&temp);
    cmd.args([
        "-y",
        "-v",
        "error",
        "-nostdin",
        "-progress",
        "pipe:1",
        "-nostats",
    ]);
    cmd.args([
        "-ss",
        &format!("{:.3}", start),
        "-t",
        &format!("{:.3}", duration),
    ]);
    cmd.arg("-i").arg(&source);
    let has_audio = probe.has_audio;
    if !probe.has_video {
        cmd.args([
            "-f",
            "lavfi",
            "-i",
            &format!("color=c=0x141033:s=1080x1920:r=30:d={duration:.3}"),
        ]);
    }
    if !has_audio {
        cmd.args([
            "-f",
            "lavfi",
            "-t",
            &format!("{:.3}", duration),
            "-i",
            "anullsrc=channel_layout=stereo:sample_rate=48000",
        ]);
    }

    let mut filters: Vec<String> = Vec::new();
    if probe.has_video {
        let crop_expr = if options.follow {
            crate::reframer::plan(app, &source, start, end, probe.width, probe.height)
                .map(|keys| crate::reframer::crop_expression(&keys, options.crop_x))
                .unwrap_or_else(|| format!("{:.4}", options.crop_x.clamp(0.0, 1.0)))
        } else {
            format!("{:.4}", options.crop_x.clamp(0.0, 1.0))
        };
        filters.push("scale=1080:1920:force_original_aspect_ratio=increase".into());
        filters.push(format!("crop=1080:1920:x='(iw-1080)*{crop_expr}':y=0"));
        filters.push("setsar=1".into());
    } else {
        filters.push("format=yuv420p".into());
    }
    if options.fade {
        let out_start = (duration - 0.35).max(0.0);
        filters.push(format!(
            "fade=t=in:st=0:d=0.3,fade=t=out:st={out_start:.3}:d=0.35"
        ));
    }
    filters.push("ass=filename=clip.ass".into());
    let video_index = if probe.has_video { "0:v" } else { "1:v" };
    let audio_index = if has_audio {
        "0:a"
    } else if probe.has_video {
        "1:a"
    } else {
        "2:a"
    };
    cmd.args(["-map", video_index, "-map", audio_index]);
    let filter = filters.join(",");
    cmd.args(["-vf", &filter]);
    if options.fade {
        let out_start = (duration - 0.35).max(0.0);
        cmd.args([
            "-af",
            &format!("afade=t=in:st=0:d=0.25,afade=t=out:st={out_start:.3}:d=0.35"),
        ]);
    }
    cmd.args([
        "-r",
        "30",
        "-c:v",
        "libx264",
        "-preset",
        "veryfast",
        "-crf",
        "20",
        "-pix_fmt",
        "yuv420p",
        "-c:a",
        "aac",
        "-b:a",
        "192k",
        "-shortest",
        "-movflags",
        "+faststart",
    ]);
    cmd.arg(output);
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = cmd.spawn().map_err(|e| anyhow!("ffmpeg: {e}"))?;
    let stderr = child.stderr.take();
    let error_text = std::sync::Arc::new(std::sync::Mutex::new(String::new()));
    if let Some(mut stderr) = stderr {
        let error_text = error_text.clone();
        std::thread::spawn(move || {
            use std::io::Read;
            let mut text = String::new();
            let _ = stderr.read_to_string(&mut text);
            if let Ok(mut slot) = error_text.lock() {
                *slot = text;
            }
        });
    }
    let stdout = child.stdout.take();
    if let Some(stdout) = stdout {
        let reader = BufReader::new(stdout);
        for line in reader.lines().map_while(Result::ok) {
            if cancel.load(Ordering::SeqCst) {
                let _ = child.kill();
                let _ = std::fs::remove_dir_all(&temp);
                bail!("cancelled");
            }
            if let Some(value) = line.strip_prefix("out_time_ms=") {
                if let Ok(ms) = value.trim().parse::<f64>() {
                    progress((ms / 1_000_000.0 / duration).clamp(0.0, 0.99));
                }
            }
        }
    }
    let status = child.wait()?;
    if !status.success() {
        let detail = error_text.lock().map(|s| s.clone()).unwrap_or_default();
        let _ = std::fs::remove_dir_all(&temp);
        bail!("Экспорт не завершён (ffmpeg {status}): {detail}");
    }
    let _ = std::fs::remove_dir_all(&temp);
    progress(1.0);
    Ok(())
}

fn ass_time(seconds: f64) -> String {
    let cs = (seconds * 100.0).round() as i64;
    format!(
        "{}:{:02}:{:02}.{:02}",
        cs / 360000,
        (cs / 6000) % 60,
        (cs / 100) % 60,
        cs % 100
    )
}

fn ass_escape(text: &str) -> String {
    text.replace('\\', "\\\\")
        .replace('{', "\\{")
        .replace('}', "\\}")
}

fn write_ass(
    path: &Path,
    groups: &[CaptionGroup],
    options: &ClipOptions,
    duration: f64,
    highlight: &Highlight,
) -> Result<()> {
    let lower = options.position == "lower";
    let margin_v = if lower { 430 } else { 860 };
    let font_size = (if options.style == "minimal" {
        64.0
    } else if options.style == "neon" {
        80.0
    } else {
        84.0
    } * options.text_scale)
        .round() as i32;
    let (primary, outline, back, bold, border_style, outline_width, shadow, blur) =
        match options.style.as_str() {
            "neon" => ("&H00FFF28C", "&H00600050", "&H00000000", -1, 1, 2, 0, 8),
            "minimal" => ("&H00FFFFFF", "&H00000000", "&H80000000", 0, 3, 0, 0, 0),
            _ => ("&H00FFFFFF", "&H00000000", "&H80000000", -1, 1, 6, 0, 0),
        };
    let style_name = format!("Caption{}", if lower { "Lower" } else { "Middle" });
    let mut out = String::new();
    out.push_str("[Script Info]\nScriptType: v4.00+\nPlayResX: 1080\nPlayResY: 1920\nWrapStyle: 2\nScaledBorderAndShadow: yes\n\n");
    out.push_str("[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n");
    out.push_str(&format!(
        "Style: {style_name},Segoe UI Black,{font_size},{primary},{primary},{outline},{back},{bold},0,0,0,100,100,0,0,{border_style},{outline_width},{shadow},2,60,60,{margin_v},1\n"
    ));
    out.push_str("Style: Title,Segoe UI Black,64,&H00000000,&H00000000,&H00FFFFFF,&H00FFFFFF,-1,0,0,0,100,100,0,0,3,0,0,8,80,80,300,1\n\n");
    out.push_str("[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n");
    if options.show_title && !options.title.trim().is_empty() {
        out.push_str(&format!(
            "Dialogue: 0,{}, {},Title,,0,0,0,,{}\n",
            ass_time(0.0),
            ass_time(duration.min(3.5)),
            ass_escape(options.title.trim())
        ));
    }
    for group in groups {
        if group.words.is_empty() {
            continue;
        }
        if options.style == "karaoke" {
            for (active, word) in group.words.iter().enumerate() {
                let until = group
                    .words
                    .get(active + 1)
                    .map(|next| next.start)
                    .unwrap_or(group.end);
                let mut text = String::new();
                for (i, w) in group.words.iter().enumerate() {
                    if i > 0 {
                        text.push(' ');
                    }
                    if i == active {
                        text.push_str("{\\c&H000AD7FF&}");
                        text.push_str(&ass_escape(&w.text));
                        text.push_str("{\\c&H00FFFFFF&}");
                    } else {
                        text.push_str(&ass_escape(&w.text));
                    }
                }
                out.push_str(&format!(
                    "Dialogue: 0,{},{},{style_name},,0,0,0,,{}\n",
                    ass_time(word.start),
                    ass_time(until),
                    text
                ));
            }
        } else {
            let text = group
                .words
                .iter()
                .map(|w| ass_escape(&w.text))
                .collect::<Vec<_>>()
                .join(" ");
            let text = if options.style == "neon" {
                format!("{{\\blur{blur}}}{text}")
            } else {
                text
            };
            out.push_str(&format!(
                "Dialogue: 0,{},{},{style_name},,0,0,0,,{}\n",
                ass_time(group.start),
                ass_time(group.end),
                text
            ));
        }
    }
    let _ = highlight;
    std::fs::write(path, out)?;
    Ok(())
}

pub fn clip_filename(t: &Transcript, highlight: &Highlight) -> String {
    let name = if highlight.hook.trim().is_empty() {
        &highlight.title
    } else {
        &highlight.hook
    };
    let safe: String = format!("{} — {}", t.title, name)
        .chars()
        .take(90)
        .map(|c| if "/\\:*?\"<>|".contains(c) { '-' } else { c })
        .collect();
    format!("{safe}.mp4")
}

pub fn clip_duration(highlight: &Highlight) -> String {
    format!(
        "{} · {} с",
        format_time(highlight.start, false),
        (highlight.end - highlight.start).round()
    )
}
