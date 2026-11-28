import { useState } from "react";
import { openPath } from "@tauri-apps/plugin-opener";
import {
  AlertTriangle,
  ArrowDownToLine,
  CheckCircle2,
  Download,
  FolderOpen,
  Link2,
  Loader2,
  Music,
  RefreshCw,
  Trash2,
  Video,
  X,
} from "lucide-react";
import { api } from "../api";
import { fmtTime } from "../format";
import type { DownloadJob, DownloadOptions, MediaInfo, ToolsStatus } from "../types";
import { Button, Card, Chip, ProgressBar, Toggle } from "../ui";

export default function DownloaderView({
  tools,
  downloads,
  ytdlpProgress,
  downloadsPath,
  toast,
}: {
  tools: ToolsStatus | null;
  downloads: DownloadJob[];
  ytdlpProgress?: number;
  downloadsPath: string;
  toast: (message: string, kind?: "info" | "success" | "error" | "warn") => void;
}) {
  const [link, setLink] = useState("");
  const [info, setInfo] = useState<MediaInfo | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [options, setOptions] = useState<DownloadOptions>({
    kind: "video",
    maxHeight: 0,
    audioFormat: "m4a",
    subtitles: false,
    wholePlaylist: false,
    transcribe: true,
  });

  async function lookup() {
    const url = link.trim();
    if (!url || loading) return;
    setLoading(true);
    setError(null);
    setInfo(null);
    try {
      const found = await api.probeUrl(url);
      setInfo(found);
      setOptions((o) => ({ ...o, wholePlaylist: found.isPlaylist }));
    } catch (e) {
      setError(String(e));
    } finally {
      setLoading(false);
    }
  }

  async function start() {
    if (!info) return;
    try {
      await api.startDownload(info, options);
      toast("Загрузка добавлена в очередь", "success");
      setInfo(null);
      setLink("");
    } catch (e) {
      toast(String(e), "error");
    }
  }

  async function install() {
    try {
      await api.installYtdlp();
    } catch (e) {
      toast(String(e), "error");
    }
  }

  return (
    <div className="page-scroll">
      <div className="page page-wide">
        <div style={{ marginBottom: 18 }}>
          <h1 className="page-title">Скачать по ссылке</h1>
          <div className="page-sub">YouTube, VK Видео, Rutube, TikTok, Instagram, X, SoundCloud и ещё 1000+ сайтов</div>
        </div>

        {!tools?.ytdlp && (
          <Card className="row" style={{ gap: 14 }}>
            <div className="tile" style={{ width: 46, height: 46, borderRadius: 12, background: "color-mix(in srgb, var(--accent) 14%, transparent)", color: "var(--accent)", display: "grid", placeItems: "center" }}>
              <Download size={22} />
            </div>
            <div className="grow">
              <div style={{ fontWeight: 700 }}>Нужен загрузчик yt-dlp</div>
              <div className="small muted" style={{ marginTop: 3 }}>
                Бесплатный open-source движок, ~35 МБ. Скачивается с официального GitHub и проверяется по контрольной сумме.
              </div>
              {ytdlpProgress !== undefined && (
                <div style={{ marginTop: 8 }}>
                  <ProgressBar value={ytdlpProgress} />
                </div>
              )}
            </div>
            <Button variant="primary" onClick={install} disabled={ytdlpProgress !== undefined}>
              {ytdlpProgress !== undefined ? "Установка…" : "Установить"}
            </Button>
          </Card>
        )}

        {tools?.ytdlp && (
          <>
            <div className="link-field">
              <Link2 size={18} className="muted" />
              <input
                value={link}
                onChange={(e) => setLink(e.target.value)}
                placeholder="Вставьте ссылку на видео, плейлист или трек"
                onKeyDown={(e) => e.key === "Enter" && lookup()}
              />
              {link && (
                <button className="icon-btn" onClick={() => { setLink(""); setInfo(null); setError(null); }}>
                  <X size={16} />
                </button>
              )}
              <Button variant="primary" onClick={lookup} disabled={!link.trim() || loading}>
                {loading ? <Loader2 size={15} className="mini-ring" style={{ animation: "spin 1s linear infinite" }} /> : "Найти"}
              </Button>
            </div>

            {error && (
              <div className="banner warn" style={{ marginTop: 12 }}>
                <AlertTriangle size={18} />
                <div className="grow small">{error}</div>
              </div>
            )}

            {info && (
              <Card style={{ marginTop: 14 }}>
                <div className="dl-preview">
                  {info.thumbnail ? (
                    <img className="dl-thumb" src={info.thumbnail} alt="" />
                  ) : (
                    <div className="dl-thumb" />
                  )}
                  <div className="grow">
                    <div style={{ fontSize: 17, fontWeight: 700, lineHeight: 1.35 }}>{info.title}</div>
                    <div className="chips" style={{ marginTop: 8 }}>
                      {info.uploader && <Chip>{info.uploader}</Chip>}
                      {info.duration && <Chip>{fmtTime(info.duration)}</Chip>}
                      {info.isPlaylist && <Chip className="accent">Плейлист · {info.entryCount}</Chip>}
                      {info.site && <Chip>{info.site}</Chip>}
                    </div>
                  </div>
                </div>

                <div className="options-panel" style={{ marginTop: 14 }}>
                  <div className="option-row">
                    <div className="opt-icon"><Video size={17} /></div>
                    <div className="grow"><div className="option-title">Что скачать</div></div>
                    <div className="segmented">
                      <button className={options.kind === "video" ? "active" : ""} onClick={() => setOptions({ ...options, kind: "video" })}>Видео</button>
                      <button className={options.kind === "audio" ? "active" : ""} onClick={() => setOptions({ ...options, kind: "audio" })}>Только звук</button>
                    </div>
                  </div>
                  {options.kind === "video" ? (
                    <div className="option-row">
                      <div className="opt-icon"><ArrowDownToLine size={17} /></div>
                      <div className="grow"><div className="option-title">Качество</div></div>
                      <select
                        className="select"
                        style={{ width: 220 }}
                        value={options.maxHeight}
                        onChange={(e) => setOptions({ ...options, maxHeight: Number(e.target.value) })}
                      >
                        <option value={0}>Лучшее</option>
                        {[2160, 1440, 1080, 720, 480, 360]
                          .filter((h) => info.heights.length === 0 || info.heights.some((x) => x >= h))
                          .map((h) => (
                            <option key={h} value={h}>{h >= 2160 ? "4K" : h >= 1440 ? "2K" : `${h}p`}</option>
                          ))}
                      </select>
                    </div>
                  ) : (
                    <div className="option-row">
                      <div className="opt-icon"><Music size={17} /></div>
                      <div className="grow"><div className="option-title">Формат</div></div>
                      <select
                        className="select"
                        style={{ width: 220 }}
                        value={options.audioFormat}
                        onChange={(e) => setOptions({ ...options, audioFormat: e.target.value as "m4a" | "mp3" })}
                      >
                        <option value="m4a">M4A · без потерь качества</option>
                        <option value="mp3">MP3</option>
                      </select>
                    </div>
                  )}
                  {info.isPlaylist && (
                    <div className="option-row">
                      <div className="opt-icon"><FolderOpen size={17} /></div>
                      <div className="grow"><div className="option-title">Весь плейлист</div></div>
                      <Toggle checked={options.wholePlaylist} onChange={(v) => setOptions({ ...options, wholePlaylist: v })} />
                    </div>
                  )}
                  <div className="option-row">
                    <div className="opt-icon"><RefreshCw size={17} /></div>
                    <div className="grow"><div className="option-title">Скачать субтитры</div><div className="option-sub">Русские и английские, если есть</div></div>
                    <Toggle checked={options.subtitles} onChange={(v) => setOptions({ ...options, subtitles: v })} />
                  </div>
                  <div className="option-row">
                    <div className="opt-icon"><CheckCircle2 size={17} /></div>
                    <div className="grow"><div className="option-title">Сразу расшифровать</div></div>
                    <Toggle checked={options.transcribe} onChange={(v) => setOptions({ ...options, transcribe: v })} />
                  </div>
                </div>

                <div className="row-between" style={{ marginTop: 14 }}>
                  <div className="small muted">Папка: {downloadsPath}</div>
                  <Button variant="primary" size="lg" onClick={start}>
                    <Download size={17} /> Скачать
                  </Button>
                </div>
              </Card>
            )}
          </>
        )}

        {downloads.length > 0 && (
          <div style={{ marginTop: 22 }}>
            <div className="row-between">
              <div style={{ fontWeight: 700 }}>Загрузки</div>
              <div className="row" style={{ gap: 6 }}>
                <Button size="sm" variant="ghost" onClick={() => openPath(downloadsPath)}>
                  <FolderOpen size={14} /> Папка
                </Button>
                <Button size="sm" variant="ghost" onClick={() => api.clearDownloads()}>
                  Очистить завершённые
                </Button>
              </div>
            </div>
            <div className="dl-jobs" style={{ marginTop: 9 }}>
              {downloads.map((job) => (
                <div className="dl-job" key={job.id}>
                  {job.thumbnail ? <img src={job.thumbnail} alt="" style={{ width: 84, height: 48, borderRadius: 7, objectFit: "cover" }} /> : <div style={{ width: 84, height: 48, borderRadius: 7, background: "var(--bg-3)" }} />}
                  <div className="dl-job-main">
                    <div className="dl-job-title">{job.title}</div>
                    <div className="dl-job-sub">
                      {job.status === "done" && "Готово"}
                      {job.status === "failed" && <span style={{ color: "var(--danger)" }}>{job.error ?? "Ошибка"}</span>}
                      {job.status === "cancelled" && "Отменено"}
                      {(job.status === "downloading" || job.status === "processing") && (
                        <>
                          {job.stage ?? `${Math.round(job.progress * 100)}%`}
                          {job.speed ? ` · ${job.speed}` : ""}
                          {job.eta ? ` · осталось ${job.eta}` : ""}
                        </>
                      )}
                      {job.status === "done" && job.options.transcribe && " · отправлено на расшифровку"}
                    </div>
                    {(job.status === "downloading" || job.status === "processing") && <ProgressBar value={job.progress} />}
                  </div>
                  <div className="row" style={{ gap: 3 }}>
                    {job.status === "done" && (
                      <button className="icon-btn" title="Показать файл" onClick={() => job.files[0] && openPath(job.files[0])}>
                        <FolderOpen size={16} />
                      </button>
                    )}
                    {(job.status === "downloading" || job.status === "processing") && (
                      <button className="icon-btn danger" title="Отменить" onClick={() => api.cancelDownload(job.id)}>
                        <X size={16} />
                      </button>
                    )}
                    <button className="icon-btn danger" title="Удалить из списка" onClick={() => api.removeDownload(job.id)}>
                      <Trash2 size={16} />
                    </button>
                  </div>
                </div>
              ))}
            </div>
          </div>
        )}

        <div className="small muted" style={{ marginTop: 22, lineHeight: 1.6 }}>
          Сайты часто меняются — если что-то перестало качаться, переустановите загрузчик в настройках.
        </div>
      </div>
    </div>
  );
}
