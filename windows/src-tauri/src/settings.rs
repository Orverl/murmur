use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::Arc;

use anyhow::Result;
use serde_json::{Map, Value};

use crate::paths::AppPaths;

pub type SharedSettings = Arc<std::sync::Mutex<Settings>>;

#[derive(Clone, Debug)]
pub struct Settings {
    path: PathBuf,
    values: Map<String, Value>,
}

impl Settings {
    pub fn load(paths: &AppPaths) -> Self {
        let path = paths.root.join("settings.json");
        let mut values = defaults();
        if let Ok(text) = std::fs::read_to_string(&path) {
            if let Ok(Value::Object(saved)) = serde_json::from_str::<Value>(&text) {
                for (key, value) in saved {
                    values.insert(key, value);
                }
            }
        }
        Self { path, values }
    }

    pub fn save(&self) -> Result<()> {
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let tmp = self.path.with_extension("json.tmp");
        std::fs::write(
            &tmp,
            serde_json::to_vec_pretty(&Value::Object(self.values.clone()))?,
        )?;
        std::fs::rename(tmp, &self.path)?;
        Ok(())
    }

    pub fn get(&self, key: &str) -> Option<&Value> {
        self.values.get(key)
    }

    pub fn all(&self) -> Value {
        Value::Object(self.values.clone())
    }

    pub fn merge(&mut self, values: Map<String, Value>) -> Result<()> {
        for (key, value) in values {
            self.values.insert(key, value);
        }
        self.save()
    }

    pub fn set(&mut self, key: &str, value: Value) -> Result<()> {
        self.values.insert(key.to_string(), value);
        self.save()
    }

    pub fn string(&self, key: &str, fallback: &str) -> String {
        self.values
            .get(key)
            .and_then(Value::as_str)
            .map(str::to_string)
            .unwrap_or_else(|| fallback.to_string())
    }

    pub fn bool(&self, key: &str, fallback: bool) -> bool {
        self.values
            .get(key)
            .and_then(Value::as_bool)
            .unwrap_or(fallback)
    }

    pub fn i64(&self, key: &str, fallback: i64) -> i64 {
        self.values
            .get(key)
            .and_then(Value::as_i64)
            .unwrap_or(fallback)
    }

    pub fn f64(&self, key: &str, fallback: f64) -> f64 {
        self.values
            .get(key)
            .and_then(Value::as_f64)
            .unwrap_or(fallback)
    }

    pub fn download_folder(&self) -> Option<PathBuf> {
        let value = self.string("downloadFolder", "");
        if value.trim().is_empty() {
            None
        } else {
            Some(PathBuf::from(value))
        }
    }
}

pub fn defaults() -> Map<String, Value> {
    let mut m = BTreeMap::<&str, Value>::new();
    m.insert("modelID", Value::String("large-v3-turbo-q5".into()));
    m.insert("language", Value::String("auto".into()));
    m.insert("translate", Value::Bool(false));
    m.insert("highAccuracy", Value::Bool(false));
    m.insert("prompt", Value::String(String::new()));
    m.insert("ollamaURL", Value::String("http://127.0.0.1:11434".into()));
    m.insert("ollamaModel", Value::String("qwen3:8b".into()));
    m.insert("textSize", Value::from(15));
    m.insert("diarize", Value::Bool(true));
    m.insert("speakerCount", Value::from(0));
    m.insert("downloadFolder", Value::String(String::new()));
    m.insert("autoAnalyze", Value::Bool(true));
    m.insert("appearance", Value::String("system".into()));
    m.insert("accent", Value::String("violet".into()));
    m.insert("openTab", Value::String("smart".into()));
    m.insert("followPlayback", Value::Bool(true));
    m.insert("doneSound", Value::Bool(true));
    m.insert("doneNotify", Value::Bool(true));
    m.insert("menuBar", Value::Bool(true));
    m.insert("clip.style", Value::String("karaoke".into()));
    m.insert("clip.position", Value::String("lower".into()));
    m.insert("clip.textScale", Value::from(1.0));
    m.insert("clip.fade", Value::Bool(true));
    m.insert("clip.zoomStyle", Value::String("smooth".into()));
    m.insert("clip.showTitle", Value::Bool(true));
    m.insert("clip.follow", Value::Bool(true));
    m.insert("onboarded", Value::Bool(false));
    m.into_iter().map(|(k, v)| (k.to_string(), v)).collect()
}
