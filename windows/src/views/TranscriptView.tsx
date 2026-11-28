import { useEffect, useMemo, useRef, useState } from "react";
import type React from "react";
import { convertFileSrc } from "@tauri-apps/api/core";
import { save } from "@tauri-apps/plugin-dialog";
import {
  AlignLeft,
  Check,
  ChevronRight,
  Clipboard,
  Download,
  Languages,
  List,
  MessageSquare,
  Pause,
  Play,
  Search,
  SkipBack,
  SkipForward,
  Sparkles,
  Type,
  Users,
} from "lucide-react";
import { api } from "../api";
import { clamp, fmtDate, fmtDuration, fmtTime, hasSpeakers, isActive, speakerColor, speakerList } from "../format";
import type { AiStatus, Highlight, LiveStatus, PathsPayload, Segment, Settings, Transcript } from "../types";
import { Button, Chip, IconButton, Menu, Modal, ProgressBar } from "../ui";
import Overview from "../components/Overview";
import ChatPanel from "../components/ChatPanel";
import ClipEditor from "../components/ClipEditor";
import Waveform from "../components/Waveform";

const MODES = [
  { id: "segments", title: "Сегменты", icon: <List size={13} /> },
  { id: "speakers", title: "Спикеры", icon: <Users size={13} /> },
  { id: "text", title: "Текст", icon: <AlignLeft size={13} /> },
] as const;

type Mode = (typeof MODES)[number]["id"];
type Tab = "overview" | "transcript" | "clips";

const EXPORT_FORMATS: { id: string; title: string; ext: string }[] = [
  { id: "txt", title: "Текст (.txt)", ext: "txt" },
  { id: "txtTimed", title: "Текст с таймкодами (.txt)", ext: "txt" },
  { id: "dialog", title: "Диалог по спикерам (.txt)", ext: "txt" },
  { id: "srt", title: "Субтитры SRT (.srt)", ext: "srt" },
  { id: "vtt", title: "Субтитры WebVTT (.vtt)", ext: "vtt" },
  { id: "md", title: "Markdown с таймкодами (.md)", ext: "md" },
  { id: "json", title: "JSON (.json)", ext: "json" },
];

export default function TranscriptView({
  id,
  version,
  settings,
  ai,
  paths,
  live,
  toast,
  onUpdateSettings,
  onOpenSettings,
}: {
  id: string;
  version: number;
  settings: Settings;
  ai: AiStatus;
  paths: PathsPayload;
  live?: LiveStatus;
  toast: (message: string, kind?: "info" | "success" | "error" | "warn") => void;
  onUpdateSettings: (patch: Partial<Settings>) => void;
  onOpenSettings: () => void;
}) {
  const [transcript, setTranscript] = useState<Transcript | null>(null);
  const [localVersion, setLocalVersion] = useState(0);
  const [tab, setTab] = useState<Tab>("transcript");
  const [mode, setMode] = useState<Mode>("segments");
  const [query, setQuery] = useState("");
  const [showTranslation, setShowTranslation] = useState(false);
  const [chatOpen, setChatOpen] = useState(false);
  const [editingTitle, setEditingTitle] = useState(false);
  const [titleDraft, setTitleDraft] = useState("");
  const [speakerEdit, setSpeakerEdit] = useState<{ speaker: number; name: string } | null>(null);
  const [currentTime, setCurrentTime] = useState(0);
  const [duration, setDuration] = useState(0);
  const [playing, setPlaying] = useState(false);
  const [rate, setRate] = useState(1);
  const [peaks, setPeaks] = useState<number[]>([]);
  const [menu, setMenu] = useState<"export" | "translate" | null>(null);
  const [clipSelection, setClipSelection] = useState<string | null>(null);
  const mediaRef = useRef<HTMLVideoElement | HTMLAudioElement | null>(null);
  const initializedFor = useRef<string | null>(null);

  const refresh = () => setLocalVersion((v) => v + 1);

  useEffect(() => {
    let cancelled = false;
    api.getTranscript(id)
      .then((data) => {
        if (cancelled) return;
        setTranscript(data);
        if (data) {
          setTitleDraft(data.title);
          if (initializedFor.current !== id) {
            initializedFor.current = id;
            const preferred = settings.openTab === "transcript" ? "transcript" : settings.openTab === "overview" ? "overview" : data.analysis ? "overview" : "transcript";
            setTab(preferred as Tab);
            setMode(hasSpeakers(data) ? "speakers" : "segments");
            setQuery("");
            setShowTranslation(false);
            setCurrentTime(0);
            setPlaying(false);
            setPeaks([]);
          }
        }
      })
      .catch((error) => toast(String(error), "error"));
    return () => { cancelled = true; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id, version, localVersion]);

  useEffect(() => {
    if (!transcript || transcript.status !== "done") return;
    let cancelled = false;
    api.waveform(id).then((data) => { if (!cancelled) setPeaks(data); }).catch(() => {});
    return () => { cancelled = true; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id, transcript?.status, localVersion]);

  const status = live?.status ?? transcript?.status ?? "queued";
  const progress = live?.progress ?? transcript?.progress ?? 0;
  const translationProgress = live?.translationProgress ?? transcript?.translationProgress;
  const done = status === "done";
  const source = transcript?.sourcePath ? convertFileSrc(transcript.sourcePath) : "";

  const segments = useMemo(() => {
    if (!transcript) return [] as Segment[];
    let list = transcript.segments;
    if (transcript.adsCutStored && transcript.analysis) {
      list = list.filter((segment) => {
        const mid = (segment.start + segment.end) / 2;
        return !transcript.analysis!.ads.some((ad) => mid >= ad.start && mid <= ad.end);
      });
    }
    if (showTranslation && transcript.translationLanguage) {
      list = list.map((segment) => segment.translation ? { ...segment, text: segment.translation, words: undefined } : segment);
    }
    if (query.trim()) {
      const q = query.trim().toLowerCase();
      list = list.filter((segment) => segment.text.toLowerCase().includes(q));
    }
    return list;
  }, [transcript, showTranslation, query]);

  const activeIndex = useMemo(() => {
    if (!transcript) return -1;
    let found = -1;
    for (let i = 0; i < transcript.segments.length; i++) {
      if (transcript.segments[i].start <= currentTime + 0.05) found = i;
      else break;
    }
    return found;
  }, [transcript, currentTime]);

  const currentSegment = activeIndex >= 0 ? transcript?.segments[activeIndex] : undefined;

  useEffect(() => {
    if (!playing || !settings.followPlayback || tab !== "transcript" || query.trim() || !currentSegment) return;
    const node = document.getElementById(`segment-${currentSegment.id}`);
    node?.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [currentSegment?.id, playing, settings.followPlayback, tab, query]);

  useEffect(() => {
    const media = mediaRef.current;
    if (media) media.playbackRate = rate;
  }, [rate]);

  function seek(time: number, play = false) {
    const media = mediaRef.current;
    const target = clamp(time, 0, duration || transcript?.duration || time);
    setCurrentTime(target);
    if (media) {
      media.currentTime = target;
      if (play) {
        media.play().catch(() => {});
        setPlaying(true);
      }
    }
  }

  function togglePlay() {
    const media = mediaRef.current;
    if (!media) return;
    if (media.paused) {
      if (duration > 0 && media.currentTime >= duration - 0.2) media.currentTime = 0;
      media.play().catch(() => {});
      setPlaying(true);
    } else {
      media.pause();
      setPlaying(false);
    }
  }

  useEffect(() => {
    const handler = (event: KeyboardEvent) => {
      const target = event.target as HTMLElement | null;
      if (target && ["INPUT", "TEXTAREA", "SELECT"].includes(target.tagName)) return;
      if (event.ctrlKey && event.key.toLowerCase() === "j") {
        event.preventDefault();
        setChatOpen((v) => !v);
      } else if (event.ctrlKey && event.shiftKey && event.key.toLowerCase() === "k") {
        event.preventDefault();
        if (done) setTab("clips");
      } else if (event.key === " " && tab !== "clips") {
        event.preventDefault();
        togglePlay();
      } else if (event.key === "ArrowLeft" && tab !== "clips") {
        seek(currentTime - 5);
      } else if (event.key === "ArrowRight" && tab !== "clips") {
        seek(currentTime + 5);
      } else if (event.ctrlKey && (event.key === "+" || event.key === "=")) {
        event.preventDefault();
        onUpdateSettings({ textSize: Math.min(24, settings.textSize + 1) });
      } else if (event.ctrlKey && event.key === "-") {
        event.preventDefault();
        onUpdateSettings({ textSize: Math.max(11, settings.textSize - 1) });
      }
    };
    window.addEventListener("keydown", handler);
    return () => window.removeEventListener("keydown", handler);
  }, [tab, currentTime, duration, done, settings.textSize, onUpdateSettings]);

  async function copyText() {
    if (!transcript) return;
    const text =
      mode === "segments"
        ? segments.map((s) => `[${fmtTime(s.start)}] ${s.text}`).join("\n")
        : mode === "speakers"
          ? segments.map((s) => `${s.speaker !== undefined ? `${transcript.speakerNames?.[String(s.speaker)] || `Спикер ${s.speaker + 1}`}: ` : ""}${s.text}`).join("\n\n")
          : segments.map((s) => s.text).join(" ");
    await navigator.clipboard.writeText(text);
    toast("Текст скопирован", "success");
  }

  async function exportAs(format: string, ext: string) {
    if (!transcript) return;
    setMenu(null);
    try {
      const name = await api.defaultExportName(id, format);
      const path = await save({ defaultPath: name, filters: [{ name: ext.toUpperCase(), extensions: [ext] }] });
      if (!path) return;
      await api.exportTranscript(id, format, path);
      toast("Экспорт готов", "success");
    } catch (error) {
      toast(String(error), "error");
    }
  }

  async function saveTitle() {
    setEditingTitle(false);
    if (!transcript || !titleDraft.trim() || titleDraft.trim() === transcript.title) return;
    try {
      await api.renameTranscript(id, titleDraft.trim());
      refresh();
    } catch (error) {
      toast(String(error), "error");
    }
  }

  async function saveSpeaker() {
    if (!speakerEdit) return;
    try {
      await api.renameSpeaker(id, speakerEdit.speaker, speakerEdit.name);
      setSpeakerEdit(null);
      refresh();
    } catch (error) {
      toast(String(error), "error");
    }
  }

  function openClips(highlight: Highlight) {
    setClipSelection(highlight.id);
    setTab("clips");
  }

  if (!transcript) {
    return (
      <div className="page-scroll">
        <div className="empty-state" style={{ paddingTop: 100 }}>
          <div className="mini-ring" style={{ width: 24, height: 24, borderWidth: 3 }} />
        </div>
      </div>
    );
  }

  const chapterMap = new Map<string, string>();
  for (const chapter of transcript.analysis?.chapters ?? []) {
    const segment = transcript.segments.find((s) => s.start >= chapter.start - 0.5);
    if (segment) chapterMap.set(segment.id, chapter.title);
  }

  const statusTitle =
    status === "queued" ? "В очереди" :
    status === "preparing" ? "Подготовка" :
    status === "transcribing" ? `Расшифровка · ${Math.round(progress * 100)}%` :
    status === "diarizing" ? `Спикеры · ${Math.round(progress * 100)}%` :
    status === "failed" ? "Ошибка" :
    status === "cancelled" ? "Отменено" : "";

  const groups = buildGroups(segments, mode);

  return (
    <div style={{ display: "flex", flexDirection: "column", height: "100%", minHeight: 0 }}>
      <div className="tabs" style={{ paddingRight: 24 }}>
        {(["overview", "transcript", "clips"] as Tab[]).map((item) => (
          <button key={item} className={`tab ${tab === item ? "active" : ""}`} onClick={() => setTab(item)} disabled={item === "clips" && !done}>
            {item === "overview" ? "Обзор" : item === "transcript" ? "Расшифровка" : "Клипы"}
          </button>
        ))}
        <div className="grow" />
        <div className="row" style={{ gap: 4 }}>
          {done && transcript.translationLanguage && (
            <button className={`pill-toggle ${showTranslation ? "active" : ""}`} onClick={() => setShowTranslation((v) => !v)}>
              <Languages size={13} /> Перевод: {transcript.translationLanguage}
            </button>
          )}
          <button className={`pill-toggle ${chatOpen ? "active" : ""}`} onClick={() => setChatOpen((v) => !v)} disabled={!done}>
            <MessageSquare size={13} /> Чат
          </button>
        </div>
      </div>

      <div style={{ display: "flex", flex: 1, minHeight: 0 }}>
        {tab === "clips" ? (
          <ClipEditor
            id={id}
            transcript={transcript}
            settings={settings}
            paths={paths}
            initialHighlightId={clipSelection}
            toast={toast}
            onUpdateSettings={onUpdateSettings}
            onChanged={refresh}
          />
        ) : (
          <div className="page-scroll" style={{ flex: 1 }}>
            <div className="page">
              <div className="header">
                <div className="header-main">
                  {editingTitle ? (
                    <input
                      className="header-title-input"
                      autoFocus
                      value={titleDraft}
                      onChange={(e) => setTitleDraft(e.target.value)}
                      onBlur={saveTitle}
                      onKeyDown={(e) => {
                        if (e.key === "Enter") saveTitle();
                        if (e.key === "Escape") { setEditingTitle(false); setTitleDraft(transcript.title); }
                      }}
                    />
                  ) : (
                    <div className="header-title editable" onDoubleClick={() => setEditingTitle(true)} title="Двойной клик — переименовать">
                      {transcript.title}
                    </div>
                  )}
                  <div className="chips">
                    <Chip>{fmtDate(transcript.createdAt)}</Chip>
                    {transcript.duration && <Chip>{fmtDuration(transcript.duration)}</Chip>}
                    {(transcript.detectedLanguage || transcript.options.language !== "auto") && (
                      <Chip>{transcript.detectedLanguage?.toUpperCase() ?? transcript.options.language.toUpperCase()}</Chip>
                    )}
                    <Chip>{transcript.options.modelID}</Chip>
                    {transcript.processingTime && transcript.duration && (
                      <Chip className="accent">×{Math.round(transcript.duration / transcript.processingTime)} скорость</Chip>
                    )}
                    {transcript.favorite && <Chip><Sparkles size={11} /> избранное</Chip>}
                  </div>
                  {transcript.notice && <div className="small muted" style={{ marginTop: 8 }}>{transcript.notice}</div>}
                </div>
                <div className="row" style={{ gap: 2 }}>
                  <IconButton title={transcript.favorite ? "Убрать из избранного" : "В избранное"} active={transcript.favorite} onClick={() => api.toggleFavorite(id).then(refresh)}>
                    <Sparkles size={16} />
                  </IconButton>
                  {isActive(status) && <Button size="sm" variant="ghost" onClick={() => api.cancelTranscript(id).then(refresh)}>Отменить</Button>}
                </div>
              </div>

              {transcript.hasVideo && done && (
                <div className="video-preview">
                  <video
                    ref={mediaRef as React.RefObject<HTMLVideoElement>}
                    src={source}
                    onClick={togglePlay}
                    onTimeUpdate={(e) => setCurrentTime(e.currentTarget.currentTime)}
                    onLoadedMetadata={(e) => setDuration(e.currentTarget.duration || transcript.duration || 0)}
                    onPlay={() => setPlaying(true)}
                    onPause={() => setPlaying(false)}
                    onEnded={() => setPlaying(false)}
                  />
                </div>
              )}
              {!transcript.hasVideo && done && (
                <audio
                  ref={mediaRef as React.RefObject<HTMLAudioElement>}
                  src={source}
                  onTimeUpdate={(e) => setCurrentTime(e.currentTarget.currentTime)}
                  onLoadedMetadata={(e) => setDuration(e.currentTarget.duration || transcript.duration || 0)}
                  onPlay={() => setPlaying(true)}
                  onPause={() => setPlaying(false)}
                  onEnded={() => setPlaying(false)}
                />
              )}

              {statusTitle && !done && (
                <div className="card" style={{ marginTop: 14 }}>
                  <div className="row-between">
                    <div>
                      <div style={{ fontWeight: 700 }}>{statusTitle}</div>
                      {status === "transcribing" && <div className="small muted">Осталось примерно {fmtDuration((progress > 0.03 ? (currentTime || 1) / progress : 1))}</div>}
                    </div>
                    <Button size="sm" variant="ghost" onClick={() => api.cancelTranscript(id).then(refresh)}>Отменить</Button>
                  </div>
                  <ProgressBar value={progress} />
                </div>
              )}

              {translationProgress !== undefined && translationProgress !== null && translationProgress >= 0 && (
                <div className="card" style={{ marginTop: 14 }}>
                  <div className="row-between">
                    <div className="small">Перевожу на {transcript.translationLanguage ?? ""}… {Math.round(translationProgress * 100)}%</div>
                    <Button size="sm" variant="ghost" onClick={() => api.cancelTranslation(id).then(refresh)}>Остановить</Button>
                  </div>
                  <ProgressBar value={translationProgress} />
                </div>
              )}

              {tab === "overview" && (
                <div style={{ marginTop: 16 }}>
                  <Overview
                    transcript={transcript}
                    ai={ai}
                    live={live}
                    onSeek={(time) => seek(time, true)}
                    onOpenClips={openClips}
                    onOpenSettings={onOpenSettings}
                    onChanged={refresh}
                    toast={toast}
                  />
                </div>
              )}

              {tab === "transcript" && (
                <>
                  <div className="toolbar" style={{ marginTop: 16 }}>
                    <div className="segmented">
                      {MODES.filter((m) => m.id !== "speakers" || hasSpeakers(transcript)).map((m) => (
                        <button key={m.id} className={mode === m.id ? "active" : ""} onClick={() => setMode(m.id)}>
                          {m.icon} {m.title}
                        </button>
                      ))}
                    </div>
                    {hasSpeakers(transcript) && <Chip><Users size={11} /> {speakerList(transcript).length} спикера</Chip>}
                    <div className="toolbar-spacer" />
                    <div className="search-box" style={{ width: 190, padding: "5px 8px" }}>
                      <Search size={13} />
                      <input value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Поиск в тексте" />
                    </div>
                    <IconButton title="Мельче" onClick={() => onUpdateSettings({ textSize: Math.max(11, settings.textSize - 1) })}><Type size={14} /></IconButton>
                    <IconButton title="Крупнее" onClick={() => onUpdateSettings({ textSize: Math.min(24, settings.textSize + 1) })}><Type size={17} /></IconButton>
                    <IconButton title="Скопировать" onClick={copyText}><Clipboard size={15} /></IconButton>
                    <div style={{ position: "relative" }}>
                      <IconButton title="Перевод" onClick={() => setMenu(menu === "translate" ? null : "translate")} active={menu === "translate"} disabled={!done || ai.state !== "ready"}>
                        <Languages size={15} />
                      </IconButton>
                      {menu === "translate" && (
                        <Menu
                          onClose={() => setMenu(null)}
                          items={["Русский", "English", "Українська", "Deutsch", "Français", "Español", "Italiano", "Português", "Polski", "Türkçe", "中文", "日本語", "한국어", "العربية"].map((language) => ({
                            label: language,
                            onClick: () => {
                              setMenu(null);
                              setShowTranslation(true);
                              api.translate(id, language).then(refresh).catch((e) => toast(String(e), "error"));
                            },
                          }))}
                        />
                      )}
                    </div>
                    <div style={{ position: "relative" }}>
                      <IconButton title="Экспорт" onClick={() => setMenu(menu === "export" ? null : "export")} active={menu === "export"} disabled={!done}>
                        <Download size={15} />
                      </IconButton>
                      {menu === "export" && (
                        <Menu
                          onClose={() => setMenu(null)}
                          items={EXPORT_FORMATS.map((format) => ({
                            label: format.title,
                            onClick: () => exportAs(format.id, format.ext),
                          }))}
                        />
                      )}
                    </div>
                  </div>

                  {done && segments.length === 0 && (
                    <div className="empty-state">
                      <div className="empty-title">{query ? "Не найдено" : "Речь не найдена"}</div>
                      <div className="empty-text">{query ? "Попробуйте другой запрос" : "В записи не удалось распознать слов"}</div>
                    </div>
                  )}

                  <div style={{ marginTop: 6 }}>
                    {mode === "segments" && segments.map((segment) => {
                      const index = transcript.segments.findIndex((s) => s.id === segment.id);
                      const current = index === activeIndex;
                      const chapterTitle = chapterMap.get(segment.id);
                      return (
                        <div key={segment.id} id={`segment-${segment.id}`}>
                          {chapterTitle && <ChapterHeader title={chapterTitle} time={segment.start} />}
                          <div className={`segment-row ${current ? "current" : ""}`}>
                            <button className="ts-pill" onClick={() => seek(segment.start, true)}>{fmtTime(segment.start)}</button>
                            <div className="grow">
                              {hasSpeakers(transcript) && segment.speaker !== undefined && (
                                <SpeakerLabel transcript={transcript} speaker={segment.speaker} onEdit={(speaker) => setSpeakerEdit({ speaker, name: transcript.speakerNames?.[String(speaker)] ?? "" })} />
                              )}
                              <span className={`segment-text ${transcript.adsCutStored ? "" : isAd(transcript, segment) ? "ad" : ""}`} style={{ marginLeft: hasSpeakers(transcript) ? 6 : 0 }}>
                                <SegmentWords segment={segment} current={current} time={currentTime} query={query} onSeek={seek} />
                              </span>
                            </div>
                          </div>
                        </div>
                      );
                    })}

                    {(mode === "speakers" || mode === "text") && groups.map((group, index) => {
                      const current = group.segments.some((s) => s.id === currentSegment?.id);
                      const chapterSegment = group.segments.find((s) => chapterMap.has(s.id));
                      return (
                        <div key={index}>
                          {chapterSegment && <ChapterHeader title={chapterMap.get(chapterSegment.id)!} time={chapterSegment.start} />}
                          <div className={`turn-block ${current ? "current" : ""}`} id={`segment-${group.segments[0].id}`}>
                            {mode === "speakers" && <div className="turn-bar" style={{ background: speakerColor(group.speaker ?? 0) }} />}
                            <div className="turn-body">
                              {mode === "speakers" && (
                                <div className="turn-head">
                                  <SpeakerLabel transcript={transcript} speaker={group.speaker ?? 0} onEdit={(speaker) => setSpeakerEdit({ speaker, name: transcript.speakerNames?.[String(speaker)] ?? "" })} />
                                  <button className="ts-pill" onClick={() => seek(group.segments[0].start, true)}>{fmtTime(group.segments[0].start)}</button>
                                </div>
                              )}
                              <div className="segment-text">
                                {group.segments.map((segment) => (
                                  <span key={segment.id} style={{ marginRight: 3 }}>
                                    <SegmentWords segment={segment} current={current} time={currentTime} query={query} onSeek={seek} />
                                  </span>
                                ))}
                              </div>
                            </div>
                          </div>
                        </div>
                      );
                    })}
                  </div>
                </>
              )}
            </div>
          </div>
        )}

        {chatOpen && tab !== "clips" && (
          <ChatPanel transcript={transcript} onSeek={(time) => seek(time, true)} toast={toast} />
        )}
      </div>

      {tab !== "clips" && done && transcript.sourcePath && (
        <div className="player-bar">
          <button className="play-btn" onClick={togglePlay}>
            {playing ? <Pause size={16} fill="currentColor" /> : <Play size={16} fill="currentColor" style={{ marginLeft: 2 }} />}
          </button>
          <IconButton title="Назад на 5 секунд" onClick={() => seek(currentTime - 5)}><SkipBack size={17} /></IconButton>
          <IconButton title="Вперёд на 5 секунд" onClick={() => seek(currentTime + 5)}><SkipForward size={17} /></IconButton>
          <div className="time">{fmtTime(currentTime)}</div>
          {peaks.length > 0 ? (
            <Waveform
              peaks={peaks}
              duration={duration || transcript.duration || 0}
              current={currentTime}
              chapters={transcript.analysis?.chapters ?? []}
              ads={transcript.analysis?.ads ?? []}
              onSeek={(time) => seek(time)}
            />
          ) : (
            <input type="range" min={0} max={duration || transcript.duration || 1} step={0.1} value={currentTime} onChange={(e) => seek(Number(e.target.value))} style={{ flex: 1 }} />
          )}
          <div className="time">{fmtTime(duration || transcript.duration)}</div>
          <select className="rate-select" value={rate} onChange={(e) => setRate(Number(e.target.value))}>
            {[0.75, 1, 1.25, 1.5, 1.75, 2].map((value) => <option key={value} value={value}>{value}×</option>)}
          </select>
          <button className={`pill-toggle ${settings.followPlayback ? "active" : ""}`} onClick={() => onUpdateSettings({ followPlayback: !settings.followPlayback })} title="Следовать за воспроизведением">
            {settings.followPlayback ? <Check size={13} /> : <ChevronRight size={13} />} Текст
          </button>
        </div>
      )}

      <Modal
        open={!!speakerEdit}
        onClose={() => setSpeakerEdit(null)}
        title="Как зовут этого человека?"
        footer={
          <>
            <Button variant="ghost" onClick={() => setSpeakerEdit(null)}>Отмена</Button>
            <Button variant="primary" onClick={saveSpeaker}>Сохранить</Button>
          </>
        }
      >
        <input
          className="input"
          autoFocus
          value={speakerEdit?.name ?? ""}
          placeholder={`Спикер ${(speakerEdit?.speaker ?? 0) + 1}`}
          onChange={(e) => speakerEdit && setSpeakerEdit({ ...speakerEdit, name: e.target.value })}
          onKeyDown={(e) => e.key === "Enter" && saveSpeaker()}
        />
      </Modal>
    </div>
  );
}

function isAd(transcript: Transcript, segment: Segment): boolean {
  if (!transcript.analysis) return false;
  const mid = (segment.start + segment.end) / 2;
  return transcript.analysis.ads.some((ad) => mid >= ad.start && mid <= ad.end);
}

function buildGroups(segments: Segment[], mode: Mode): { speaker?: number; segments: Segment[] }[] {
  if (mode === "segments") return [];
  const groups: { speaker?: number; segments: Segment[] }[] = [];
  let current: { speaker?: number; segments: Segment[] } | null = null;
  for (const segment of segments) {
    const split = mode === "speakers" ? segment.speaker : current ? segment.start - current.segments[current.segments.length - 1].end > 1.5 || current.segments.length >= 6 : false;
    if (!current || split) {
      current = { speaker: mode === "speakers" ? segment.speaker : undefined, segments: [] };
      groups.push(current);
    }
    current.segments.push(segment);
  }
  return groups;
}

function SpeakerLabel({ transcript, speaker, onEdit }: { transcript: Transcript; speaker: number; onEdit: (speaker: number) => void }) {
  const name = transcript.speakerNames?.[String(speaker)] || `Спикер ${speaker + 1}`;
  return (
    <button className="speaker-label" onClick={() => onEdit(speaker)} title="Нажмите, чтобы переименовать">
      <span className="speaker-dot" style={{ background: speakerColor(speaker) }} />
      <span style={{ color: speakerColor(speaker) }}>{name}</span>
    </button>
  );
}

function ChapterHeader({ title, time }: { title: string; time: number }) {
  return (
    <div className="chapter-header">
      <span>{title}</span>
      <span className="small muted mono">{fmtTime(time)}</span>
      <span className="line" />
    </div>
  );
}

function SegmentWords({
  segment,
  current,
  time,
  query,
  onSeek,
}: {
  segment: Segment;
  current: boolean;
  time: number;
  query: string;
  onSeek: (time: number, play?: boolean) => void;
}) {
  if (!segment.words || query.trim()) {
    return <Highlighted text={segment.text} query={query} />;
  }
  let activeWord = -1;
  for (let i = 0; i < segment.words.length; i++) {
    if (segment.words[i].start <= time + 0.05) activeWord = i;
  }
  return (
    <>
      {segment.words.map((word, index) => (
        <span
          key={index}
          className={`word ${current && index === activeWord ? "active" : ""}`}
          onClick={() => onSeek(word.start, true)}
        >
          {word.text}
        </span>
      ))}
    </>
  );
}

function Highlighted({ text, query }: { text: string; query: string }) {
  const q = query.trim();
  if (!q) return <>{text}</>;
  const parts = text.split(new RegExp(`(${q.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")})`, "ig"));
  return (
    <>
      {parts.map((part, index) =>
        part.toLowerCase() === q.toLowerCase() ? <mark key={index}>{part}</mark> : <span key={index}>{part}</span>,
      )}
    </>
  );
}
