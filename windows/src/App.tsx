import { useCallback, useEffect, useMemo, useState } from "react";
import { listen } from "@tauri-apps/api/event";
import { open } from "@tauri-apps/plugin-dialog";
import {
  AudioWaveform,
  ChevronDown,
  Download,
  Film,
  Mic,
  Phone,
  Plus,
  Search,
  Settings as SettingsIcon,
  Sparkles,
  Star,
  StarOff,
  Trash2,
} from "lucide-react";
import { api } from "./api";
import { dateGroup, fmtTime, isActive, statusText } from "./format";
import type {
  AiStatus,
  Bootstrap,
  DownloadJob,
  Language,
  LiveStatus,
  PathsPayload,
  RecorderState,
  Settings,
  Toast,
  ToolsStatus,
  TranscriptSummary,
  WhisperModel,
} from "./types";
import { Button, Menu } from "./ui";
import NewView from "./views/NewView";
import RecorderView from "./views/RecorderView";
import DownloaderView from "./views/DownloaderView";
import TranscriptView from "./views/TranscriptView";
import SettingsDialog from "./components/SettingsDialog";
import Onboarding from "./components/Onboarding";

const ACCENTS: Record<string, string> = {
  violet: "#665ef5",
  blue: "#287ffa",
  teal: "#0d9ea8",
  green: "#33a854",
  orange: "#f5841f",
  pink: "#ed4d8f",
  graphite: "#6b7079",
};

const FILTERS = [
  { id: "all", title: "Все", icon: <span style={{ fontSize: 12 }}>●</span> },
  { id: "favorite", title: "Избранное", icon: <Star size={12} /> },
  { id: "call", title: "Созвоны", icon: <Phone size={12} /> },
  { id: "video", title: "Видео", icon: <Film size={12} /> },
  { id: "audio", title: "Аудио", icon: <AudioWaveform size={12} /> },
] as const;

type View = "new" | "transcript" | "recorder" | "downloader";

export default function App() {
  const [boot, setBoot] = useState<Bootstrap | null>(null);
  const [transcripts, setTranscripts] = useState<TranscriptSummary[]>([]);
  const [settings, setSettings] = useState<Settings | null>(null);
  const [models, setModels] = useState<WhisperModel[]>([]);
  const [ai, setAi] = useState<AiStatus>({
    state: "checking",
    model: "qwen3:8b",
    installedModels: [],
  });
  const [languages, setLanguages] = useState<Language[]>([]);
  const [paths, setPaths] = useState<PathsPayload>({ root: "", clips: "", downloads: "" });
  const [aiRecommended, setAiRecommended] = useState<[string, string, string, string][]>([]);
  const [downloads, setDownloads] = useState<DownloadJob[]>([]);
  const [tools, setTools] = useState<ToolsStatus | null>(null);
  const [ytdlpProgress, setYtdlpProgress] = useState<number | undefined>();
  const [modelProgress, setModelProgress] = useState<Record<string, number>>({});
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [view, setView] = useState<View>("new");
  const [version, setVersion] = useState(0);
  const [live, setLive] = useState<Record<string, LiveStatus>>({});
  const [recorder, setRecorder] = useState<RecorderState>({
    state: "idle",
    elapsed: 0,
    micLevel: 0,
    systemLevel: 0,
  });
  const [toasts, setToasts] = useState<Toast[]>([]);
  const [showSettings, setShowSettings] = useState(false);
  const [showOnboarding, setShowOnboarding] = useState(false);
  const [dragOver, setDragOver] = useState(false);
  const [addMenu, setAddMenu] = useState(false);

  const toast = useCallback((message: string, kind: Toast["kind"] = "info") => {
    const id = Date.now() + Math.random();
    setToasts((list) => [...list, { id, message, kind }]);
    window.setTimeout(() => setToasts((list) => list.filter((t) => t.id !== id)), 4200);
  }, []);

  const refreshSummaries = useCallback(async () => {
    try {
      setTranscripts(await api.listTranscripts());
    } catch {
      /* ignore */
    }
  }, []);

  const refreshModels = useCallback(async () => {
    try {
      setModels(await api.getModels());
    } catch {
      /* ignore */
    }
  }, []);

  const refreshDownloads = useCallback(async () => {
    try {
      setDownloads(await api.listDownloads());
    } catch {
      /* ignore */
    }
  }, []);

  const refreshTools = useCallback(async () => {
    try {
      setTools(await api.toolsStatus());
    } catch {
      /* ignore */
    }
  }, []);

  useEffect(() => {
    (async () => {
      try {
        const data = await api.bootstrap();
        setBoot(data);
        setTranscripts(data.transcripts);
        setSettings(data.settings);
        setModels(data.models);
        setAi(data.ai);
        setLanguages(data.languages);
        setPaths(data.paths);
        setAiRecommended(data.aiRecommended);
        setShowOnboarding(!data.settings.onboarded);
        await Promise.all([refreshDownloads(), refreshTools()]);
      } catch (error) {
        toast(String(error), "error");
      }
    })();
  }, [refreshDownloads, refreshTools, toast]);

  useEffect(() => {
    if (!settings) return;
    const root = document.documentElement;
    const apply = () => {
      const dark =
        settings.appearance === "dark" ||
        (settings.appearance === "system" && window.matchMedia("(prefers-color-scheme: dark)").matches);
      root.dataset.theme = dark ? "dark" : "light";
    };
    apply();
    root.style.setProperty("--accent", ACCENTS[settings.accent] ?? ACCENTS.violet);
    root.style.setProperty("--text-size", `${settings.textSize}px`);
    const media = window.matchMedia("(prefers-color-scheme: dark)");
    if (settings.appearance === "system") media.addEventListener("change", apply);
    return () => media.removeEventListener("change", apply);
  }, [settings]);

  useEffect(() => {
    const unlisteners: (() => void)[] = [];
    (async () => {
      unlisteners.push(await listen("library-changed", () => { refreshSummaries(); }));
      unlisteners.push(await listen<string>("transcript-changed", (event) => {
        setVersion((v) => v + 1);
        refreshSummaries();
        if (event.payload === selectedId) setLive((v) => ({ ...v, [event.payload]: {} }));
      }));
      unlisteners.push(await listen<{ id: string; status: string; progress: number }>("pipeline-progress", (event) => {
        const { id, status, progress } = event.payload;
        setLive((v) => ({ ...v, [id]: { ...v[id], status, progress } }));
        setTranscripts((list) => list.map((t) => (t.id === id ? { ...t, status, progress } : t)));
      }));
      unlisteners.push(await listen<{ id: string; progress: number }>("analysis-progress", (event) => {
        const { id, progress } = event.payload;
        setLive((v) => ({ ...v, [id]: { ...v[id], analysisProgress: progress } }));
      }));
      unlisteners.push(await listen<{ id: string; progress: number }>("translation-progress", (event) => {
        const { id, progress } = event.payload;
        setLive((v) => ({ ...v, [id]: { ...v[id], translationProgress: progress } }));
      }));
      unlisteners.push(await listen<AiStatus>("ai-status", (event) => setAi(event.payload)));
      unlisteners.push(await listen("models-changed", () => { setModelProgress({}); refreshModels(); }));
      unlisteners.push(await listen<{ id: string; progress: number }>("model-progress", (event) => {
        setModelProgress((m) => ({ ...m, [event.payload.id]: event.payload.progress }));
      }));
      unlisteners.push(await listen<RecorderState>("recorder-state", (event) => setRecorder(event.payload)));
      unlisteners.push(await listen<{ id: string }>("recorder-finished", (event) => {
        refreshSummaries();
        setSelectedId(event.payload.id);
        setView("transcript");
        setRecorder({ state: "idle", elapsed: 0, micLevel: 0, systemLevel: 0 });
      }));
      unlisteners.push(await listen<{ message: string }>("recorder-error", (event) => toast(event.payload.message, "error")));
      unlisteners.push(await listen<string>("open-transcript", (event) => {
        setSelectedId(event.payload);
        setView("transcript");
      }));
      unlisteners.push(await listen("tray-record", () => {
        setSelectedId(null);
        setView("recorder");
      }));
      unlisteners.push(await listen("downloads-changed", () => refreshDownloads()));
      unlisteners.push(await listen("tools-changed", () => { setYtdlpProgress(undefined); refreshTools(); }));
      unlisteners.push(await listen<{ progress: number }>("ytdlp-progress", (event) => setYtdlpProgress(event.payload.progress)));
      unlisteners.push(await listen<{ id: string }>("auto-analyze", (event) => {
        api.analyze(event.payload.id).catch(() => {});
      }));
      unlisteners.push(await listen<string>("transcript-deleted", (event) => {
        if (event.payload === selectedId) {
          setSelectedId(null);
          setView("new");
        }
      }));
      unlisteners.push(await listen("settings-changed", async () => {
        try {
          setSettings(await api.getSettings());
          setPaths(await api.getPaths());
        } catch {
          /* ignore */
        }
      }));
      unlisteners.push(await listen<{ message: string; kind?: Toast["kind"] }>("toast", (event) => {
        toast(event.payload.message, event.payload.kind ?? "info");
      }));
      unlisteners.push(await listen<{ paths?: string[] }>("tauri://drag-drop", (event) => {
        setDragOver(false);
        const paths = event.payload?.paths ?? [];
        if (paths.length) addPaths(paths);
      }));
      unlisteners.push(await listen("tauri://drag-enter", () => setDragOver(true)));
      unlisteners.push(await listen("tauri://drag-leave", () => setDragOver(false)));
    })();
    return () => unlisteners.forEach((fn) => fn());
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedId, refreshSummaries, refreshModels, refreshDownloads, refreshTools, toast]);

  const addPaths = useCallback(async (paths: string[]) => {
    if (!paths.length) return;
    try {
      const ids = await api.addFiles(paths);
      if (ids.length) {
        setSelectedId(ids[0]);
        setView("transcript");
      }
      refreshSummaries();
    } catch (error) {
      toast(String(error), "error");
    }
  }, [refreshSummaries, toast]);

  const openFiles = useCallback(async () => {
    const result = await open({
      multiple: true,
      directory: false,
      filters: [{
        name: "Аудио и видео",
        extensions: ["mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "mp4", "mov", "mkv", "webm", "avi", "m4v"],
      }],
    });
    if (!result) return;
    await addPaths(Array.isArray(result) ? result : [result]);
  }, [addPaths]);

  const updateSettings = useCallback(async (patch: Partial<Settings>) => {
    setSettings((prev) => (prev ? { ...prev, ...patch } : prev));
    try {
      await api.saveSettings(patch);
      if ("downloadFolder" in patch) setPaths(await api.getPaths());
    } catch (error) {
      toast(String(error), "error");
    }
  }, [toast]);

  useEffect(() => {
    const handler = (event: KeyboardEvent) => {
      const target = event.target as HTMLElement | null;
      const typing = target && (target.tagName === "INPUT" || target.tagName === "TEXTAREA" || target.tagName === "SELECT" || target.isContentEditable);
      if (typing) return;
      if (event.ctrlKey && event.key.toLowerCase() === "o") {
        event.preventDefault();
        openFiles();
      } else if (event.ctrlKey && event.key.toLowerCase() === "l") {
        event.preventDefault();
        setSelectedId(null);
        setView("downloader");
      } else if (event.ctrlKey && event.shiftKey && event.key.toLowerCase() === "r") {
        event.preventDefault();
        setSelectedId(null);
        setView("recorder");
      } else if (event.ctrlKey && event.key === ",") {
        event.preventDefault();
        setShowSettings(true);
      } else if (event.ctrlKey && event.key.toLowerCase() === "n") {
        event.preventDefault();
        setSelectedId(null);
        setView("new");
      } else if (event.key === "Escape" && showSettings) {
        setShowSettings(false);
      }
    };
    window.addEventListener("keydown", handler);
    return () => window.removeEventListener("keydown", handler);
  }, [openFiles, showSettings]);

  const activeDownloads = downloads.filter((d) => d.status === "downloading" || d.status === "processing").length;

  if (!settings || !boot) {
    return (
      <div className="app" style={{ alignItems: "center", justifyContent: "center" }}>
        <div className="mini-ring" style={{ width: 28, height: 28, borderWidth: 3 }} />
      </div>
    );
  }

  return (
    <div className="app">
      <aside className="sidebar">
        <div className="brand">
          <div className="brand-icon"><AudioWaveform size={20} /></div>
          <div>
            <div className="brand-name">Murmur</div>
            <div className="brand-sub">локальная расшифровка</div>
          </div>
        </div>

        <div className="sidebar-top">
          <div className="add-row" style={{ position: "relative" }}>
            <Button variant="primary" onClick={() => { setSelectedId(null); setView("new"); }}>
              <Plus size={16} /> Добавить
            </Button>
            <Button variant="primary" className="add-menu-btn" onClick={() => setAddMenu((v) => !v)}>
              <ChevronDown size={15} />
            </Button>
            {addMenu && (
              <Menu
                onClose={() => setAddMenu(false)}
                items={[
                  { label: "Открыть файлы…", icon: <Plus size={15} />, onClick: openFiles },
                  { label: "Скачать по ссылке…", icon: <Download size={15} />, onClick: () => { setSelectedId(null); setView("downloader"); } },
                  { label: "Записать созвон", icon: <Mic size={15} />, onClick: () => { setSelectedId(null); setView("recorder"); } },
                ]}
              />
            )}
          </div>

          {recorder.state === "recording" && (
            <div className="record-indicator" onClick={() => { setSelectedId(null); setView("recorder"); }}>
              <span className="record-dot" />
              <span>Идёт запись</span>
              <span className="grow" />
              <span className="mono">{fmtTime(recorder.elapsed)}</span>
            </div>
          )}

          <SidebarSearchAndFilters
            transcripts={transcripts}
            selectedId={selectedId}
            onSelect={(id) => { setSelectedId(id); setView("transcript"); }}
            onToggleFavorite={(id) => api.toggleFavorite(id).then(refreshSummaries)}
            onDelete={(id) => api.deleteTranscript(id).then(refreshSummaries)}
            setTranscripts={setTranscripts}
          />
        </div>

        <div className="sidebar-footer">
          <Button size="sm" variant={view === "recorder" ? "primary" : "default"} onClick={() => { setSelectedId(null); setView("recorder"); }}>
            <Mic size={14} /> Запись
          </Button>
          <Button size="sm" variant={view === "downloader" ? "primary" : "default"} onClick={() => { setSelectedId(null); setView("downloader"); }}>
            <Download size={14} /> Загрузки {activeDownloads > 0 && <span className="small">{activeDownloads}</span>}
          </Button>
          <Button size="sm" variant="ghost" onClick={() => setShowSettings(true)} title="Настройки">
            <SettingsIcon size={15} />
          </Button>
        </div>
      </aside>

      <main className="detail" style={{ position: "relative" }}>
        {dragOver && (
          <div style={{ position: "absolute", inset: 16, zIndex: 60, border: "2px dashed var(--accent)", borderRadius: 22, background: "color-mix(in srgb, var(--bg) 75%, transparent)", display: "grid", placeItems: "center", pointerEvents: "none" }}>
            <div style={{ textAlign: "center" }}>
              <Download size={48} style={{ color: "var(--accent)" }} />
              <div style={{ fontSize: 20, fontWeight: 700, marginTop: 8 }}>Отпустите, чтобы расшифровать</div>
            </div>
          </div>
        )}

        {view === "new" && (
          <NewView
            settings={settings}
            languages={languages}
            models={models}
            modelProgress={modelProgress}
            dragOver={dragOver}
            onOpenFiles={openFiles}
            onDownloader={() => setView("downloader")}
            onRecorder={() => setView("recorder")}
            onUpdateSettings={updateSettings}
            onDownloadModel={(id) => api.downloadModel(id).catch((e) => toast(String(e), "error"))}
          />
        )}
        {view === "transcript" && selectedId && (
          <TranscriptView
            id={selectedId}
            version={version}
            settings={settings}
            ai={ai}
            paths={paths}
            live={live[selectedId]}
            toast={toast}
            onUpdateSettings={updateSettings}
            onOpenSettings={() => setShowSettings(true)}
          />
        )}
        {view === "recorder" && (
          <RecorderView
            recorder={recorder}
            onStart={(mic, system) => api.recorderStart(mic, system).then(setRecorder).catch((e) => toast(String(e), "error"))}
            onStop={() => api.recorderStop().catch((e) => toast(String(e), "error"))}
            onOpenSettings={() => setShowSettings(true)}
          />
        )}
        {view === "downloader" && (
          <DownloaderView
            tools={tools}
            downloads={downloads}
            ytdlpProgress={ytdlpProgress}
            downloadsPath={paths.downloads}
            toast={toast}
          />
        )}
      </main>

      {showSettings && (
        <SettingsDialog
          open={showSettings}
          onClose={() => setShowSettings(false)}
          settings={settings}
          models={models}
          modelProgress={modelProgress}
          ai={ai}
          languages={languages}
          paths={paths}
          aiRecommended={aiRecommended}
          version={boot.version}
          onUpdate={updateSettings}
          onDownloadModel={(id) => api.downloadModel(id).catch((e) => toast(String(e), "error"))}
          onCancelModel={(id) => api.cancelModelDownload(id)}
          onDeleteModel={(id) => api.deleteModel(id).then(refreshModels).catch((e) => toast(String(e), "error"))}
          onAiPrepare={() => api.aiPrepare().catch((e) => toast(String(e), "error"))}
          onAiDownload={(model) => api.aiDownloadModel(model).catch((e) => toast(String(e), "error"))}
          onAiSetModel={(model) => { updateSettings({ ollamaModel: model }); api.aiSetModel(model).catch((e) => toast(String(e), "error")); }}
        />
      )}

      <Onboarding
        open={showOnboarding}
        settings={settings}
        models={models}
        ai={ai}
        modelProgress={modelProgress}
        onFinish={() => setShowOnboarding(false)}
        onUpdate={updateSettings}
        onDownloadModel={(id) => api.downloadModel(id).catch((e) => toast(String(e), "error"))}
        onAiPrepare={() => api.aiPrepare().catch((e) => toast(String(e), "error"))}
        onAiDownload={(model) => api.aiDownloadModel(model).catch((e) => toast(String(e), "error"))}
      />

      <div className="toast-stack">
        {toasts.map((item) => (
          <div key={item.id} className={`toast ${item.kind}`}>{item.message}</div>
        ))}
      </div>
    </div>
  );
}

function SidebarSearchAndFilters({
  transcripts,
  selectedId,
  onSelect,
  onToggleFavorite,
  onDelete,
  setTranscripts,
}: {
  transcripts: TranscriptSummary[];
  selectedId: string | null;
  onSelect: (id: string) => void;
  onToggleFavorite: (id: string) => void;
  onDelete: (id: string) => void;
  setTranscripts: React.Dispatch<React.SetStateAction<TranscriptSummary[]>>;
}) {
  const [search, setSearch] = useState("");
  const [filter, setFilter] = useState<(typeof FILTERS)[number]["id"]>("all");

  const filtered = useMemo(() => {
    const query = search.trim().toLowerCase();
    return transcripts
      .filter((t) => {
        if (filter === "favorite") return t.favorite;
        if (filter === "call") return t.kind === "call";
        if (filter === "video") return t.kind === "video";
        if (filter === "audio") return t.kind === "audio";
        return true;
      })
      .filter((t) => !query || t.title.toLowerCase().includes(query));
  }, [transcripts, filter, search]);

  const isAnalyzing = (t: TranscriptSummary) => t.analysisProgress !== undefined && t.analysisProgress !== null;
  const active = filtered.filter((t) => isActive(t.status) || isAnalyzing(t));
  const rest = filtered.filter((t) => !isActive(t.status) && !isAnalyzing(t));
  const favorites = filter === "all" ? rest.filter((t) => t.favorite) : [];
  const plain = rest.filter((t) => filter !== "all" || !t.favorite);
  const groups = [
    { title: "В работе", items: active },
    { title: "Избранное", items: favorites },
    { title: "Сегодня", items: plain.filter((t) => dateGroup(t.createdAt) === "Сегодня") },
    { title: "Вчера", items: plain.filter((t) => dateGroup(t.createdAt) === "Вчера") },
    { title: "На этой неделе", items: plain.filter((t) => dateGroup(t.createdAt) === "На этой неделе") },
    { title: "Раньше", items: plain.filter((t) => dateGroup(t.createdAt) === "Раньше") },
  ].filter((g) => g.items.length > 0);

  return (
    <>
      <div className="search-box">
        <Search size={15} />
        <input value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Поиск по всем записям" />
      </div>
      <div className="filter-row">
        {FILTERS.map((f) => (
          <button key={f.id} className={`filter-chip ${filter === f.id ? "active" : ""}`} onClick={() => setFilter(f.id)}>
            {f.icon}
            {f.title}
          </button>
        ))}
      </div>
      <div className="transcript-list">
        {groups.length === 0 && (
          <div className="empty-state" style={{ paddingTop: 40 }}>
            <div className="empty-title">{search ? "Не найдено" : "Пока пусто"}</div>
            <div className="empty-text">{search ? "Попробуйте другой запрос" : "Добавьте файл, ссылку или запишите созвон"}</div>
          </div>
        )}
        {groups.map((group) => (
          <div key={group.title}>
            <div className="group-label">{group.title}</div>
            {group.items.map((t) => {
              const color = t.kind === "call" ? "#ef5b5b" : t.kind === "video" ? "#4b9cff" : "var(--accent)";
              const icon = t.kind === "call" ? <Phone size={15} /> : t.kind === "video" ? <Film size={15} /> : <AudioWaveform size={15} />;
              return (
                <div key={t.id} className={`t-row ${selectedId === t.id ? "selected" : ""}`} onClick={() => onSelect(t.id)}>
                  <div className="kind-tile" style={{ background: `color-mix(in srgb, ${color} 16%, transparent)`, color }}>{icon}</div>
                  <div className="t-main">
                    <div className="t-title">
                      <span style={{ overflow: "hidden", textOverflow: "ellipsis" }}>{t.title}</span>
                      {t.favorite && <Star size={11} fill="currentColor" className="t-fav" />}
                    </div>
                    <div className={`t-sub ${t.status === "failed" ? "error" : ""}`}>
                      {statusText(t)}
                      {t.hasAnalysis && <Sparkles size={10} style={{ marginLeft: 4, color: "var(--accent)" }} />}
                    </div>
                  </div>
                  <div className="row" style={{ gap: 1 }}>
                    {t.status === "transcribing" && <div className="mini-ring" />}
                    {(t.status === "preparing" || t.status === "diarizing" || isAnalyzing(t)) && <div className="mini-ring" style={{ borderTopColor: "var(--green)" }} />}
                    <div className="t-actions">
                      <button className="icon-btn" title={t.favorite ? "Убрать из избранного" : "В избранное"} onClick={(e) => { e.stopPropagation(); onToggleFavorite(t.id); }}>
                        {t.favorite ? <StarOff size={14} /> : <Star size={14} />}
                      </button>
                      <button className="icon-btn danger" title="Удалить" onClick={(e) => {
                        e.stopPropagation();
                        if (confirm(`Удалить «${t.title}» из библиотеки? Исходный файл останется на диске.`)) {
                          setTranscripts((list) => list.filter((x) => x.id !== t.id));
                          onDelete(t.id);
                        }
                      }}>
                        <Trash2 size={14} />
                      </button>
                    </div>
                  </div>
                </div>
              );
            })}
          </div>
        ))}
      </div>
    </>
  );
}
