import { useEffect, useMemo, useRef, useState } from "react";
import type React from "react";
import { listen } from "@tauri-apps/api/event";
import { convertFileSrc } from "@tauri-apps/api/core";
import { save } from "@tauri-apps/plugin-dialog";
import { openPath } from "@tauri-apps/plugin-opener";
import {
  Download,
  Film,
  FolderOpen,
  Pause,
  Play,
  Plus,
  Trash2,
  Wand2,
} from "lucide-react";
import { api } from "../api";
import { fmtTime } from "../format";
import type { CaptionGroup, ClipOptions, Highlight, PathsPayload, Settings, Transcript } from "../types";
import { Button, ProgressBar, Toggle } from "../ui";

const STYLES: { id: ClipOptions["style"]; title: string; sample: string }[] = [
  { id: "karaoke", title: "Караоке", sample: "ВОТ ЭТО" },
  { id: "bold", title: "Жирный", sample: "ВОТ ЭТО" },
  { id: "neon", title: "Неон", sample: "Вот это" },
  { id: "minimal", title: "Минимал", sample: "Вот это" },
];

export default function ClipEditor({
  id,
  transcript,
  settings,
  paths,
  initialHighlightId,
  toast,
  onUpdateSettings,
  onChanged,
}: {
  id: string;
  transcript: Transcript;
  settings: Settings;
  paths: PathsPayload;
  initialHighlightId?: string | null;
  toast: (message: string, kind?: "info" | "success" | "error" | "warn") => void;
  onUpdateSettings: (patch: Partial<Settings>) => void;
  onChanged: () => void;
}) {
  const highlights = transcript.analysis?.highlights ?? [];
  const [selected, setSelected] = useState<string | null>(initialHighlightId ?? null);
  const [highlight, setHighlight] = useState<Highlight | null>(null);
  const [titleDraft, setTitleDraft] = useState("");
  const [cropX, setCropX] = useState(0.5);
  const [groups, setGroups] = useState<CaptionGroup[]>([]);
  const [relative, setRelative] = useState(0);
  const [playing, setPlaying] = useState(false);
  const [exporting, setExporting] = useState<number | undefined>();
  const [exported, setExported] = useState<string | null>(null);
  const mediaRef = useRef<HTMLVideoElement | HTMLAudioElement | null>(null);

  const currentId = selected && highlights.some((h) => h.id === selected) ? selected : highlights[0]?.id ?? null;

  useEffect(() => {
    if (initialHighlightId && highlights.some((h) => h.id === initialHighlightId)) setSelected(initialHighlightId);
  }, [initialHighlightId, highlights]);

  useEffect(() => {
    const next = highlights.find((h) => h.id === currentId) ?? null;
    setHighlight(next);
    setTitleDraft(next?.hook ?? "");
    setRelative(0);
    setPlaying(false);
    setExported(null);
    if (next) {
      const media = mediaRef.current;
      if (media) {
        media.currentTime = next.start;
        media.pause();
      }
    }
  }, [currentId, transcript.id]);

  const options: ClipOptions = useMemo(
    () => ({
      style: (settings["clip.style"] as ClipOptions["style"]) ?? "karaoke",
      position: (settings["clip.position"] as ClipOptions["position"]) ?? "lower",
      textScale: settings["clip.textScale"] ?? 1,
      title: highlight?.hook ?? "",
      showTitle: settings["clip.showTitle"] ?? true,
      fade: settings["clip.fade"] ?? true,
      zoomStyle: (settings["clip.zoomStyle"] as ClipOptions["zoomStyle"]) ?? "smooth",
      follow: settings["clip.follow"] ?? true,
      cropX,
    }),
    [settings, highlight?.hook, cropX],
  );

  useEffect(() => {
    if (!highlight) return;
    let cancelled = false;
    api.clipCaptions(id, highlight.id, options)
      .then((result) => { if (!cancelled) setGroups(result); })
      .catch(() => {});
    return () => { cancelled = true; };
  }, [id, highlight?.id, options.style, options.position, options.textScale, options.title, options.cropX]);

  useEffect(() => {
    const unlisteners: (() => void)[] = [];
    (async () => {
      unlisteners.push(await listen<{ id: string; progress: number }>("clip-progress", (event) => {
        if (event.payload.id === highlight?.id) setExporting(event.payload.progress);
      }));
      unlisteners.push(await listen<{ id: string; path: string }>("clip-done", (event) => {
        if (event.payload.id === highlight?.id) {
          setExporting(undefined);
          setExported(event.payload.path);
          toast("Клип готов", "success");
        }
      }));
      unlisteners.push(await listen<{ id: string; message: string }>("clip-error", (event) => {
        if (event.payload.id === highlight?.id) {
          setExporting(undefined);
          toast(event.payload.message, "error");
        }
      }));
    })();
    return () => unlisteners.forEach((fn) => fn());
  }, [highlight?.id, toast]);

  const duration = highlight ? Math.max(0.5, highlight.end - highlight.start) : 1;
  const activeGroup = groups.find((g) => g.start <= relative && relative < g.end) ?? groups[groups.length - 1];
  let activeWord = -1;
  if (activeGroup) {
    for (let i = 0; i < activeGroup.words.length; i++) {
      if (activeGroup.words[i].start <= relative) activeWord = i;
    }
  }
  const titleVisible = options.showTitle && relative < 3.5 && !!highlight?.hook.trim();
  const source = convertFileSrc(transcript.sourcePath);

  function togglePlay() {
    const media = mediaRef.current;
    if (!media || !highlight) return;
    if (media.paused) {
      if (media.currentTime < highlight.start || media.currentTime >= highlight.end) {
        media.currentTime = highlight.start;
      }
      media.play().catch(() => {});
      setPlaying(true);
    } else {
      media.pause();
      setPlaying(false);
    }
  }

  function onTime() {
    const media = mediaRef.current;
    if (!media || !highlight) return;
    if (media.currentTime >= highlight.end) {
      media.currentTime = highlight.start;
      setRelative(0);
      if (!media.paused) media.play().catch(() => {});
      return;
    }
    setRelative(Math.max(0, media.currentTime - highlight.start));
  }

  async function updateHighlight(patch: Partial<Highlight>) {
    if (!highlight) return;
    const next = { ...highlight, ...patch };
    setHighlight(next);
    try {
      await api.updateHighlight(id, next);
      onChanged();
    } catch (error) {
      toast(String(error), "error");
    }
  }

  async function addManual() {
    const start = highlight ? highlight.start + relative : 0;
    try {
      const created = await api.addHighlight(id, start, Math.min((transcript.duration ?? start + 30), start + 30));
      setSelected(created.id);
      onChanged();
    } catch (error) {
      toast(String(error), "error");
    }
  }

  async function removeHighlight() {
    if (!highlight) return;
    try {
      await api.deleteHighlight(id, highlight.id);
      setSelected(null);
      onChanged();
    } catch (error) {
      toast(String(error), "error");
    }
  }

  async function exportClip() {
    if (!highlight) return;
    try {
      const name = await api.defaultClipName(id, highlight.id);
      const folder = await api.clipsFolder();
      const path = await save({ defaultPath: `${folder}/${name}` });
      if (!path) return;
      setExporting(0);
      await api.renderClip(id, highlight.id, { ...options, title: titleDraft || highlight.hook }, path);
    } catch (error) {
      setExporting(undefined);
      toast(String(error), "error");
    }
  }

  if (highlights.length === 0) {
    return (
      <div className="page-scroll">
        <div className="page" style={{ textAlign: "center", paddingTop: 70 }}>
          <div className="empty-icon" style={{ margin: "0 auto 10px" }}><Film size={26} /></div>
          <div style={{ fontSize: 19, fontWeight: 700 }}>Пока нет клипов</div>
          <div className="muted" style={{ maxWidth: 390, margin: "7px auto 0" }}>
            ИИ найдёт самые цепляющие моменты записи — или создайте клип вручную.
          </div>
          <div className="row" style={{ justifyContent: "center", marginTop: 16 }}>
            <Button variant="primary" onClick={() => api.analyze(id).catch((e) => toast(String(e), "error"))}>
              <Wand2 size={16} /> Найти моменты с ИИ
            </Button>
            <Button onClick={addManual}><Plus size={16} /> Создать вручную</Button>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="clip-layout">
      <div className="clip-list">
        <div className="clip-list-scroll">
          {highlights.map((item) => (
            <div key={item.id} className={`clip-item ${item.id === currentId ? "active" : ""}`} onClick={() => setSelected(item.id)}>
              <div className="clip-item-title">{item.hook || item.title || "Клип"}</div>
              <div className="clip-item-sub">
                <span className={item.score >= 8 ? "score hot" : "score"}>🔥 {item.score}</span>
                <span style={{ marginLeft: 8 }}>{fmtTime(item.start)} · {Math.round(item.end - item.start)} с</span>
              </div>
            </div>
          ))}
        </div>
        <div className="clip-list-foot">
          <Button size="sm" onClick={addManual}><Plus size={14} /> С текущего места</Button>
          {highlight && (
            <Button size="sm" variant="danger" onClick={removeHighlight}><Trash2 size={14} /> Удалить клип</Button>
          )}
        </div>
      </div>

      <div className="clip-stage">
        <div
          className="clip-preview-shell"
          style={{ height: "min(62vh, 560px)", aspectRatio: "9 / 16" }}
        >
          {transcript.hasVideo ? (
            <video
              ref={mediaRef as React.RefObject<HTMLVideoElement>}
              className="clip-video"
              src={source}
              style={{ objectPosition: `${cropX * 100}% center` }}
              onTimeUpdate={onTime}
              onPlay={() => setPlaying(true)}
              onPause={() => setPlaying(false)}
              onClick={togglePlay}
              playsInline
            />
          ) : (
            <>
              <audio ref={mediaRef as React.RefObject<HTMLAudioElement>} src={source} onTimeUpdate={onTime} onPlay={() => setPlaying(true)} onPause={() => setPlaying(false)} />
              <div className="clip-audio-bg"><Film size={72} /></div>
            </>
          )}
          {titleVisible && (
            <div className="clip-title">{titleDraft || highlight?.hook}</div>
          )}
          {activeGroup && (
            <div className="clip-caption-layer">
              <div className={`clip-caption ${options.style}`}>
                {activeGroup.words.map((word, index) => (
                  <span key={index}>
                    {index > 0 ? " " : ""}
                    <span className={options.style === "karaoke" && index === activeWord ? "active-word" : ""}>{word.text}</span>
                  </span>
                ))}
              </div>
            </div>
          )}
        </div>
        <div className="row" style={{ gap: 12 }}>
          <button className="play-btn" onClick={togglePlay}>
            {playing ? <Pause size={17} fill="currentColor" /> : <Play size={17} fill="currentColor" style={{ marginLeft: 2 }} />}
          </button>
          <div className="clip-time">{fmtTime(relative)} / {fmtTime(duration)}</div>
        </div>
      </div>

      <div className="clip-controls">
        <div className="control-group">
          <div className="control-label">Заголовок</div>
          <textarea
            className="textarea"
            rows={2}
            value={titleDraft}
            placeholder="Цепляющий заголовок"
            onChange={(e) => setTitleDraft(e.target.value)}
            onBlur={() => updateHighlight({ hook: titleDraft })}
          />
          <div className="form-row">
            <div className="grow small">Показывать первые 3 секунды</div>
            <Toggle checked={options.showTitle} onChange={(v) => onUpdateSettings({ "clip.showTitle": v })} />
          </div>
        </div>

        <div className="control-group">
          <div className="control-label">Отрезок</div>
          {(["start", "end"] as const).map((field) => (
            <div className="trim-row" key={field}>
              <div style={{ width: 54 }} className="small muted">{field === "start" ? "Начало" : "Конец"}</div>
              <div className="mono small" style={{ width: 54 }}>{fmtTime(highlight?.[field] ?? 0)}</div>
              <Button size="sm" variant="ghost" onClick={() => highlight && updateHighlight({ [field]: Math.max(0, highlight[field] - 1) })}>−1</Button>
              <Button size="sm" variant="ghost" onClick={() => highlight && updateHighlight({ [field]: Math.max(0, highlight[field] - 0.2) })}>−.2</Button>
              <Button size="sm" variant="ghost" onClick={() => highlight && updateHighlight({ [field]: highlight[field] + 0.2 })}>+.2</Button>
              <Button size="sm" variant="ghost" onClick={() => highlight && updateHighlight({ [field]: highlight[field] + 1 })}>+1</Button>
            </div>
          ))}
          <div className="small muted">Длительность {Math.round(duration)} с · лучше всего заходят 20–45 с</div>
        </div>

        {transcript.hasVideo && (
          <div className="control-group">
            <div className="control-label">Кадр</div>
            <div className="row">
              <span className="small muted">←</span>
              <input type="range" min={0} max={1} step={0.01} value={cropX} onChange={(e) => setCropX(Number(e.target.value))} style={{ flex: 1 }} />
              <span className="small muted">→</span>
            </div>
            <div className="small muted" style={{ marginTop: 4 }}>Ручное кадрирование в вертикаль 9:16</div>
          </div>
        )}

        <div className="control-group">
          <div className="control-label">Субтитры</div>
          <div className="style-grid">
            {STYLES.map((style) => (
              <button
                key={style.id}
                className={`style-tile ${options.style === style.id ? "active" : ""}`}
                onClick={() => onUpdateSettings({ "clip.style": style.id })}
              >
                <div className={`style-sample ${style.id}`} style={style.id === "neon" ? { color: "#8ff3ff", textShadow: "0 0 9px #22c7ff" } : style.id === "minimal" ? { fontSize: 11, color: "#fff", background: "#333" } : { color: "#fff", textShadow: "0 2px 0 #000" }}>
                  {style.sample}
                </div>
                <div className="small" style={{ marginTop: 4 }}>{style.title}</div>
              </button>
            ))}
          </div>
          <div className="segmented" style={{ marginTop: 9 }}>
            <button className={options.position === "lower" ? "active" : ""} onClick={() => onUpdateSettings({ "clip.position": "lower" })}>Внизу</button>
            <button className={options.position === "middle" ? "active" : ""} onClick={() => onUpdateSettings({ "clip.position": "middle" })}>По центру</button>
          </div>
          <div className="row" style={{ marginTop: 8 }}>
            <span className="small muted">Размер</span>
            <input type="range" min={0.7} max={1.4} step={0.05} value={options.textScale} onChange={(e) => onUpdateSettings({ "clip.textScale": Number(e.target.value) })} style={{ flex: 1 }} />
          </div>
        </div>

        <div className="control-group">
          <div className="control-label">Эффекты</div>
          <div className="form-row">
            <div className="grow small">Плавное появление и затухание</div>
            <Toggle checked={options.fade} onChange={(v) => onUpdateSettings({ "clip.fade": v })} />
          </div>
        </div>

        <div className="clip-actions">
          <Button variant="primary" onClick={exportClip} disabled={exporting !== undefined}>
            <Download size={16} />
            {exporting !== undefined ? `Экспорт… ${Math.round(exporting * 100)}%` : "Экспорт MP4 · 1080×1920"}
          </Button>
          {exporting !== undefined && <ProgressBar value={exporting} />}
          {exported && (
            <Button variant="ghost" onClick={() => openPath(paths.clips)}>
              <FolderOpen size={16} /> Показать в папке
            </Button>
          )}
        </div>
      </div>
    </div>
  );
}
