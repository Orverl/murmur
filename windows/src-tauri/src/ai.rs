use std::collections::HashMap;
use std::io::{BufRead, BufReader};
use std::process::{Child, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter};

use crate::settings::Settings;
use crate::tools::ollama_binary;

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AiStatus {
    pub state: String,
    pub model: String,
    pub installed_models: Vec<String>,
    pub error: Option<String>,
    pub progress: Option<f64>,
}

impl AiStatus {
    fn new(model: &str) -> Self {
        Self {
            state: "checking".into(),
            model: model.to_string(),
            installed_models: Vec::new(),
            error: None,
            progress: None,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ChatMessage {
    pub role: String,
    pub content: String,
}

pub struct AiEngine {
    client: reqwest::blocking::Client,
    status: Mutex<AiStatus>,
    server: Mutex<Option<Child>>,
    cancels: Mutex<HashMap<String, Arc<AtomicBool>>>,
}

impl AiEngine {
    pub fn new(settings: &Settings) -> Self {
        let model = settings.string("ollamaModel", "qwen3:8b");
        Self {
            client: reqwest::blocking::Client::builder()
                .timeout(Duration::from_secs(120))
                .build()
                .unwrap_or_else(|_| reqwest::blocking::Client::new()),
            status: Mutex::new(AiStatus::new(&model)),
            server: Mutex::new(None),
            cancels: Mutex::new(HashMap::new()),
        }
    }

    pub fn status(&self) -> AiStatus {
        self.status
            .lock()
            .map(|s| s.clone())
            .unwrap_or_else(|_| AiStatus::new("qwen3:8b"))
    }

    pub fn model(&self) -> String {
        self.status
            .lock()
            .map(|s| s.model.clone())
            .unwrap_or_else(|_| "qwen3:8b".into())
    }

    pub fn set_model(&self, model: &str) {
        if let Ok(mut status) = self.status.lock() {
            status.model = model.to_string();
            status.state = "checking".into();
        }
    }

    pub fn is_ready(&self) -> bool {
        self.status
            .lock()
            .map(|s| s.state == "ready")
            .unwrap_or(false)
    }

    pub fn shutdown(&self) {
        if let Ok(mut server) = self.server.lock() {
            if let Some(mut child) = server.take() {
                let _ = child.kill();
                let _ = child.wait();
            }
        }
    }

    fn base_url(settings: &Settings) -> String {
        let url = settings.string("ollamaURL", "http://127.0.0.1:11434");
        url.trim_end_matches('/').to_string()
    }

    fn emit(app: &AppHandle, status: &AiStatus) {
        let _ = app.emit("ai-status", status);
    }

    fn set_status(
        &self,
        app: &AppHandle,
        state: &str,
        error: Option<String>,
        progress: Option<f64>,
    ) {
        let snapshot = if let Ok(mut status) = self.status.lock() {
            status.state = state.to_string();
            status.error = error;
            status.progress = progress;
            status.clone()
        } else {
            return;
        };
        Self::emit(app, &snapshot);
    }

    pub fn prepare(&self, app: &AppHandle, settings: &Settings) {
        self.set_status(app, "checking", None, None);
        let mut tags = self.ping(settings);
        if tags.is_none() {
            if let Some(binary) = ollama_binary() {
                self.start_server(&binary);
                for _ in 0..40 {
                    std::thread::sleep(Duration::from_millis(250));
                    if let Some(found) = self.ping(settings) {
                        tags = Some(found);
                        break;
                    }
                }
            }
        }
        let Some(tags) = tags else {
            self.set_status(
                app,
                "notInstalled",
                Some(
                    "Не удалось запустить Ollama. Установите его с ollama.com/download/windows"
                        .into(),
                ),
                None,
            );
            return;
        };
        let model = self.model();
        let ready = tags
            .iter()
            .any(|name| name == &model || name == &format!("{model}:latest"));
        if let Ok(mut status) = self.status.lock() {
            status.installed_models = tags;
            status.model = model;
        }
        if ready {
            self.set_status(app, "ready", None, None);
        } else {
            self.set_status(app, "needsModel", None, None);
        }
    }

    fn ping(&self, settings: &Settings) -> Option<Vec<String>> {
        let url = format!("{}/api/tags", Self::base_url(settings));
        let response = self
            .client
            .get(url)
            .timeout(Duration::from_secs(2))
            .send()
            .ok()?;
        if !response.status().is_success() {
            return None;
        }
        let value: Value = response.json().ok()?;
        Some(
            value
                .get("models")
                .and_then(Value::as_array)
                .map(|items| {
                    items
                        .iter()
                        .filter_map(|item| {
                            item.get("name").and_then(Value::as_str).map(str::to_string)
                        })
                        .collect()
                })
                .unwrap_or_default(),
        )
    }

    fn start_server(&self, binary: &std::path::Path) {
        let mut command = crate::tools::command(binary);
        command
            .arg("serve")
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        if let Ok(mut server) = self.server.lock() {
            if server.is_none() {
                if let Ok(child) = command.spawn() {
                    *server = Some(child);
                }
            }
        }
    }

    pub fn download_model(
        &self,
        app: &AppHandle,
        settings: &Settings,
        model: &str,
        cancel: Arc<AtomicBool>,
    ) -> Result<()> {
        self.set_status(app, "downloading", None, Some(0.0));
        let url = format!("{}/api/pull", Self::base_url(settings));
        let body = json!({ "model": model, "stream": true });
        let response = self
            .client
            .post(url)
            .json(&body)
            .timeout(Duration::from_secs(3600))
            .send()?;
        if !response.status().is_success() {
            let text = response.text().unwrap_or_default();
            self.set_status(
                app,
                "failed",
                Some(format!("Не удалось скачать модель: {text}")),
                None,
            );
            bail!("Не удалось скачать модель: {}", text.trim());
        }
        let reader = BufReader::new(response);
        for line in reader.lines() {
            if cancel.load(Ordering::SeqCst) {
                bail!("cancelled");
            }
            let line = line?;
            let Ok(value) = serde_json::from_str::<Value>(&line) else {
                continue;
            };
            if let Some(error) = value.get("error").and_then(Value::as_str) {
                self.set_status(app, "failed", Some(error.to_string()), None);
                bail!("{}", error);
            }
            let completed = value.get("completed").and_then(Value::as_f64);
            let total = value.get("total").and_then(Value::as_f64);
            if let (Some(done), Some(total)) = (completed, total) {
                if total > 0.0 {
                    let progress = (done / total).clamp(0.0, 1.0);
                    self.set_status(app, "downloading", None, Some(progress));
                }
            }
        }
        self.prepare(app, settings);
        Ok(())
    }

    pub fn complete(
        &self,
        settings: &Settings,
        model: &str,
        system: &str,
        user: &str,
        schema: Option<&Value>,
        temperature: f64,
        cancel: Option<&AtomicBool>,
    ) -> Result<String> {
        let messages = vec![
            ChatMessage {
                role: "system".into(),
                content: system.to_string(),
            },
            ChatMessage {
                role: "user".into(),
                content: user.to_string(),
            },
        ];
        self.stream(
            settings,
            model,
            &messages,
            schema,
            temperature,
            cancel,
            &mut |_| {},
        )
    }

    pub fn chat(
        &self,
        settings: &Settings,
        model: &str,
        messages: &[ChatMessage],
        cancel: Option<&AtomicBool>,
        on_delta: &mut dyn FnMut(&str),
    ) -> Result<()> {
        self.stream(settings, model, messages, None, 0.3, cancel, on_delta)
            .map(|_| ())
    }

    fn stream(
        &self,
        settings: &Settings,
        model: &str,
        messages: &[ChatMessage],
        schema: Option<&Value>,
        temperature: f64,
        cancel: Option<&AtomicBool>,
        on_delta: &mut dyn FnMut(&str),
    ) -> Result<String> {
        let url = format!("{}/api/chat", Self::base_url(settings));
        let mut body = json!({
            "model": model,
            "stream": true,
            "think": false,
            "keep_alive": "10m",
            "options": { "num_ctx": 8192, "temperature": temperature },
            "messages": messages,
        });
        if let Some(schema) = schema {
            if let Some(object) = body.as_object_mut() {
                object.insert("format".into(), schema.clone());
            }
        }
        let response = self
            .client
            .post(&url)
            .json(&body)
            .timeout(Duration::from_secs(900))
            .send()?;
        if !response.status().is_success() {
            let text = response.text().unwrap_or_default();
            bail!("Ollama: {}", text.trim());
        }
        let mut text = String::new();
        let reader = BufReader::new(response);
        for line in reader.lines() {
            if let Some(flag) = cancel {
                if flag.load(Ordering::SeqCst) {
                    bail!("cancelled");
                }
            }
            let line = line?;
            if line.trim().is_empty() {
                continue;
            }
            let Ok(value) = serde_json::from_str::<Value>(&line) else {
                continue;
            };
            if let Some(error) = value.get("error").and_then(Value::as_str) {
                bail!("{}", error);
            }
            if let Some(piece) = value
                .get("message")
                .and_then(|m| m.get("content"))
                .and_then(Value::as_str)
            {
                if !piece.is_empty() {
                    text.push_str(piece);
                    on_delta(piece);
                }
            }
            if value.get("done").and_then(Value::as_bool).unwrap_or(false) {
                break;
            }
        }
        Ok(strip_thinking(&text))
    }

    pub fn complete_json(
        &self,
        settings: &Settings,
        model: &str,
        system: &str,
        user: &str,
        schema: &Value,
        temperature: f64,
        cancel: Option<&AtomicBool>,
    ) -> Result<Value> {
        let text = self.complete(
            settings,
            model,
            system,
            user,
            Some(schema),
            temperature,
            cancel,
        )?;
        parse_json(&text)
    }

    pub fn register_cancel(&self, key: &str) -> Arc<AtomicBool> {
        let flag = Arc::new(AtomicBool::new(false));
        if let Ok(mut cancels) = self.cancels.lock() {
            cancels.insert(key.to_string(), flag.clone());
        }
        flag
    }

    pub fn cancel(&self, key: &str) {
        if let Ok(cancels) = self.cancels.lock() {
            if let Some(flag) = cancels.get(key) {
                flag.store(true, Ordering::SeqCst);
            }
        }
    }

    pub fn clear_cancel(&self, key: &str) {
        if let Ok(mut cancels) = self.cancels.lock() {
            cancels.remove(key);
        }
    }
}

pub fn recommended_models() -> Vec<(String, String, String, String)> {
    vec![
        (
            "qwen3:8b".into(),
            "Qwen3 8B".into(),
            "5,2 ГБ".into(),
            "Рекомендуется: хорошо понимает русский".into(),
        ),
        (
            "qwen3:4b".into(),
            "Qwen3 4B".into(),
            "2,6 ГБ".into(),
            "Быстрее и легче, чуть проще ответы".into(),
        ),
        (
            "qwen3:14b".into(),
            "Qwen3 14B".into(),
            "9,3 ГБ".into(),
            "Умнее, но нужно 24+ ГБ памяти".into(),
        ),
    ]
}

pub fn strip_thinking(text: &str) -> String {
    let mut out = text.to_string();
    while let Some(open) = out.find("<think") {
        if let Some(close_rel) = out[open..].find("</think") {
            let close = open + close_rel + "</think".len();
            let close = out[close..]
                .find('>')
                .map(|i| close + i + 1)
                .unwrap_or(out.len());
            out.replace_range(open..close, "");
        } else {
            out.truncate(open);
            break;
        }
    }
    out.trim().to_string()
}

pub fn parse_json(text: &str) -> Result<Value> {
    let cleaned = text.trim();
    let cleaned = cleaned
        .strip_prefix("```json")
        .or_else(|| cleaned.strip_prefix("```"))
        .unwrap_or(cleaned)
        .strip_suffix("```")
        .unwrap_or(cleaned)
        .trim();
    if let Ok(value) = serde_json::from_str::<Value>(cleaned) {
        return Ok(value);
    }
    let start = cleaned.find(['{', '[']).ok_or_else(|| {
        anyhow!(
            "ИИ вернул не JSON: {}",
            cleaned.chars().take(200).collect::<String>()
        )
    })?;
    let end = cleaned
        .rfind(['}', ']'])
        .ok_or_else(|| anyhow!("ИИ вернул неполный JSON"))?;
    serde_json::from_str(&cleaned[start..=end])
        .map_err(|e| anyhow!("Не удалось разобрать ответ ИИ: {e}"))
}
