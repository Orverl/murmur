import { invoke } from "@tauri-apps/api/core";
import type {
  AiStatus,
  Bootstrap,
  ChatMessage,
  ClipOptions,
  DownloadJob,
  DownloadOptions,
  Highlight,
  MediaInfo,
  RecorderState,
  Settings,
  Transcript,
  TranscriptOptions,
  TranscriptSummary,
  WhisperModel,
} from "./types";

export const api = {
  bootstrap: () => invoke<Bootstrap>("get_bootstrap"),
  listTranscripts: () => invoke<TranscriptSummary[]>("list_transcripts"),
  getTranscript: (id: string) => invoke<Transcript | null>("get_transcript", { id }),
  addFiles: (paths: string[], options?: TranscriptOptions) =>
    invoke<string[]>("add_files", { paths, options }),
  cancelTranscript: (id: string) => invoke<void>("cancel_transcript", { id }),
  retryTranscript: (id: string, options?: TranscriptOptions) =>
    invoke<void>("retry_transcript", { id, options }),
  deleteTranscript: (id: string) => invoke<void>("delete_transcript", { id }),
  toggleFavorite: (id: string) => invoke<void>("toggle_favorite", { id }),
  renameTranscript: (id: string, title: string) => invoke<void>("rename_transcript", { id, title }),
  renameSpeaker: (id: string, speaker: number, name: string) =>
    invoke<void>("rename_speaker", { id, speaker, name }),
  setAdsCut: (id: string, cut: boolean) => invoke<void>("set_ads_cut", { id, cut }),
  dismissAd: (id: string, time: number) => invoke<void>("dismiss_ad", { id, time }),
  updateHighlight: (id: string, highlight: Highlight) =>
    invoke<void>("update_highlight", { id, highlight }),
  addHighlight: (id: string, start: number, end: number) =>
    invoke<Highlight>("add_highlight", { id, start, end }),
  deleteHighlight: (id: string, highlightId: string) =>
    invoke<void>("delete_highlight", { id, highlightId }),
  analyze: (id: string) => invoke<void>("analyze_transcript", { id }),
  cancelAnalysis: (id: string) => invoke<void>("cancel_analysis", { id }),
  translate: (id: string, language: string) =>
    invoke<void>("translate_transcript", { id, language }),
  cancelTranslation: (id: string) => invoke<void>("cancel_translation", { id }),
  chatSend: (requestId: string, transcriptId: string, messages: ChatMessage[]) =>
    invoke<void>("chat_send", { requestId, transcriptId, messages }),
  chatCancel: (requestId: string) => invoke<void>("chat_cancel", { requestId }),
  aiStatus: () => invoke<AiStatus>("ai_status"),
  aiPrepare: () => invoke<void>("ai_prepare"),
  aiSetModel: (model: string) => invoke<void>("ai_set_model", { model }),
  aiDownloadModel: (model: string) => invoke<void>("ai_download_model", { model }),
  aiCancelDownload: () => invoke<void>("ai_cancel_download"),
  getModels: () => invoke<WhisperModel[]>("get_models"),
  downloadModel: (id: string) => invoke<void>("download_model", { id }),
  cancelModelDownload: (id: string) => invoke<void>("cancel_model_download", { id }),
  deleteModel: (id: string) => invoke<void>("delete_model", { id }),
  waveform: (id: string) => invoke<number[]>("get_waveform", { id }),
  exportTranscript: (id: string, format: string, path: string) =>
    invoke<void>("export_transcript", { id, format, path }),
  defaultExportName: (id: string, format: string) =>
    invoke<string>("default_export_name", { id, format }),
  saveSettings: (values: Partial<Settings>) => invoke<void>("save_settings", { values }),
  getSettings: () => invoke<Settings>("get_settings"),
  getPaths: () => invoke<{ root: string; clips: string; downloads: string }>("get_paths"),
  optionsFromSettings: () => invoke<TranscriptOptions>("options_from_settings"),
  recorderStart: (mic: boolean, system: boolean) =>
    invoke<RecorderState>("recorder_start", { mic, system }),
  recorderStop: () => invoke<void>("recorder_stop"),
  recorderLevels: () => invoke<RecorderState>("recorder_levels"),
  probeUrl: (url: string) => invoke<MediaInfo>("probe_url", { url }),
  startDownload: (info: MediaInfo, options: DownloadOptions) =>
    invoke<string>("start_download", { info, options }),
  listDownloads: () => invoke<DownloadJob[]>("list_downloads"),
  cancelDownload: (id: string) => invoke<void>("cancel_download", { id }),
  removeDownload: (id: string) => invoke<void>("remove_download", { id }),
  clearDownloads: () => invoke<void>("clear_downloads"),
  downloadsFolder: () => invoke<string>("downloads_folder"),
  toolsStatus: () =>
    invoke<{
      ytdlp: boolean;
      ytdlpVersion?: string;
      ffmpeg: boolean;
      ffmpegVersion?: string;
    }>("tools_status"),
  installYtdlp: () => invoke<void>("install_ytdlp"),
  cancelYtdlpInstall: () => invoke<void>("cancel_ytdlp_install"),
  clipCaptions: (id: string, highlightId: string, options: ClipOptions) =>
    invoke<import("./types").CaptionGroup[]>("clip_captions", { id, highlightId, options }),
  renderClip: (id: string, highlightId: string, options: ClipOptions, path: string) =>
    invoke<string>("render_clip", { id, highlightId, options, path }),
  cancelClip: (id: string) => invoke<void>("cancel_clip", { id }),
  clipsFolder: () => invoke<string>("clips_folder"),
  defaultClipName: (id: string, highlightId: string) =>
    invoke<string>("default_clip_name", { id, highlightId }),
};
