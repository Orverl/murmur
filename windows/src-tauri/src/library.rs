use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

use anyhow::{Context, Result};
use serde_json::Value;

use crate::models::{
    new_id, now_iso, status_is_active, Transcript, TranscriptOptions, TranscriptSummary,
    STATUS_CANCELLED, STATUS_QUEUED,
};
use crate::paths::AppPaths;

#[derive(Default)]
pub struct Library {
    pub transcripts: Vec<Transcript>,
    pub queue: Vec<String>,
    pub working: bool,
    pub cancels: HashMap<String, Arc<AtomicBool>>,
    pub paths: Option<AppPaths>,
}

impl Library {
    pub fn load(paths: &AppPaths) -> Self {
        let mut items = Vec::new();
        if let Ok(entries) = std::fs::read_dir(&paths.transcripts) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().and_then(|e| e.to_str()) != Some("json") {
                    continue;
                }
                let Ok(text) = std::fs::read_to_string(&path) else {
                    continue;
                };
                let Ok(value) = serde_json::from_str::<Value>(&text) else {
                    continue;
                };
                if let Ok(transcript) = Transcript::from_json(value) {
                    items.push(transcript);
                }
            }
        }
        items.sort_by(|a, b| b.created_at.cmp(&a.created_at));
        Self {
            transcripts: items,
            paths: Some(paths.clone()),
            ..Default::default()
        }
    }

    pub fn save(&self, transcript: &Transcript) -> Result<()> {
        let Some(paths) = &self.paths else {
            return Ok(());
        };
        let path = paths.transcript_file(&transcript.id);
        let tmp = path.with_extension("json.tmp");
        let data = serde_json::to_vec_pretty(transcript)?;
        std::fs::write(&tmp, data).with_context(|| format!("write {}", tmp.display()))?;
        std::fs::rename(tmp, path)?;
        Ok(())
    }

    pub fn get(&self, id: &str) -> Option<&Transcript> {
        self.transcripts.iter().find(|t| t.id == id)
    }

    pub fn get_mut(&mut self, id: &str) -> Option<&mut Transcript> {
        self.transcripts.iter_mut().find(|t| t.id == id)
    }

    pub fn update<F: FnOnce(&mut Transcript)>(&mut self, id: &str, change: F, save: bool) {
        let Some(index) = self.transcripts.iter().position(|t| t.id == id) else {
            return;
        };
        change(&mut self.transcripts[index]);
        if save {
            let snapshot = self.transcripts[index].clone();
            let _ = self.save(&snapshot);
        }
    }

    pub fn add(
        &mut self,
        paths: Vec<PathBuf>,
        titles: Option<Vec<String>>,
        options: TranscriptOptions,
    ) -> Vec<String> {
        let mut ids = Vec::new();
        for (i, path) in paths.into_iter().enumerate() {
            let title = titles
                .as_ref()
                .and_then(|t| t.get(i).cloned())
                .unwrap_or_else(|| {
                    path.file_stem()
                        .and_then(|s| s.to_str())
                        .unwrap_or("Запись")
                        .to_string()
                });
            let transcript =
                Transcript::new(title, path.to_string_lossy().to_string(), options.clone());
            let id = transcript.id.clone();
            let _ = self.save(&transcript);
            self.transcripts.insert(0, transcript);
            self.queue.push(id.clone());
            ids.push(id);
        }
        ids
    }

    pub fn add_transcript(&mut self, transcript: Transcript) -> String {
        let id = transcript.id.clone();
        let _ = self.save(&transcript);
        self.transcripts.insert(0, transcript);
        self.queue.push(id.clone());
        id
    }

    pub fn remove_transcript(&mut self, id: &str) -> Result<()> {
        if let Some(paths) = &self.paths {
            let _ = std::fs::remove_file(paths.transcript_file(id));
        }
        self.transcripts.retain(|t| t.id != id);
        self.queue.retain(|q| q != id);
        self.cancels.remove(id);
        Ok(())
    }

    pub fn cancel(&mut self, id: &str) {
        if let Some(flag) = self.cancels.get(id) {
            flag.store(true, std::sync::atomic::Ordering::SeqCst);
        }
        if self.queue.iter().any(|q| q == id) {
            self.queue.retain(|q| q != id);
            self.update(
                id,
                |t| {
                    t.status = STATUS_CANCELLED.into();
                    t.progress = 0.0;
                },
                true,
            );
        }
    }

    pub fn retry(&mut self, id: &str, options: Option<TranscriptOptions>) {
        self.cancels.remove(id);
        self.update(
            id,
            |t| {
                t.status = STATUS_QUEUED.into();
                t.segments.clear();
                t.progress = 0.0;
                t.error_message = None;
                t.notice = None;
                t.analysis_error = None;
                t.started_at = None;
                if let Some(options) = &options {
                    t.options = options.clone();
                }
            },
            true,
        );
        if !self.queue.iter().any(|q| q == id) {
            self.queue.push(id.to_string());
        }
    }

    pub fn summaries(&self) -> Vec<TranscriptSummary> {
        self.transcripts.iter().map(Transcript::summary).collect()
    }

    pub fn mark_interrupted(&mut self) {
        let mut changed = Vec::new();
        for (index, t) in self.transcripts.iter_mut().enumerate() {
            if status_is_active(&t.status) {
                t.status = STATUS_CANCELLED.into();
                t.segments.clear();
                t.progress = 0.0;
                changed.push(index);
            }
        }
        for index in changed {
            let snapshot = self.transcripts[index].clone();
            let _ = self.save(&snapshot);
        }
    }

    pub fn new_transcript(
        title: String,
        source_path: String,
        options: TranscriptOptions,
    ) -> Transcript {
        let mut t = Transcript::new(title, source_path, options);
        t.created_at = now_iso();
        t.id = new_id();
        t
    }
}
