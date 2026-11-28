use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Instant;

use anyhow::{anyhow, bail, Result};
use tauri::AppHandle;

use crate::audio;
use crate::paths::{timestamp_folder, AppPaths};

pub struct RecorderSession {
    pub folder: PathBuf,
    pub mic_path: Option<PathBuf>,
    pub system_path: Option<PathBuf>,
    pub started_at: Instant,
    running: Arc<AtomicBool>,
    mic_level: Arc<AtomicU32>,
    system_level: Arc<AtomicU32>,
    error: Arc<Mutex<Option<String>>>,
    handles: Vec<JoinHandle<()>>,
    record_mic: bool,
    record_system: bool,
}

pub struct FinishedRecording {
    pub output: PathBuf,
    pub mic: Option<PathBuf>,
    pub system: Option<PathBuf>,
    pub duration: f64,
}

impl RecorderSession {
    pub fn start(paths: &AppPaths, record_mic: bool, record_system: bool) -> Result<Self> {
        if !record_mic && !record_system {
            bail!("Включите микрофон или звук собеседников.");
        }
        let folder = paths.recordings.join(timestamp_folder());
        std::fs::create_dir_all(&folder)?;
        crate::logging::write(
            "recorder",
            format!(
                "start mic={record_mic} system={record_system} folder={}",
                folder.display()
            ),
        );
        let mic_path = (record_mic).then(|| folder.join("mic.wav"));
        let system_path = (record_system).then(|| folder.join("system.wav"));
        let running = Arc::new(AtomicBool::new(true));
        let mic_level = Arc::new(AtomicU32::new(0));
        let system_level = Arc::new(AtomicU32::new(0));
        let error = Arc::new(Mutex::new(None));
        let mut handles = Vec::new();

        #[cfg(windows)]
        {
            if let Some(path) = &mic_path {
                let running = running.clone();
                let level = mic_level.clone();
                let error = error.clone();
                let path = path.clone();
                handles.push(std::thread::spawn(move || {
                    if let Err(err) = capture_device(false, &path, running, level) {
                        crate::logging::write("recorder", format!("mic error: {err:#}"));
                        if let Ok(mut slot) = error.lock() {
                            *slot = Some(err.to_string());
                        }
                    }
                }));
            }
            if let Some(path) = &system_path {
                let running = running.clone();
                let level = system_level.clone();
                let error = error.clone();
                let path = path.clone();
                handles.push(std::thread::spawn(move || {
                    if let Err(err) = capture_device(true, &path, running, level) {
                        crate::logging::write("recorder", format!("system error: {err:#}"));
                        if let Ok(mut slot) = error.lock() {
                            *slot = Some(err.to_string());
                        }
                    }
                }));
            }
        }

        #[cfg(not(windows))]
        {
            let _ = (&mic_path, &system_path, &mic_level, &system_level, &error);
            bail!("Запись созвонов доступна в Windows-версии Murmur.");
        }

        Ok(Self {
            folder,
            mic_path,
            system_path,
            started_at: Instant::now(),
            running,
            mic_level,
            system_level,
            error,
            handles,
            record_mic,
            record_system,
        })
    }

    pub fn elapsed(&self) -> f64 {
        self.started_at.elapsed().as_secs_f64()
    }

    pub fn levels(&self) -> (f32, f32) {
        (
            f32::from_bits(self.mic_level.load(Ordering::Relaxed)),
            f32::from_bits(self.system_level.load(Ordering::Relaxed)),
        )
    }

    pub fn error(&self) -> Option<String> {
        self.error.lock().ok().and_then(|e| e.clone())
    }

    pub fn stop(mut self, app: &AppHandle) -> Result<FinishedRecording> {
        let duration = self.elapsed();
        self.running.store(false, Ordering::SeqCst);
        for handle in self.handles.drain(..) {
            let _ = handle.join();
        }
        let mic = self
            .mic_path
            .take()
            .filter(|p| p.is_file())
            .filter(|_| self.record_mic);
        let system = self
            .system_path
            .take()
            .filter(|p| p.is_file())
            .filter(|_| self.record_system);
        let tracks: Vec<PathBuf> = [mic.clone(), system.clone()]
            .into_iter()
            .flatten()
            .collect();
        if tracks.is_empty() {
            let error = self.error();
            bail!(error.unwrap_or_else(|| "Не удалось записать звук.".into()));
        }
        let output = self.folder.join("Созвон.m4a");
        audio::mix_tracks(app, &tracks, &output)?;
        Ok(FinishedRecording {
            output,
            mic,
            system,
            duration,
        })
    }
}

#[cfg(windows)]
fn capture_device(
    system: bool,
    path: &std::path::Path,
    running: Arc<AtomicBool>,
    level: Arc<AtomicU32>,
) -> Result<()> {
    use std::collections::VecDeque;
    use wasapi::{
        initialize_mta, AudioClient, DeviceEnumerator, Direction, SampleType, StreamMode,
        WaveFormat,
    };

    initialize_mta().ok().map_err(|e| anyhow!("WASAPI: {e}"))?;
    let enumerator = DeviceEnumerator::new().map_err(|e| anyhow!("WASAPI: {e}"))?;
    let direction = if system {
        Direction::Render
    } else {
        Direction::Capture
    };
    let device = enumerator
        .get_default_device(direction)
        .map_err(|e| anyhow!("Не найдено устройство вывода/микрофон: {e}"))?;
    let mut client: AudioClient = device
        .get_iaudioclient()
        .map_err(|e| anyhow!("WASAPI: {e}"))?;
    let format = WaveFormat::new(32, 32, SampleType::Float, 48_000, 2, None);
    let (period, _min) = client
        .get_device_period()
        .map_err(|e| anyhow!("WASAPI: {e}"))?;
    let mode = StreamMode::EventsShared {
        autoconvert: true,
        buffer_duration_hns: period,
    };
    client
        .initialize_client(&format, Direction::Capture, mode, None)
        .map_err(|e| anyhow!("WASAPI: {e}"))?;
    let event = client
        .set_get_eventhandle()
        .map_err(|e| anyhow!("WASAPI: {e}"))?;
    let capture = client
        .get_audiocaptureclient()
        .map_err(|e| anyhow!("WASAPI: {e}"))?;
    let spec = hound::WavSpec {
        channels: 2,
        sample_rate: 48_000,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    let mut writer = hound::WavWriter::create(path, spec).map_err(|e| anyhow!("WAV: {e}"))?;
    let mut queue: VecDeque<u8> = VecDeque::new();
    client.start_stream().map_err(|e| anyhow!("WASAPI: {e}"))?;

    while running.load(Ordering::SeqCst) {
        let frames = capture
            .get_next_packet_size()
            .map_err(|e| anyhow!("WASAPI: {e}"))?
            .unwrap_or(0);
        if frames > 0 {
            capture
                .read_from_device_to_deque(&mut queue)
                .map_err(|e| anyhow!("WASAPI: {e}"))?;
        }
        let frame_bytes = 8usize; // 2 channels × 4-byte float
        let complete = queue.len() / frame_bytes;
        if complete > 0 {
            let mut sum = 0.0f64;
            let mut count = 0usize;
            for _ in 0..complete {
                for _ in 0..2 {
                    if queue.len() < 4 {
                        break;
                    }
                    let bytes: [u8; 4] = [
                        queue.pop_front().unwrap_or(0),
                        queue.pop_front().unwrap_or(0),
                        queue.pop_front().unwrap_or(0),
                        queue.pop_front().unwrap_or(0),
                    ];
                    let sample = f32::from_le_bytes(bytes).clamp(-1.0, 1.0);
                    sum += (sample as f64) * (sample as f64);
                    count += 1;
                    let pcm = (sample * 32767.0) as i16;
                    writer.write_sample(pcm).map_err(|e| anyhow!("WAV: {e}"))?;
                }
            }
            if count > 0 {
                let rms = (sum / count as f64).sqrt() as f32;
                level.store(rms.min(1.0).to_bits(), Ordering::Relaxed);
            }
        }
        let _ = event.wait_for_event(200);
    }

    client.stop_stream().map_err(|e| anyhow!("WASAPI: {e}"))?;
    writer.finalize().map_err(|e| anyhow!("WAV: {e}"))?;
    Ok(())
}
