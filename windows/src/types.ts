export interface Word {
  text: string;
  start: number;
  end: number;
}

export interface Segment {
  id: string;
  start: number;
  end: number;
  text: string;
  words?: Word[];
  speaker?: number;
  translation?: string;
}

export interface Chapter {
  start: number;
  title: string;
}

export interface AdRange {
  start: number;
  end: number;
  reason: string;
  source: string;
}

export interface Highlight {
  id: string;
  start: number;
  end: number;
  title: string;
  hook: string;
  score: number;
}

export interface Analysis {
  summary: string;
  keyPoints: string[];
  actionItems: string[];
  chapters: Chapter[];
  ads: AdRange[];
  highlights: Highlight[];
}

export interface TranscriptOptions {
  modelID: string;
  language: string;
  translate: boolean;
  highAccuracy: boolean;
  prompt: string;
  diarize: boolean;
  speakerCount: number;
}

export interface Transcript {
  id: string;
  title: string;
  sourcePath: string;
  createdAt: string;
  options: TranscriptOptions;
  status: string;
  progress: number;
  startedAt?: string;
  processingTime?: number;
  duration?: number;
  hasVideo: boolean;
  detectedLanguage?: string;
  errorMessage?: string;
  segments: Segment[];
  summary?: string;
  speakerNames?: Record<string, string>;
  notice?: string;
  analysis?: Analysis;
  analysisProgress?: number;
  analysisError?: string;
  adsCutStored: boolean;
  translationLanguage?: string;
  translationProgress?: number;
  favorite: boolean;
  micTrackPath?: string;
  systemTrackPath?: string;
}

export interface TranscriptSummary {
  id: string;
  title: string;
  sourcePath: string;
  createdAt: string;
  status: string;
  progress: number;
  duration?: number;
  hasVideo: boolean;
  kind: "call" | "video" | "audio";
  favorite: boolean;
  analysisProgress?: number;
  analysisError?: string;
  errorMessage?: string;
  translationProgress?: number;
  hasAnalysis: boolean;
  hasSpeakers: boolean;
  sourceExists: boolean;
}

export interface Language {
  code: string;
  name: string;
}

export interface WhisperModel {
  id: string;
  name: string;
  file: string;
  sizeMb: number;
  speed: number;
  quality: number;
  note: string;
  installed: boolean;
}

export interface AiStatus {
  state: "checking" | "notInstalled" | "needsModel" | "downloading" | "ready" | "failed";
  model: string;
  installedModels: string[];
  error?: string;
  progress?: number;
}

export interface PathsPayload {
  root: string;
  clips: string;
  downloads: string;
}

export interface Bootstrap {
  transcripts: TranscriptSummary[];
  settings: Settings;
  languages: Language[];
  models: WhisperModel[];
  ai: AiStatus;
  platform: string;
  version: string;
  paths: PathsPayload;
  aiRecommended: [string, string, string, string][];
}

export interface Settings {
  modelID: string;
  language: string;
  translate: boolean;
  highAccuracy: boolean;
  prompt: string;
  ollamaURL: string;
  ollamaModel: string;
  textSize: number;
  diarize: boolean;
  speakerCount: number;
  downloadFolder: string;
  autoAnalyze: boolean;
  appearance: "system" | "light" | "dark";
  accent: string;
  openTab: "smart" | "overview" | "transcript";
  followPlayback: boolean;
  doneSound: boolean;
  doneNotify: boolean;
  menuBar: boolean;
  onboarded: boolean;
  "clip.style": string;
  "clip.position": string;
  "clip.textScale": number;
  "clip.fade": boolean;
  "clip.zoomStyle": string;
  "clip.showTitle": boolean;
  "clip.follow": boolean;
  [key: string]: unknown;
}

export interface MediaInfo {
  url: string;
  title: string;
  uploader?: string;
  duration?: number;
  thumbnail?: string;
  site?: string;
  isPlaylist: boolean;
  entryCount: number;
  heights: number[];
}

export interface DownloadOptions {
  kind: "video" | "audio";
  maxHeight: number;
  audioFormat: "m4a" | "mp3";
  subtitles: boolean;
  wholePlaylist: boolean;
  transcribe: boolean;
}

export interface DownloadJob {
  id: string;
  url: string;
  title: string;
  uploader?: string;
  thumbnail?: string;
  duration?: number;
  options: DownloadOptions;
  createdAt: string;
  status: "downloading" | "processing" | "done" | "failed" | "cancelled";
  progress: number;
  speed?: string;
  eta?: string;
  stage?: string;
  files: string[];
  error?: string;
}

export interface ClipOptions {
  style: "karaoke" | "bold" | "neon" | "minimal";
  position: "lower" | "middle";
  textScale: number;
  title: string;
  showTitle: boolean;
  fade: boolean;
  zoomStyle: "none" | "smooth" | "accents";
  follow: boolean;
  cropX: number;
}

export interface CaptionWord {
  text: string;
  start: number;
  end: number;
}

export interface CaptionGroup {
  start: number;
  end: number;
  words: CaptionWord[];
}

export interface RecorderState {
  state: "idle" | "recording" | "finishing";
  elapsed: number;
  micLevel: number;
  systemLevel: number;
  error?: string;
}

export interface ChatMessage {
  role: "user" | "assistant" | "system";
  content: string;
}

export interface Toast {
  id: number;
  message: string;
  kind: "info" | "success" | "error" | "warn";
}

export interface LiveStatus {
  status?: string;
  progress?: number;
  analysisProgress?: number;
  translationProgress?: number;
}

export interface ToolsStatus {
  ytdlp: boolean;
  ytdlpVersion?: string;
  ffmpeg: boolean;
  ffmpegVersion?: string;
}
