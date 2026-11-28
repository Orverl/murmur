import { useMemo, useState } from "react";
import { openUrl } from "@tauri-apps/plugin-opener";
import {
  CheckCircle2,
  DownloadCloud,
  Film,
  Mic,
  Sparkles,
  Wand2,
  Waves,
} from "lucide-react";
import { fmtSize } from "../format";
import type { AiStatus, Settings, WhisperModel } from "../types";
import { Button, Modal, ProgressBar } from "../ui";

export default function Onboarding({
  open,
  settings,
  models,
  ai,
  modelProgress,
  onFinish,
  onUpdate,
  onDownloadModel,
  onAiPrepare,
  onAiDownload,
}: {
  open: boolean;
  settings: Settings;
  models: WhisperModel[];
  ai: AiStatus;
  modelProgress: Record<string, number>;
  onFinish: () => void;
  onUpdate: (patch: Partial<Settings>) => void;
  onDownloadModel: (id: string) => void;
  onAiPrepare: () => void;
  onAiDownload: (model: string) => void;
}) {
  const [step, setStep] = useState(0);
  const recommended = useMemo(
    () => models.find((m) => m.id === "large-v3-turbo-q5") ?? models[0],
    [models],
  );
  const selected = models.find((m) => m.id === settings.modelID) ?? recommended;
  const progress = selected ? modelProgress[selected.id] : undefined;

  function finish() {
    onUpdate({ onboarded: true });
    onFinish();
  }

  return (
    <Modal
      open={open}
      title={undefined}
      onClose={undefined}
      footer={
        <div className="row-between" style={{ width: "100%" }}>
          <div className="steps-dots">
            {[0, 1, 2].map((i) => <span key={i} className={i === step ? "active" : ""} />)}
          </div>
          <div className="row" style={{ gap: 8 }}>
            {step > 0 && <Button variant="ghost" onClick={() => setStep(step - 1)}>Назад</Button>}
            <Button variant="primary" onClick={() => (step === 2 ? finish() : setStep(step + 1))}>
              {step === 2 ? "Начать" : "Дальше"}
            </Button>
          </div>
        </div>
      }
    >
      {step === 0 && (
        <div className="onboarding-hero" style={{ padding: "12px 8px" }}>
          <div className="brand-icon" style={{ width: 76, height: 76, borderRadius: 22 }}>
            <Waves size={38} />
          </div>
          <div style={{ fontSize: 25, fontWeight: 700, letterSpacing: "-0.5px" }}>Добро пожаловать в Murmur</div>
          <div className="muted">Бесплатно, открытый код, всё работает на вашем компьютере</div>
          <div className="stack" style={{ width: "100%", maxWidth: 440, marginTop: 12, gap: 15 }}>
            <div className="onboarding-feature">
              <div className="tile"><Wand2 size={18} /></div>
              <div><div style={{ fontWeight: 700 }}>Расшифровка аудио и видео</div><div className="small muted">Быстрее реального времени, 100 языков, спикеры</div></div>
            </div>
            <div className="onboarding-feature">
              <div className="tile"><Mic size={18} /></div>
              <div><div style={{ fontWeight: 700 }}>Запись созвонов</div><div className="small muted">Zoom, Telegram, Meet — ваш голос и собеседники отдельно</div></div>
            </div>
            <div className="onboarding-feature">
              <div className="tile"><Sparkles size={18} /></div>
              <div><div style={{ fontWeight: 700 }}>Локальный ИИ</div><div className="small muted">Сводки, главы, задачи, чат с записью, перевод</div></div>
            </div>
            <div className="onboarding-feature">
              <div className="tile"><Film size={18} /></div>
              <div><div style={{ fontWeight: 700 }}>Клипы для Shorts и Reels</div><div className="small muted">Лучшие моменты, субтитры и вертикальный формат</div></div>
            </div>
          </div>
        </div>
      )}

      {step === 1 && (
        <div className="onboarding-hero">
          <Waves size={42} style={{ color: "var(--accent)" }} />
          <div style={{ fontSize: 21, fontWeight: 700 }}>Модель распознавания речи</div>
          <div className="muted" style={{ maxWidth: 460 }}>
            Скачивается один раз и работает без интернета. Мы подобрали лучшую для вашего компьютера.
          </div>
          {selected && (
            <div className="card" style={{ width: "100%", maxWidth: 470, textAlign: "left" }}>
              <div className="row-between">
                <div>
                  <div style={{ fontWeight: 700 }}>{selected.name}</div>
                  <div className="small muted" style={{ marginTop: 3 }}>{fmtSize(selected.sizeMb)} · {selected.note}</div>
                </div>
                {selected.installed ? (
                  <span className="row" style={{ color: "var(--green)", gap: 6 }}><CheckCircle2 size={17} /> Готово</span>
                ) : progress !== undefined ? (
                  <div style={{ width: 120 }}><ProgressBar value={progress} /></div>
                ) : (
                  <Button variant="primary" onClick={() => onDownloadModel(selected.id)}>Скачать</Button>
                )}
              </div>
            </div>
          )}
          <select
            className="select"
            style={{ maxWidth: 340 }}
            value={settings.modelID}
            onChange={(e) => onUpdate({ modelID: e.target.value })}
          >
            {models.map((m) => <option key={m.id} value={m.id}>{m.name} · {fmtSize(m.sizeMb)}</option>)}
          </select>
        </div>
      )}

      {step === 2 && (
        <div className="onboarding-hero">
          <Sparkles size={42} style={{ color: "var(--accent)" }} />
          <div style={{ fontSize: 21, fontWeight: 700 }}>Локальный ИИ</div>
          <div className="muted" style={{ maxWidth: 470 }}>
            Сводки, главы, задачи, чат, перевод и подбор клипов. Работает на вашем компьютере, тексты никуда не отправляются. Можно включить позже в настройках.
          </div>
          {ai.state === "ready" ? (
            <div className="row" style={{ color: "var(--green)", fontWeight: 700 }}><CheckCircle2 size={20} /> ИИ готов к работе</div>
          ) : ai.state === "notInstalled" ? (
            <div className="card" style={{ width: "100%", maxWidth: 480, textAlign: "left" }}>
              <div style={{ fontWeight: 700 }}>Нужен бесплатный движок Ollama</div>
              <div className="small muted" style={{ marginTop: 3 }}>
                Всё работает локально, без интернета и подписок. Установите Ollama и нажмите «Проверить».
              </div>
              <div className="row" style={{ marginTop: 10 }}>
                <Button size="sm" onClick={() => openUrl("https://ollama.com/download/windows")}>Скачать Ollama</Button>
                <Button size="sm" onClick={onAiPrepare}>Проверить</Button>
              </div>
            </div>
          ) : ai.state === "needsModel" ? (
            <div className="card" style={{ width: "100%", maxWidth: 480, textAlign: "left" }}>
              <div style={{ fontWeight: 700 }}>Скачайте ИИ-модель</div>
              <div className="small muted" style={{ marginTop: 3 }}>Qwen3 8B · 5,2 ГБ. Скачивается один раз — дальше всё работает офлайн.</div>
              <Button size="sm" variant="primary" style={{ marginTop: 10 }} onClick={() => onAiDownload("qwen3:8b")}>
                <DownloadCloud size={15} /> Скачать
              </Button>
            </div>
          ) : ai.state === "downloading" ? (
            <div style={{ width: 320 }}>
              <div className="small muted" style={{ marginBottom: 6 }}>Скачиваю модель… {Math.round((ai.progress ?? 0) * 100)}%</div>
              <ProgressBar value={ai.progress ?? 0} />
            </div>
          ) : ai.state === "failed" ? (
            <div className="banner warn" style={{ maxWidth: 480 }}>
              <div className="small">{ai.error ?? "ИИ недоступен"}</div>
              <Button size="sm" onClick={onAiPrepare}>Повторить</Button>
            </div>
          ) : (
            <div className="row muted"><div className="mini-ring" /> Проверяю локальный ИИ…</div>
          )}
        </div>
      )}
    </Modal>
  );
}
