use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use anyhow::{anyhow, bail, Result};
use whisper_rs::{
    get_lang_str, FullParams, SamplingStrategy, WhisperContext, WhisperContextParameters,
    WhisperSegment, WhisperTokenId,
};

use crate::models::{Segment, TranscriptOptions, Word};

pub struct Transcription {
    pub segments: Vec<Segment>,
    pub language: Option<String>,
}

pub fn transcribe(
    model_path: &Path,
    samples: &[f32],
    options: &TranscriptOptions,
    cancel: Arc<AtomicBool>,
    mut on_progress: impl FnMut(f64) + 'static,
) -> Result<Transcription> {
    if samples.is_empty() {
        bail!("В файле нет звука.");
    }
    let mut context_params = WhisperContextParameters::default();
    context_params.use_gpu(false);
    let ctx = WhisperContext::new_with_params(model_path, context_params)
        .map_err(|e| anyhow!("Не удалось загрузить модель: {e}"))?;
    let mut state = ctx
        .create_state()
        .map_err(|e| anyhow!("Не удалось создать состояние whisper: {e}"))?;

    let strategy = if options.high_accuracy {
        SamplingStrategy::BeamSearch {
            beam_size: 5,
            patience: -1.0,
        }
    } else {
        SamplingStrategy::Greedy { best_of: 1 }
    };
    let mut params = FullParams::new(strategy);
    let threads = std::thread::available_parallelism()
        .map(|n| n.get() as i32)
        .unwrap_or(4)
        .clamp(2, 8);
    params.set_n_threads(threads);
    params.set_translate(options.translate);
    params.set_print_progress(false);
    params.set_print_realtime(false);
    params.set_print_timestamps(false);
    params.set_print_special(false);
    params.set_suppress_nst(true);
    params.set_token_timestamps(true);
    params.set_no_context(false);
    if std::env::var("MURMUR_WHISPER_DEBUG").is_ok() {
        params.set_debug_mode(true);
        params.set_print_realtime(true);
    }
    if !options.prompt.trim().is_empty() {
        params.set_initial_prompt(&options.prompt);
    }
    let language = options.language.trim();
    if language.is_empty() || language == "auto" {
        params.set_language(None);
    } else {
        params.set_language(Some(language));
    }

    params.set_progress_callback_safe(move |progress| {
        on_progress((progress as f64 / 100.0).clamp(0.0, 1.0))
    });
    let abort_flag = cancel.clone();
    unsafe extern "C" fn abort_callback(user: *mut std::ffi::c_void) -> bool {
        let flag = &*(user as *const AtomicBool);
        flag.load(Ordering::SeqCst)
    }
    unsafe {
        params.set_abort_callback(Some(abort_callback));
        params.set_abort_callback_user_data(Arc::as_ptr(&abort_flag) as *mut std::ffi::c_void);
    }

    state
        .full(params, samples)
        .map_err(|e| anyhow!("Ошибка распознавания: {e}"))?;
    if cancel.load(Ordering::SeqCst) {
        bail!("cancelled");
    }

    let eot = ctx.token_eot();
    let mut segments = Vec::new();
    for segment in state.as_iter() {
        let text = segment
            .to_str_lossy()
            .map(|s| s.trim().to_string())
            .unwrap_or_default();
        if text.is_empty() {
            continue;
        }
        let start = segment.start_timestamp() as f64 / 100.0;
        let end = segment.end_timestamp() as f64 / 100.0;
        let words = build_words(&segment, eot);
        segments.push(Segment::new(start, end, text, words));
    }
    let language_id = state.full_lang_id_from_state();
    let language = get_lang_str(language_id).map(|s| s.to_string());
    Ok(Transcription { segments, language })
}

fn build_words(segment: &WhisperSegment<'_>, eot: WhisperTokenId) -> Option<Vec<Word>> {
    let mut words: Vec<Word> = Vec::new();
    let mut bytes: Vec<u8> = Vec::new();
    let mut start: i64 = 0;
    let mut end: i64 = 0;

    fn flush(words: &mut Vec<Word>, bytes: &mut Vec<u8>, start: &mut i64, end: &mut i64) {
        if bytes.is_empty() {
            return;
        }
        let text = String::from_utf8_lossy(bytes).to_string();
        if !text.trim().is_empty() {
            words.push(Word {
                text,
                start: *start as f64 / 100.0,
                end: *end as f64 / 100.0,
            });
        }
        bytes.clear();
    }

    for index in 0..segment.n_tokens() {
        let Some(token) = segment.get_token(index) else {
            continue;
        };
        let data = token.token_data();
        if data.id >= eot {
            continue;
        }
        let Ok(token_bytes) = token.to_bytes() else {
            continue;
        };
        if token_bytes.is_empty() {
            continue;
        }
        if token_bytes[0] == b' ' && !bytes.is_empty() {
            flush(&mut words, &mut bytes, &mut start, &mut end);
        }
        if bytes.is_empty() {
            start = data.t0;
        }
        bytes.extend_from_slice(token_bytes);
        end = data.t1;
    }
    flush(&mut words, &mut bytes, &mut start, &mut end);
    if words.is_empty() {
        None
    } else {
        Some(words)
    }
}
