use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;
use std::time::Duration;

use anyhow::{anyhow, Result};
use regex::Regex;
use serde_json::{json, Value};

use crate::ai::{AiEngine, ChatMessage};
use crate::models::{format_time, AdRange, Analysis, Chapter, Highlight, Segment, Transcript};
use crate::settings::Settings;

pub struct Line {
    pub index: usize,
    pub start: f64,
    pub end: f64,
    pub text: String,
    pub rendered: String,
}

pub struct TranscriptLines {
    pub lines: Vec<Line>,
}

impl TranscriptLines {
    pub fn new(t: &Transcript, max_seconds: f64) -> Self {
        let mut lines = Vec::new();
        let mut group: Vec<&Segment> = Vec::new();

        fn flush(lines: &mut Vec<Line>, group: &mut Vec<&Segment>, t: &Transcript) {
            let Some(first) = group.first() else { return };
            let Some(last) = group.last() else { return };
            let text = group
                .iter()
                .map(|s| s.text.as_str())
                .collect::<Vec<_>>()
                .join(" ");
            let who = if t.has_speakers() {
                first
                    .speaker
                    .map(|sp| format!("{}: ", t.speaker_name(sp)))
                    .unwrap_or_default()
            } else {
                String::new()
            };
            let index = lines.len();
            lines.push(Line {
                index,
                start: first.start,
                end: last.end,
                text: text.clone(),
                rendered: format!(
                    "L{} [{}] {}{}",
                    index,
                    format_time(first.start, false),
                    who,
                    text
                ),
            });
            group.clear();
        }

        for segment in &t.segments {
            if let Some(first) = group.first() {
                if segment.end - first.start > max_seconds
                    || (t.has_speakers() && segment.speaker != first.speaker)
                {
                    flush(&mut lines, &mut group, t);
                }
            }
            group.push(segment);
        }
        flush(&mut lines, &mut group, t);
        Self { lines }
    }

    pub fn chunks(&self, max_chars: usize) -> Vec<Vec<&Line>> {
        let mut result: Vec<Vec<&Line>> = Vec::new();
        let mut current: Vec<&Line> = Vec::new();
        let mut size = 0usize;
        for line in &self.lines {
            if size + line.rendered.chars().count() > max_chars && !current.is_empty() {
                result.push(std::mem::take(&mut current));
                size = 0;
            }
            current.push(line);
            size += line.rendered.chars().count() + 1;
        }
        if !current.is_empty() {
            result.push(current);
        }
        result
    }

    pub fn line(&self, index: i64) -> Option<&Line> {
        if index < 0 {
            return None;
        }
        self.lines.get(index as usize)
    }
}

const SYSTEM: &str = "Ты — редактор, который разбирает расшифровки разговоров, интервью, подкастов и встреч. Пиши по-русски, коротко и по делу. Строки расшифровки пронумерованы: L<номер> [время] текст. Номера строк используй только в полях line/from/to — в текстах (summary, title, hook, пункты) не упоминай ни номера строк, ни время. Если запись не на русском, пересказывай её по-русски точно: не искажай слова и названия. Отвечай строго в формате JSON по заданной схеме.";

fn chunk_schema() -> Value {
    json!({
        "type": "object",
        "properties": {
            "summary": {"type": "string"},
            "chapters": {"type": "array", "items": {"type": "object", "properties": {"line": {"type": "integer"}, "title": {"type": "string"}}, "required": ["line", "title"]}},
            "ads": {"type": "array", "items": {"type": "object", "properties": {"from": {"type": "integer"}, "to": {"type": "integer"}, "reason": {"type": "string"}}, "required": ["from", "to", "reason"]}},
            "highlights": {"type": "array", "items": {"type": "object", "properties": {"from": {"type": "integer"}, "to": {"type": "integer"}, "title": {"type": "string"}, "hook": {"type": "string"}, "score": {"type": "integer"}}, "required": ["from", "to", "title", "hook", "score"]}}
        },
        "required": ["summary", "chapters", "ads", "highlights"]
    })
}

fn single_schema() -> Value {
    let mut schema = chunk_schema();
    if let Some(props) = schema.get_mut("properties").and_then(Value::as_object_mut) {
        props.insert(
            "keyPoints".into(),
            json!({"type": "array", "items": {"type": "string"}}),
        );
        props.insert(
            "actionItems".into(),
            json!({"type": "array", "items": {"type": "string"}}),
        );
    }
    if let Some(required) = schema.get_mut("required").and_then(Value::as_array_mut) {
        required.push(Value::String("keyPoints".into()));
        required.push(Value::String("actionItems".into()));
    }
    schema
}

fn final_schema() -> Value {
    json!({
        "type": "object",
        "properties": {
            "summary": {"type": "string"},
            "keyPoints": {"type": "array", "items": {"type": "string"}},
            "actionItems": {"type": "array", "items": {"type": "string"}}
        },
        "required": ["summary", "keyPoints", "actionItems"]
    })
}

pub fn analyze(
    t: &Transcript,
    model: &str,
    ai: &AiEngine,
    settings: &Settings,
    cancel: &AtomicBool,
    progress: &mut dyn FnMut(f64),
) -> Result<Analysis> {
    let lines = TranscriptLines::new(t, 20.0);
    let chunks = lines.chunks(11_000);
    if chunks.is_empty() {
        return Err(anyhow!("В записи нет расшифровки."));
    }
    let single = chunks.len() == 1;
    let mut analysis = Analysis::default();
    let mut part_summaries = Vec::new();

    for (n, chunk) in chunks.iter().enumerate() {
        if cancel.load(Ordering::SeqCst) {
            return Err(anyhow!("cancelled"));
        }
        let joined = chunk
            .iter()
            .map(|l| l.rendered.as_str())
            .collect::<Vec<_>>()
            .join("\n");
        let mut prompt = format!(
            "{}:\n\n{}\n\nЗадачи:\n1. summary — 2–4 предложения: о чём этот фрагмент.\n2. chapters — где начинаются новые темы (не чаще раза в 3–5 минут). title — 2–6 слов.\n3. ads — ТОЛЬКО рекламные вставки и спонсорские интеграции (реклама бренда, промокоды, «подписывайтесь»). Обычное обсуждение компаний рекламой не считается. Если рекламы нет — пустой массив.\n4. highlights — 0–3 самых сильных самодостаточных момента для коротких вертикальных видео (20–60 секунд): неожиданная мысль, сильная эмоция, спор, полезный совет, смешной момент. title — о чём момент, hook — цепляющий заголовок для видео до 7 слов, score — насколько это зайдёт в соцсетях, от 1 до 10.",
            if single { "Вся запись".to_string() } else { format!("Фрагмент {} из {}", n + 1, chunks.len()) },
            joined
        );
        if single {
            prompt.push_str("\n5. keyPoints — 3–8 главных мыслей. actionItems — договорённости и задачи (кто, что, когда), если звучали; иначе пустой массив.");
        }
        let schema = if single {
            single_schema()
        } else {
            chunk_schema()
        };
        let value =
            ai.complete_json(settings, model, SYSTEM, &prompt, &schema, 0.2, Some(cancel))?;
        let summary = value
            .get("summary")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        part_summaries.push(summary.clone());
        if single {
            analysis.summary = clean(&summary);
            analysis.key_points = string_list(&value, "keyPoints")
                .into_iter()
                .map(|s| clean(&s))
                .collect();
            analysis.action_items = string_list(&value, "actionItems")
                .into_iter()
                .map(|s| clean(&s))
                .collect();
        }
        if let Some(chapters) = value.get("chapters").and_then(Value::as_array) {
            for chapter in chapters {
                let Some(line) = chapter.get("line").and_then(Value::as_i64) else {
                    continue;
                };
                let title = chapter
                    .get("title")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                if let Some(line) = lines.line(line) {
                    analysis.chapters.push(Chapter {
                        start: line.start,
                        title,
                    });
                }
            }
        }
        if let Some(ads) = value.get("ads").and_then(Value::as_array) {
            for ad in ads {
                let (Some(from), Some(to)) = (
                    ad.get("from").and_then(Value::as_i64),
                    ad.get("to").and_then(Value::as_i64),
                ) else {
                    continue;
                };
                let Some(from_line) = lines.line(from.min(to)) else {
                    continue;
                };
                let Some(to_line) = lines.line(from.max(to)) else {
                    continue;
                };
                if to_line.end - from_line.start < 300.0 {
                    analysis.ads.push(AdRange {
                        start: from_line.start,
                        end: to_line.end,
                        reason: ad
                            .get("reason")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_string(),
                        source: "ai".into(),
                    });
                }
            }
        }
        if let Some(highlights) = value.get("highlights").and_then(Value::as_array) {
            for highlight in highlights {
                let (Some(from), Some(to)) = (
                    highlight.get("from").and_then(Value::as_i64),
                    highlight.get("to").and_then(Value::as_i64),
                ) else {
                    continue;
                };
                let Some(from_line) = lines.line(from.min(to)) else {
                    continue;
                };
                let Some(to_line) = lines.line(from.max(to)) else {
                    continue;
                };
                let mut start = from_line.start;
                let mut end = to_line.end;
                if end - start < 15.0 {
                    end = (start + 30.0).min(t.duration.unwrap_or(start + 30.0));
                }
                if end - start > 75.0 {
                    end = start + 60.0;
                }
                let score = highlight
                    .get("score")
                    .and_then(Value::as_i64)
                    .unwrap_or(5)
                    .clamp(1, 10) as i32;
                analysis.highlights.push(Highlight::new(
                    start,
                    end,
                    highlight
                        .get("title")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string(),
                    highlight
                        .get("hook")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string(),
                    score,
                ));
            }
        }
        progress((n + 1) as f64 / (chunks.len() + 1) as f64);
    }

    if !single {
        let parts = part_summaries
            .iter()
            .enumerate()
            .map(|(i, s)| format!("Часть {}: {}", i + 1, s))
            .collect::<Vec<_>>()
            .join("\n");
        let prompt = format!(
            "Вот краткие пересказы частей одной записи по порядку:\n\n{parts}\n\nsummary — общая сводка всей записи в 3–5 предложениях. keyPoints — 4–8 главных мыслей. actionItems — договорённости и задачи (кто, что, когда), если они звучали; иначе пустой массив."
        );
        let value = ai.complete_json(
            settings,
            model,
            SYSTEM,
            &prompt,
            &final_schema(),
            0.2,
            Some(cancel),
        )?;
        analysis.summary = clean(value.get("summary").and_then(Value::as_str).unwrap_or(""));
        analysis.key_points = string_list(&value, "keyPoints")
            .into_iter()
            .map(|s| clean(&s))
            .collect();
        analysis.action_items = string_list(&value, "actionItems")
            .into_iter()
            .map(|s| clean(&s))
            .collect();
    }

    analysis.chapters = dedupe_chapters(analysis.chapters);
    analysis.highlights.sort_by(|a, b| b.score.cmp(&a.score));
    analysis.highlights.truncate(10);
    if let Some(video_id) = youtube_id(&t.source_path) {
        if let Some(sponsor) = sponsor_segments(&video_id) {
            let filtered = analysis
                .ads
                .iter()
                .filter(|ai| !sponsor.iter().any(|s| s.start < ai.end && ai.start < s.end))
                .cloned()
                .collect::<Vec<_>>();
            let mut combined = sponsor;
            combined.extend(filtered);
            analysis.ads = combined;
        }
    }
    analysis.ads.sort_by(|a, b| {
        a.start
            .partial_cmp(&b.start)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    progress(1.0);
    Ok(analysis)
}

fn string_list(value: &Value, key: &str) -> Vec<String> {
    value
        .get(key)
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

fn clean(text: &str) -> String {
    static RE1: OnceLock<Regex> = OnceLock::new();
    static RE2: OnceLock<Regex> = OnceLock::new();
    static RE3: OnceLock<Regex> = OnceLock::new();
    let re1 = RE1.get_or_init(|| Regex::new(r"\s*\(?\bL\d+\b(\s*\[[\d:]+\])?\)?").unwrap());
    let re2 = RE2.get_or_init(|| Regex::new(r"\s*\[\d{1,2}:\d{2}(:\d{2})?\]").unwrap());
    let re3 =
        RE3.get_or_init(|| Regex::new(r"[,;]?\s*\(?\b\d{1,2}:\d{2}(:\d{2})?\)?\s*$").unwrap());
    let out = re1.replace_all(text, "");
    let out = re2.replace_all(&out, "");
    let out = re3.replace_all(&out, "");
    out.trim().to_string()
}

fn dedupe_chapters(chapters: Vec<Chapter>) -> Vec<Chapter> {
    let mut sorted = chapters;
    sorted.sort_by(|a, b| {
        a.start
            .partial_cmp(&b.start)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    let mut out: Vec<Chapter> = Vec::new();
    for chapter in sorted {
        if out
            .last()
            .map(|last| chapter.start - last.start > 90.0)
            .unwrap_or(true)
        {
            out.push(chapter);
        }
    }
    out
}

pub fn youtube_id(path: &str) -> Option<String> {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| Regex::new(r"\[([A-Za-z0-9_-]{11})\]").unwrap());
    re.captures(path).map(|c| c[1].to_string())
}

pub fn sponsor_segments(video_id: &str) -> Option<Vec<AdRange>> {
    let url = format!(
        "https://sponsor.ajay.app/api/skipSegments?videoID={}&categories=%5B%22sponsor%22,%22selfpromo%22,%22interaction%22%5D",
        video_id
    );
    let client = reqwest::blocking::Client::builder()
        .timeout(Duration::from_secs(10))
        .build()
        .ok()?;
    let value: Value = client
        .get(url)
        .send()
        .ok()?
        .error_for_status()
        .ok()?
        .json()
        .ok()?;
    let names = [
        ("sponsor", "Спонсорская интеграция"),
        ("selfpromo", "Самореклама"),
        ("interaction", "Призыв подписаться"),
    ];
    let mut out = Vec::new();
    for item in value.as_array()? {
        let segment = item.get("segment")?.as_array()?;
        if segment.len() != 2 {
            continue;
        }
        let start = segment[0].as_f64()?;
        let end = segment[1].as_f64()?;
        let category = item
            .get("category")
            .and_then(Value::as_str)
            .unwrap_or("sponsor");
        let reason = names
            .iter()
            .find(|(key, _)| *key == category)
            .map(|(_, name)| name.to_string())
            .unwrap_or_else(|| "Реклама".into());
        out.push(AdRange {
            start,
            end,
            reason,
            source: "sponsorblock".into(),
        });
    }
    Some(out)
}

pub fn translation_schema() -> Value {
    json!({
        "type": "object",
        "properties": {
            "lines": {"type": "array", "items": {"type": "object", "properties": {"i": {"type": "integer"}, "t": {"type": "string"}}, "required": ["i", "t"]}}
        },
        "required": ["lines"]
    })
}

pub fn translate(
    segments: &[Segment],
    language: &str,
    model: &str,
    ai: &AiEngine,
    settings: &Settings,
    cancel: &AtomicBool,
    on_batch: &mut dyn FnMut(HashMap<String, String>, f64),
) -> Result<()> {
    let batches: Vec<&[Segment]> = segments.chunks(50).collect();
    let system = "Ты — профессиональный переводчик субтитров. Переводи естественно, сохраняя смысл и тон разговорной речи. Каждую строку переводи отдельно, не объединяй и не пропускай строки. Имена собственные транслитерируй.";
    for (n, batch) in batches.iter().enumerate() {
        if cancel.load(Ordering::SeqCst) {
            return Err(anyhow!("cancelled"));
        }
        let numbered = batch
            .iter()
            .enumerate()
            .map(|(i, s)| format!("{}: {}", i, s.text))
            .collect::<Vec<_>>()
            .join("\n");
        let prompt = format!(
            "Переведи на язык: {language}. Верни все строки с теми же номерами.\n\n{numbered}"
        );
        let value = ai.complete_json(
            settings,
            model,
            system,
            &prompt,
            &translation_schema(),
            0.2,
            Some(cancel),
        )?;
        let mut result = HashMap::new();
        if let Some(lines) = value.get("lines").and_then(Value::as_array) {
            for line in lines {
                let Some(index) = line.get("i").and_then(Value::as_i64) else {
                    continue;
                };
                let Some(text) = line.get("t").and_then(Value::as_str) else {
                    continue;
                };
                if let Some(segment) = batch.get(index as usize) {
                    result.insert(segment.id.clone(), text.to_string());
                }
            }
        }
        on_batch(result, (n + 1) as f64 / batches.len() as f64);
    }
    Ok(())
}

pub fn retrieval_context(question: &str, lines: &TranscriptLines, max_chars: usize) -> String {
    let total: usize = lines.lines.iter().map(|l| l.rendered.chars().count()).sum();
    if total <= max_chars {
        return lines
            .lines
            .iter()
            .map(|l| l.rendered.as_str())
            .collect::<Vec<_>>()
            .join("\n");
    }
    fn stems(text: &str) -> HashSet<String> {
        static RE: OnceLock<Regex> = OnceLock::new();
        let re = RE.get_or_init(|| Regex::new(r"[^\W\d_]+").unwrap());
        re.find_iter(&text.to_lowercase())
            .filter(|m| m.as_str().chars().count() >= 4)
            .map(|m| m.as_str().chars().take(5).collect())
            .collect()
    }
    let query = stems(question);
    let mut scored: Vec<(usize, usize)> = lines
        .lines
        .iter()
        .map(|line| (line.index, query.intersection(&stems(&line.text)).count()))
        .filter(|(_, score)| *score > 0)
        .collect();
    scored.sort_by(|a, b| b.1.cmp(&a.1));
    let mut picked = BTreeSet::new();
    let mut size = 0usize;
    for (index, _) in scored {
        let start = index.saturating_sub(1);
        let end = (index + 1).min(lines.lines.len().saturating_sub(1));
        for j in start..=end {
            if picked.insert(j) {
                size += lines.lines[j].rendered.chars().count();
            }
        }
        if size > max_chars {
            break;
        }
    }
    if picked.is_empty() {
        let step = (lines.lines.len() / (max_chars / 300).max(1)).max(1);
        for i in (0..lines.lines.len()).step_by(step) {
            picked.insert(i);
        }
    }
    picked
        .into_iter()
        .filter_map(|i| lines.lines.get(i))
        .map(|l| l.rendered.as_str())
        .collect::<Vec<_>>()
        .join("\n")
}

pub fn chat_system_prompt(t: &Transcript, context: &str) -> String {
    format!(
        "Ты — помощник, который отвечает на вопросы по записи «{}». Отвечай по-русски, по делу, опираясь только на фрагменты расшифровки ниже. Ссылайся на моменты в формате [мм:сс] — время берётся из квадратных скобок строки. Если ответа во фрагментах нет — честно скажи. Можно использовать **жирный** и списки.\n\n{}Фрагменты расшифровки:\n{}",
        t.title,
        t.analysis.as_ref().map(|a| format!("Краткая сводка записи: {}\n\n", a.summary)).unwrap_or_default(),
        context
    )
}

pub fn chat_history(system: &str, messages: &[(String, String)]) -> Vec<ChatMessage> {
    let mut out = vec![ChatMessage {
        role: "system".into(),
        content: system.to_string(),
    }];
    out.extend(messages.iter().map(|(role, content)| ChatMessage {
        role: role.clone(),
        content: content.clone(),
    }));
    out
}
