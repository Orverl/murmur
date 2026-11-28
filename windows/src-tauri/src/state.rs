use std::collections::HashMap;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};

use crate::ai::AiEngine;
use crate::downloader::DownloadStore;
use crate::library::Library;
use crate::paths::AppPaths;
use crate::recorder::RecorderSession;
use crate::settings::Settings;

pub struct AppState {
    pub paths: AppPaths,
    pub library: Arc<Mutex<Library>>,
    pub settings: Arc<Mutex<Settings>>,
    pub ai: Arc<AiEngine>,
    pub model_cancels: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    pub recorder: Arc<Mutex<Option<RecorderSession>>>,
    pub downloads: Arc<Mutex<DownloadStore>>,
    pub download_pids: Arc<Mutex<HashMap<String, u32>>>,
    pub ytdlp_cancel: Arc<Mutex<Option<Arc<AtomicBool>>>>,
    pub clip_cancels: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
}

impl AppState {
    pub fn new() -> Self {
        let paths = AppPaths::new();
        let settings = Settings::load(&paths);
        let mut library = Library::load(&paths);
        library.mark_interrupted();
        let ai = Arc::new(AiEngine::new(&settings));
        let downloads = Arc::new(Mutex::new(DownloadStore::load(&paths)));
        Self {
            paths,
            library: Arc::new(Mutex::new(library)),
            settings: Arc::new(Mutex::new(settings)),
            ai,
            model_cancels: Arc::new(Mutex::new(HashMap::new())),
            recorder: Arc::new(Mutex::new(None)),
            downloads,
            download_pids: Arc::new(Mutex::new(HashMap::new())),
            ytdlp_cancel: Arc::new(Mutex::new(None)),
            clip_cancels: Arc::new(Mutex::new(HashMap::new())),
        }
    }
}
