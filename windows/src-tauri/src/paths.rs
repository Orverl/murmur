use std::path::{Path, PathBuf};

use std::sync::OnceLock;

static DATA_ROOT: OnceLock<PathBuf> = OnceLock::new();

pub fn init_data_root() {
    let root = std::env::var_os("MURMUR_DATA_DIR")
        .map(PathBuf::from)
        .or_else(|| dirs::data_dir().map(|p| p.join("Murmur")))
        .unwrap_or_else(|| PathBuf::from("Murmur"));
    let _ = DATA_ROOT.set(root);
}

#[derive(Clone, Debug)]
pub struct AppPaths {
    pub root: PathBuf,
    pub transcripts: PathBuf,
    pub models: PathBuf,
    pub recordings: PathBuf,
    pub clips: PathBuf,
    pub tools: PathBuf,
    pub diarization_models: PathBuf,
    pub waveforms: PathBuf,
    pub downloads: PathBuf,
    pub legacy_models: PathBuf,
}

impl AppPaths {
    pub fn new() -> Self {
        init_data_root();
        let root = DATA_ROOT
            .get()
            .cloned()
            .unwrap_or_else(|| PathBuf::from("Murmur"));
        let clips = dirs::video_dir()
            .unwrap_or_else(|| root.join("Clips"))
            .join("Murmur Clips");
        let downloads = dirs::download_dir()
            .unwrap_or_else(|| root.join("Downloads"))
            .join("Murmur");
        let paths = Self {
            transcripts: root.join("Transcripts"),
            models: root.join("Models"),
            recordings: root.join("Recordings"),
            tools: root.join("Tools"),
            diarization_models: root.join("Models").join("Speakers"),
            waveforms: root.join("Waveforms"),
            legacy_models: dirs::home_dir().unwrap_or_default().join("whisper-models"),
            root,
            clips,
            downloads,
        };
        paths.ensure();
        paths
    }

    pub fn ensure(&self) {
        for dir in [
            &self.root,
            &self.transcripts,
            &self.models,
            &self.recordings,
            &self.clips,
            &self.tools,
            &self.diarization_models,
            &self.waveforms,
            &self.downloads,
        ] {
            let _ = std::fs::create_dir_all(dir);
        }
    }

    pub fn transcript_file(&self, id: &str) -> PathBuf {
        self.transcripts.join(format!("{}.json", id.to_uppercase()))
    }

    pub fn model_path(&self, file: &str) -> PathBuf {
        self.models.join(file)
    }

    pub fn waveform_cache(&self, id: &str) -> PathBuf {
        self.waveforms.join(format!("{}.bin", id.to_uppercase()))
    }

    pub fn download_folder(&self, custom: Option<&str>) -> PathBuf {
        match custom {
            Some(value) if !value.trim().is_empty() => PathBuf::from(value),
            _ => self.downloads.clone(),
        }
    }
}

pub fn timestamp_folder() -> String {
    chrono::Local::now().format("%Y-%m-%d %H-%M-%S").to_string()
}

pub fn display_path(path: &Path) -> String {
    path.to_string_lossy().to_string()
}
