import { useState } from "react";
import { openPath, openUrl } from "@tauri-apps/plugin-opener";
import {
  Cpu,
  Film,
  FolderOpen,
  Gauge,
  Info,
  Keyboard,
  RefreshCw,
  Sparkles,
  Trash2,
  Wand2,
} from "lucide-react";
import { fmtSize } from "../format";
import type { AiStatus, Language, PathsPayload, Settings, WhisperModel } from "../types";
import { Button, Chip, Modal, ProgressBar, Toggle } from "../ui";

const ACCENTS: Record<string, string> = {
  violet: "#665ef5",
  blue: "#287ffa",
  teal: "#0d9ea8",
  green: "#33a854",
  orange: "#f5841f",
  pink: "#ed4d8f",
  graphite: "#6b7079",
};

const TABS = [
  { id: "general", title: "Основные", icon: <Gauge size={15} /> },
  { id: "models", title: "Модели", icon: <Cpu size={15} /> },
  { id: "recognition", title: "Распознавание", icon: <Wand2 size={15} /> },
  { id: "ai", title: "ИИ", icon: <Sparkles size={15} /> },
  { id: "clips", title: "Клипы", icon: <Film size={15} /> },
  { id: "keys", title: "Клавиши", icon: <Keyboard size={15} /> },
  { id: "about", title: "О программе", icon: <Info size={15} /> },
] as const;

type TabId = (typeof TABS)[number]["id"];

export default function SettingsDialog({
  open,
  onClose,
  settings,
  models,
  modelProgress,
  ai,
  languages,
  paths,
  aiRecommended,
  version,
  onUpdate,
  onDownloadModel,
  onCancelModel,
  onDeleteModel,
  onAiPrepare,
  onAiDownload,
  onAiSetModel,
}: {
  open: boolean;
  onClose: () => void;
  settings: Settings;
  models: WhisperModel[];
  modelProgress: Record<string, number>;
  ai: AiStatus;
  languages: Language[];
  paths: PathsPayload;
  aiRecommended: [string, string, string, string][];
  version: string;
  onUpdate: (patch: Partial<Settings>) => void;
  onDownloadModel: (id: string) => void;
  onCancelModel: (id: string) => void;
  onDeleteModel: (id: string) => void;
  onAiPrepare: () => void;
  onAiDownload: (model: string) => void;
  onAiSetModel: (model: string) => void;
}) {
  const [tab, setTab] = useState<TabId>("general");

  return (
    <Modal open={open} onClose={onClose} title="Настройки" wide>
      <div className="settings-layout">
        <div className="settings-tabs">
          {TABS.map((item) => (
            <button
              key={item.id}
              className={`settings-tab ${tab === item.id ? "active" : ""}`}
              onClick={() => setTab(item.id)}
            >
              {item.icon}
              {item.title}
            </button>
          ))}
        </div>
        <div className="settings-pane">
          {tab === "general" && (
            <>
              <div className="form-group">
                <label>Тема</label>
                <div className="segmented">
                  {[
                    ["system", "Как в системе"],
                    ["light", "Светлая"],
                    ["dark", "Тёмная"],
                  ].map(([value, title]) => (
                    <button
                      key={value}
                      className={settings.appearance === value ? "active" : ""}
                      onClick={() => onUpdate({ appearance: value as Settings["appearance"] })}
                    >
                      {title}
                    </button>
                  ))}
                </div>
              </div>
              <div className="form-group">
                <label>Цвет</label>
                <div className="swatches">
                  {Object.entries(ACCENTS).map(([name, color]) => (
                    <button
                      key={name}
                      title={name}
                      className={`swatch ${settings.accent === name ? "active" : ""}`}
                      style={{ background: color }}
                      onClick={() => onUpdate({ accent: name })}
                    />
                  ))}
                </div>
              </div>
              <div className="form-row">
                <div className="grow">Размер текста<span className="sub">{settings.textSize}px</span></div>
                <input
                  type="range"
                  min={12}
                  max={22}
                  step={1}
                  value={settings.textSize}
                  onChange={(e) => onUpdate({ textSize: Number(e.target.value) })}
                />
              </div>
              <div className="form-row">
                <div className="grow">Открывать запись на вкладке</div>
                <select className="select" style={{ width: 230 }} value={settings.openTab} onChange={(e) => onUpdate({ openTab: e.target.value as Settings["openTab"] })}>
                  <option value="smart">Обзор, если есть разбор</option>
                  <option value="overview">Всегда «Обзор»</option>
                  <option value="transcript">Всегда «Расшифровка»</option>
                </select>
              </div>
              <div className="form-row">
                <div className="grow">Прокручивать текст за воспроизведением</div>
                <Toggle checked={settings.followPlayback} onChange={(v) => onUpdate({ followPlayback: v })} />
              </div>
              <div className="form-row">
                <div className="grow">Звук, когда расшифровка готова</div>
                <Toggle checked={settings.doneSound} onChange={(v) => onUpdate({ doneSound: v })} />
              </div>
              <div className="form-row">
                <div className="grow">Уведомление, если Murmur в фоне</div>
                <Toggle checked={settings.doneNotify} onChange={(v) => onUpdate({ doneNotify: v })} />
              </div>
              <div className="form-row">
                <div className="grow">Иконка в системном трее</div>
                <Toggle checked={settings.menuBar} onChange={(v) => onUpdate({ menuBar: v })} />
              </div>
              <div style={{ marginTop: 16 }}>
                <div className="section-title">Папки</div>
                <div className="form-row">
                  <div className="grow">Данные Murmur<span className="sub">{paths.root}</span></div>
                  <Button size="sm" variant="ghost" onClick={() => openPath(paths.root)}><FolderOpen size={14} /> Открыть</Button>
                </div>
                <div className="form-row">
                  <div className="grow">Журнал<span className="sub">{paths.root}/murmur.log</span></div>
                  <Button size="sm" variant="ghost" onClick={() => openPath(`${paths.root}/murmur.log`)}><FolderOpen size={14} /> Открыть</Button>
                </div>
                <div className="form-row">
                  <div className="grow">Загрузки<span className="sub">{paths.downloads}</span></div>
                  <Button size="sm" variant="ghost" onClick={() => openPath(paths.downloads)}><FolderOpen size={14} /> Открыть</Button>
                </div>
                <div className="form-row">
                  <div className="grow">Клипы<span className="sub">{paths.clips}</span></div>
                  <Button size="sm" variant="ghost" onClick={() => openPath(paths.clips)}><FolderOpen size={14} /> Открыть</Button>
                </div>
              </div>
            </>
          )}

          {tab === "models" && (
            <>
              <div className="small muted" style={{ marginBottom: 12, lineHeight: 1.5 }}>
                Модель распознавания речи. Скачивается один раз и работает без интернета.
              </div>
              {models.map((model) => {
                const selected = settings.modelID === model.id;
                const progress = modelProgress[model.id];
                return (
                  <div key={model.id} className={`model-row ${selected ? "selected" : ""}`} onClick={() => onUpdate({ modelID: model.id })}>
                    <div style={{ color: selected ? "var(--accent)" : "var(--muted)" }}>{selected ? "●" : "○"}</div>
                    <div className="grow">
                      <div className="model-name">{model.name} <span className="small muted">{fmtSize(model.sizeMb)}</span></div>
                      <div className="model-note">{model.note}</div>
                    </div>
                    <div className="meter-dots" style={{ marginRight: 6 }}>
                      {[1, 2, 3, 4, 5].map((i) => <span key={i} className={i <= model.speed ? "on" : ""} />)}
                    </div>
                    {progress !== undefined ? (
                      <div style={{ width: 120 }}>
                        <ProgressBar value={progress} />
                        <button className="btn btn-ghost btn-sm" style={{ marginTop: 4 }} onClick={(e) => { e.stopPropagation(); onCancelModel(model.id); }}>Отменить</button>
                      </div>
                    ) : model.installed ? (
                      <div className="row" style={{ gap: 6 }}>
                        <span className="small" style={{ color: "var(--green)" }}>Скачана</span>
                        <button className="icon-btn danger" onClick={(e) => { e.stopPropagation(); onDeleteModel(model.id); }}>
                          <Trash2 size={15} />
                        </button>
                      </div>
                    ) : (
                      <Button size="sm" onClick={(e) => { e.stopPropagation(); onDownloadModel(model.id); }}>Скачать</Button>
                    )}
                  </div>
                );
              })}
              <Button size="sm" variant="ghost" onClick={() => openPath(`${paths.root}/Models`)}>
                <FolderOpen size={14} /> Открыть папку моделей
              </Button>
            </>
          )}

          {tab === "recognition" && (
            <>
              <div className="form-row">
                <div className="grow">Разделять по спикерам<span className="sub">При первом использовании скачается модель (~30 МБ)</span></div>
                <Toggle checked={settings.diarize} onChange={(v) => onUpdate({ diarize: v })} />
              </div>
              <div className="form-row">
                <div className="grow">Количество людей</div>
                <select className="select" style={{ width: 210 }} disabled={!settings.diarize} value={settings.speakerCount} onChange={(e) => onUpdate({ speakerCount: Number(e.target.value) })}>
                  <option value={0}>Определять автоматически</option>
                  {[2, 3, 4, 5, 6, 7, 8].map((n) => <option key={n} value={n}>{n}</option>)}
                </select>
              </div>
              <div className="form-row">
                <div className="grow">Язык речи по умолчанию</div>
                <select className="select" style={{ width: 230 }} value={settings.language} onChange={(e) => onUpdate({ language: e.target.value })}>
                  {languages.map((l) => <option key={l.code} value={l.code}>{l.name}</option>)}
                </select>
              </div>
              <div className="form-row">
                <div className="grow">Переводить на английский</div>
                <Toggle checked={settings.translate} onChange={(v) => onUpdate({ translate: v })} />
              </div>
              <div className="form-row">
                <div className="grow">Повышенная точность<span className="sub">Beam search: меньше ошибок, но примерно в 2 раза медленнее</span></div>
                <Toggle checked={settings.highAccuracy} onChange={(v) => onUpdate({ highAccuracy: v })} />
              </div>
              <div className="form-group" style={{ marginTop: 16 }}>
                <label>Словарь</label>
                <textarea className="textarea" value={settings.prompt} onChange={(e) => onUpdate({ prompt: e.target.value })} placeholder="Имена, термины, названия компаний…" />
                <div className="small muted" style={{ marginTop: 5 }}>
                  Перечислите слова, которые часто встречаются в ваших записях, — модель будет писать их правильно.
                </div>
              </div>
            </>
          )}

          {tab === "ai" && (
            <>
              <div className="banner" style={{ marginBottom: 14 }}>
                <Sparkles size={20} style={{ color: "var(--accent)", flex: "none" }} />
                <div className="grow">
                  <div style={{ fontWeight: 700 }}>
                    {ai.state === "ready" && "Локальный ИИ готов"}
                    {ai.state === "checking" && "Проверяю Ollama…"}
                    {ai.state === "notInstalled" && "Ollama не найден"}
                    {ai.state === "needsModel" && "Нужна ИИ-модель"}
                    {ai.state === "downloading" && "Скачиваю модель…"}
                    {ai.state === "failed" && "ИИ недоступен"}
                  </div>
                  <div className="small muted" style={{ marginTop: 3 }}>
                    Сводки, главы, задачи, чат, перевод и клипы — локально, через Ollama.
                  </div>
                  {ai.error && <div className="small" style={{ color: "var(--orange, #f59e0b)", marginTop: 4 }}>{ai.error}</div>}
                  {ai.state === "downloading" && ai.progress !== undefined && <ProgressBar value={ai.progress} />}
                </div>
                {ai.state === "notInstalled" && (
                  <>
                    <Button size="sm" onClick={() => openUrl("https://ollama.com/download/windows")}>Скачать Ollama</Button>
                    <Button size="sm" onClick={onAiPrepare}><RefreshCw size={14} /> Проверить</Button>
                  </>
                )}
                {(ai.state === "needsModel" || ai.state === "failed") && (
                  <Button size="sm" onClick={() => onAiDownload(ai.model)} variant="primary">Скачать модель</Button>
                )}
              </div>
              <div className="form-row">
                <div className="grow">Модель</div>
                <select className="select" style={{ width: 280 }} value={settings.ollamaModel} onChange={(e) => onAiSetModel(e.target.value)}>
                  {aiRecommended.map(([id, name, size, note]) => (
                    <option key={id} value={id}>{name} · {size} — {note}</option>
                  ))}
                  {ai.installedModels.filter((name) => !aiRecommended.some(([id]) => name === id || name.startsWith(`${id}:`))).map((name) => (
                    <option key={name} value={name}>{name}</option>
                  ))}
                </select>
              </div>
              <div className="form-row">
                <div className="grow">Разбирать запись автоматически<span className="sub">Сводка, главы, задачи, реклама и моменты для клипов</span></div>
                <Toggle checked={settings.autoAnalyze} onChange={(v) => onUpdate({ autoAnalyze: v })} />
              </div>
              <div className="form-group" style={{ marginTop: 14 }}>
                <label>Адрес Ollama</label>
                <input className="input" value={settings.ollamaURL} onChange={(e) => onUpdate({ ollamaURL: e.target.value })} />
                <div className="small muted" style={{ marginTop: 5 }}>
                  ИИ работает на вашем компьютере. Тексты никуда не отправляются.
                </div>
              </div>
            </>
          )}

          {tab === "clips" && (
            <>
              <div className="form-row">
                <div className="grow">Субтитры</div>
                <select className="select" style={{ width: 220 }} value={settings["clip.style"]} onChange={(e) => onUpdate({ "clip.style": e.target.value })}>
                  <option value="karaoke">Караоке</option>
                  <option value="bold">Жирный</option>
                  <option value="neon">Неон</option>
                  <option value="minimal">Минимал</option>
                </select>
              </div>
              <div className="form-row">
                <div className="grow">Положение субтитров</div>
                <div className="segmented">
                  <button className={settings["clip.position"] === "lower" ? "active" : ""} onClick={() => onUpdate({ "clip.position": "lower" })}>Внизу</button>
                  <button className={settings["clip.position"] === "middle" ? "active" : ""} onClick={() => onUpdate({ "clip.position": "middle" })}>По центру</button>
                </div>
              </div>
              <div className="form-row">
                <div className="grow">Размер</div>
                <input type="range" min={0.7} max={1.4} step={0.05} value={settings["clip.textScale"]} onChange={(e) => onUpdate({ "clip.textScale": Number(e.target.value) })} />
              </div>
              <div className="form-row">
                <div className="grow">Заголовок в первые 3 секунды</div>
                <Toggle checked={settings["clip.showTitle"]} onChange={(v) => onUpdate({ "clip.showTitle": v })} />
              </div>
              <div className="form-row">
                <div className="grow">Следить за говорящим<span className="sub">Ведёт лицо в кадре; при нескольких людях — самое крупное</span></div>
                <Toggle checked={settings["clip.follow"]} onChange={(v) => onUpdate({ "clip.follow": v })} />
              </div>
              <div className="form-row">
                <div className="grow">Приближение</div>
                <div className="segmented">
                  <button className={settings["clip.zoomStyle"] === "none" ? "active" : ""} onClick={() => onUpdate({ "clip.zoomStyle": "none" })}>Выкл</button>
                  <button className={settings["clip.zoomStyle"] === "smooth" ? "active" : ""} onClick={() => onUpdate({ "clip.zoomStyle": "smooth" })}>Плавный</button>
                  <button className={settings["clip.zoomStyle"] === "accents" ? "active" : ""} onClick={() => onUpdate({ "clip.zoomStyle": "accents" })}>Акценты</button>
                </div>
              </div>
              <div className="form-row">
                <div className="grow">Плавное появление и затухание</div>
                <Toggle checked={settings["clip.fade"]} onChange={(v) => onUpdate({ "clip.fade": v })} />
              </div>
            </>
          )}

          {tab === "keys" && (
            <div>
              {[
                ["Новая расшифровка", "Ctrl+N"],
                ["Открыть файлы", "Ctrl+O"],
                ["Скачать по ссылке", "Ctrl+L"],
                ["Записать созвон", "Ctrl+Shift+R"],
                ["Воспроизведение / пауза", "Пробел"],
                ["Назад / вперёд на 5 с", "← / →"],
                ["Чат с записью", "Ctrl+J"],
                ["Клипы", "Ctrl+Shift+K"],
                ["Поиск в тексте", "Ctrl+F"],
                ["Размер текста", "Ctrl+ + / −"],
                ["Настройки", "Ctrl+,"],
              ].map(([title, key]) => (
                <div className="form-row" key={title}>
                  <div className="grow">{title}</div>
                  <Chip>{key}</Chip>
                </div>
              ))}
            </div>
          )}

          {tab === "about" && (
            <div style={{ textAlign: "center", paddingTop: 6 }}>
              <div className="brand-icon" style={{ width: 64, height: 64, borderRadius: 18, margin: "0 auto 12px" }}>
                <Sparkles size={30} />
              </div>
              <div style={{ fontSize: 24, fontWeight: 700 }}>Murmur</div>
              <div className="muted" style={{ marginTop: 3 }}>Версия {version}</div>
              <div className="small muted" style={{ maxWidth: 420, margin: "12px auto", lineHeight: 1.6 }}>
                Бесплатное приложение с открытым исходным кодом. Расшифровка, созвоны, локальный ИИ и клипы — всё на вашем компьютере.
              </div>
              <div className="about-credits">
                Сделано на открытых проектах: whisper.cpp (MIT) · sherpa-onnx (Apache 2.0) · yt-dlp (Unlicense) · Ollama (MIT) · модели Whisper (MIT), pyannote, Qwen (Apache 2.0)
              </div>
            </div>
          )}
        </div>
      </div>
    </Modal>
  );
}
