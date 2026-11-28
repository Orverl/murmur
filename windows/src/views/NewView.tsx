import { useState } from "react";
import {
  ArrowDownToLine,
  ChevronRight,
  Cpu,
  DownloadCloud,
  Globe2,
  Link2,
  Mic,
  Plus,
  Sparkles,
  Users,
  Wand2,
} from "lucide-react";
import { fmtSize } from "../format";
import type { Language, Settings, WhisperModel } from "../types";
import { Button, Card, Chip } from "../ui";

export default function NewView({
  settings,
  languages,
  models,
  modelProgress,
  dragOver,
  onOpenFiles,
  onDownloader,
  onRecorder,
  onUpdateSettings,
  onDownloadModel,
}: {
  settings: Settings;
  languages: Language[];
  models: WhisperModel[];
  modelProgress: Record<string, number>;
  dragOver: boolean;
  onOpenFiles: () => void;
  onDownloader: () => void;
  onRecorder: () => void;
  onUpdateSettings: (patch: Partial<Settings>) => void;
  onDownloadModel: (id: string) => void;
}) {
  const [showOptions, setShowOptions] = useState(false);
  const selected = models.find((m) => m.id === settings.modelID);
  const progress = modelProgress[settings.modelID];
  const summary = [
    selected?.name ?? settings.modelID,
    settings.language === "auto" ? "язык авто" : languages.find((l) => l.code === settings.language)?.name,
    settings.diarize ? "спикеры" : null,
    settings.translate ? "перевод на англ." : null,
  ]
    .filter(Boolean)
    .join(" · ");

  return (
    <div className="page-scroll">
      <div className="page" style={{ paddingTop: 42 }}>
        <div style={{ textAlign: "center", marginBottom: 26 }}>
          <h1 className="page-title">Новая расшифровка</h1>
          <div className="page-sub">Всё распознаётся локально на вашем компьютере — файлы никуда не отправляются</div>
        </div>

        <button className={`dropzone ${dragOver ? "over" : ""}`} onClick={onOpenFiles}>
          <div className="dropzone-circle">
            <ArrowDownToLine size={32} />
          </div>
          <div>
            <div style={{ fontSize: 20, fontWeight: 700 }}>Перетащите аудио или видео</div>
            <div className="muted" style={{ marginTop: 5 }}>или нажмите, чтобы выбрать файлы</div>
          </div>
          <div className="row" style={{ gap: 5, flexWrap: "wrap", justifyContent: "center" }}>
            {["MP3", "M4A", "WAV", "MP4", "MOV", "OGG", "FLAC"].map((ext) => (
              <Chip key={ext}>{ext}</Chip>
            ))}
          </div>
        </button>

        <div className="source-cards" style={{ marginTop: 14 }}>
          <Card className="source-card" onClick={onDownloader} style={{ cursor: "pointer" }}>
            <div className="tile" style={{ background: "rgba(40,127,250,.14)", color: "#4b9cff" }}>
              <Link2 size={19} />
            </div>
            <div className="grow">
              <div style={{ fontWeight: 700 }}>Скачать по ссылке</div>
              <div className="small muted" style={{ marginTop: 2 }}>YouTube, VK, Rutube и 1000+ сайтов</div>
            </div>
            <ChevronRight size={17} className="muted" />
          </Card>
          <Card className="source-card" onClick={onRecorder} style={{ cursor: "pointer" }}>
            <div className="tile" style={{ background: "rgba(239,91,91,.14)", color: "#ef5b5b" }}>
              <Mic size={19} />
            </div>
            <div className="grow">
              <div style={{ fontWeight: 700 }}>Записать созвон</div>
              <div className="small muted" style={{ marginTop: 2 }}>Zoom, Telegram, Meet, Discord</div>
            </div>
            <ChevronRight size={17} className="muted" />
          </Card>
        </div>

        {!selected?.installed && (
          <div className="banner" style={{ marginTop: 14 }}>
            <DownloadCloud size={22} style={{ color: "var(--accent)", flex: "none" }} />
            <div className="grow">
              <div style={{ fontWeight: 700 }}>Модель «{selected?.name ?? settings.modelID}» ещё не скачана</div>
              {progress !== undefined ? (
                <div style={{ marginTop: 6 }}>
                  <div className="progress">
                    <div style={{ width: `${Math.round(progress * 100)}%` }} />
                  </div>
                  <div className="small muted" style={{ marginTop: 4 }}>{Math.round(progress * 100)}%</div>
                </div>
              ) : (
                <div className="small muted" style={{ marginTop: 2 }}>
                  Размер {selected ? fmtSize(selected.sizeMb) : "—"}, скачивается один раз
                </div>
              )}
            </div>
            {progress === undefined && selected && (
              <Button variant="primary" onClick={() => onDownloadModel(settings.modelID)}>
                Скачать
              </Button>
            )}
          </div>
        )}

        <div style={{ marginTop: 20 }}>
          <button
            className="row"
            style={{ background: "none", border: 0, padding: 0, width: "100%", color: "var(--text)" }}
            onClick={() => setShowOptions((v) => !v)}
          >
            <ChevronRight
              size={15}
              className="muted"
              style={{ transform: showOptions ? "rotate(90deg)" : undefined, transition: "transform .15s" }}
            />
            <span style={{ fontWeight: 600 }}>Настройки распознавания</span>
            <span className="small muted" style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
              · {summary}
            </span>
          </button>

          {showOptions && (
            <div className="options-panel" style={{ marginTop: 10 }}>
              <div className="option-row">
                <div className="opt-icon"><Cpu size={17} /></div>
                <div className="grow">
                  <div className="option-title">Модель</div>
                  <div className="option-sub">Точность и скорость распознавания</div>
                </div>
                <select
                  className="select"
                  style={{ width: 280 }}
                  value={settings.modelID}
                  onChange={(e) => onUpdateSettings({ modelID: e.target.value })}
                >
                  {models.map((m) => (
                    <option key={m.id} value={m.id}>
                      {m.name}{m.installed ? "" : " — не скачана"}
                    </option>
                  ))}
                </select>
              </div>
              <div className="option-row">
                <div className="opt-icon"><Globe2 size={17} /></div>
                <div className="grow">
                  <div className="option-title">Язык речи</div>
                </div>
                <select
                  className="select"
                  style={{ width: 280 }}
                  value={settings.language}
                  onChange={(e) => onUpdateSettings({ language: e.target.value })}
                >
                  {languages.map((l) => (
                    <option key={l.code} value={l.code}>{l.name}</option>
                  ))}
                </select>
              </div>
              <div className="option-row">
                <div className="opt-icon"><Users size={17} /></div>
                <div className="grow">
                  <div className="option-title">Разделять по спикерам</div>
                  <div className="option-sub">Определяет, кто что сказал</div>
                </div>
                {settings.diarize && (
                  <select
                    className="select"
                    style={{ width: 170 }}
                    value={settings.speakerCount}
                    onChange={(e) => onUpdateSettings({ speakerCount: Number(e.target.value) })}
                  >
                    <option value={0}>Сколько людей — авто</option>
                    {[2, 3, 4, 5, 6, 7, 8].map((n) => (
                      <option key={n} value={n}>{n} человека</option>
                    ))}
                  </select>
                )}
                <button
                  className={`switch ${settings.diarize ? "on" : ""}`}
                  onClick={() => onUpdateSettings({ diarize: !settings.diarize })}
                >
                  <span />
                </button>
              </div>
              <div className="option-row">
                <div className="opt-icon"><Wand2 size={17} /></div>
                <div className="grow">
                  <div className="option-title">Перевести на английский</div>
                  <div className="option-sub">Встроенный перевод Whisper</div>
                </div>
                <button
                  className={`switch ${settings.translate ? "on" : ""}`}
                  onClick={() => onUpdateSettings({ translate: !settings.translate })}
                >
                  <span />
                </button>
              </div>
              <div className="option-row">
                <div className="opt-icon"><Sparkles size={17} /></div>
                <div className="grow">
                  <div className="option-title">Повышенная точность</div>
                  <div className="option-sub">Beam search: медленнее примерно в 2 раза</div>
                </div>
                <button
                  className={`switch ${settings.highAccuracy ? "on" : ""}`}
                  onClick={() => onUpdateSettings({ highAccuracy: !settings.highAccuracy })}
                >
                  <span />
                </button>
              </div>
              <div className="option-row" style={{ alignItems: "flex-start" }}>
                <div className="opt-icon" style={{ marginTop: 2 }}><Plus size={17} /></div>
                <div className="grow">
                  <div className="option-title">Словарь</div>
                  <div className="option-sub">Имена, термины, названия компаний — модель будет писать их правильно</div>
                  <textarea
                    className="textarea"
                    style={{ marginTop: 7 }}
                    placeholder="Например: Murmur, Ollama, Дмитрий…"
                    value={settings.prompt}
                    onChange={(e) => onUpdateSettings({ prompt: e.target.value })}
                  />
                </div>
              </div>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
