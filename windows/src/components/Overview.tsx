import {
  AlertTriangle,
  ArrowRight,
  CheckCircle2,
  Clipboard,
  DownloadCloud,
  Film,
  ListOrdered,
  Megaphone,
  RefreshCw,
  Sparkles,
  Users,
  Wand2,
} from "lucide-react";
import { openUrl } from "@tauri-apps/plugin-opener";
import { api } from "../api";
import { fmtDuration, fmtTime, hasSpeakers, speakerColor } from "../format";
import type { AiStatus, Highlight, LiveStatus, Transcript } from "../types";
import { Button, Card, ProgressBar, SectionTitle } from "../ui";

export default function Overview({
  transcript,
  ai,
  live,
  onSeek,
  onOpenClips,
  onOpenSettings,
  onChanged,
  toast,
}: {
  transcript: Transcript;
  ai: AiStatus;
  live?: LiveStatus;
  onSeek: (time: number) => void;
  onOpenClips: (highlight: Highlight) => void;
  onOpenSettings: () => void;
  onChanged: () => void;
  toast: (message: string, kind?: "info" | "success" | "error" | "warn") => void;
}) {
  const status = live?.status ?? transcript.status;
  const progress = live?.progress ?? transcript.progress;
  const analysisProgress = live?.analysisProgress ?? transcript.analysisProgress;
  const analysis = transcript.analysis;

  if (["queued", "preparing", "transcribing", "diarizing"].includes(status)) {
    const steps = [
      { title: "Подготовка", done: status !== "queued" && status !== "preparing", current: status === "queued" || status === "preparing" },
      { title: "Расшифровка", done: status === "diarizing" || status === "done", current: status === "transcribing" },
      ...(transcript.options.diarize ? [{ title: "Спикеры", done: false, current: status === "diarizing" }] : []),
    ];
    return (
      <Card>
        <div className="pipeline-steps">
          {steps.map((step, index) => (
            <span key={step.title} className="row" style={{ gap: 7 }}>
              <div className={`pipeline-step ${step.current ? "current" : ""}`}>
                <div className={`pipeline-dot ${step.done ? "done" : step.current ? "current" : ""}`}>
                  {step.done ? <CheckCircle2 size={13} /> : index + 1}
                </div>
                <span style={{ color: step.done || step.current ? "var(--text)" : undefined, fontWeight: step.current ? 700 : 500 }}>{step.title}</span>
              </div>
              {index < steps.length - 1 && <div className="pipeline-line" />}
            </span>
          ))}
        </div>
        <div style={{ marginTop: 14 }}>
          <ProgressBar value={progress} />
          <div className="row-between" style={{ marginTop: 7 }}>
            <div className="small muted">
              {status === "queued" && "В очереди — начнётся после текущего файла"}
              {status === "preparing" && "Загружаю модель и звук…"}
              {status === "transcribing" && `Расшифровка · ${Math.round(progress * 100)}%`}
              {status === "diarizing" && `Определяю, кто и когда говорит · ${Math.round(progress * 100)}%`}
            </div>
            <Button size="sm" variant="ghost" onClick={() => api.cancelTranscript(transcript.id).then(onChanged)}>Отменить</Button>
          </div>
        </div>
      </Card>
    );
  }

  if (analysisProgress !== undefined && analysisProgress !== null && analysisProgress >= 0) {
    return (
      <Card className="cta-card">
        <div className="ring" style={{ width: 26, height: 26, borderWidth: 3 }} />
        <div className="grow">
          <div style={{ fontWeight: 700 }}>ИИ разбирает запись · {Math.round(analysisProgress * 100)}%</div>
          <div className="small muted">Сводка, главы, задачи, реклама и лучшие моменты для клипов</div>
          <ProgressBar value={analysisProgress} />
        </div>
        <Button size="sm" onClick={() => api.cancelAnalysis(transcript.id).then(onChanged)}>Остановить</Button>
      </Card>
    );
  }

  if (analysis) {
    const ads = analysis.ads;
    const adSeconds = ads.reduce((sum, ad) => sum + (ad.end - ad.start), 0);
    return (
      <>
        <Card>
          <div className="row-between">
            <SectionTitle icon={<Sparkles size={13} />}>Кратко</SectionTitle>
            <div className="row" style={{ gap: 2 }}>
              <button className="icon-btn" title="Скопировать сводку" onClick={() => navigator.clipboard.writeText(analysis.summary).then(() => toast("Сводка скопирована", "success"))}>
                <Clipboard size={14} />
              </button>
              <button className="icon-btn" title="Разобрать заново" disabled={ai.state !== "ready"} onClick={() => api.analyze(transcript.id).catch((e) => toast(String(e), "error"))}>
                <RefreshCw size={14} />
              </button>
            </div>
          </div>
          <div className="summary-text">{analysis.summary}</div>
        </Card>

        {(analysis.keyPoints.length > 0 || analysis.actionItems.length > 0) && (
          <div className="overview-grid">
            {analysis.keyPoints.length > 0 && (
              <Card>
                <SectionTitle icon={<Sparkles size={13} />}>Главное</SectionTitle>
                <div className="bullet-list">
                  {analysis.keyPoints.map((point, index) => (
                    <div key={index} className="bullet"><span className="dot" /><span>{point}</span></div>
                  ))}
                </div>
              </Card>
            )}
            {analysis.actionItems.length > 0 && (
              <Card>
                <SectionTitle icon={<CheckCircle2 size={13} />}>Задачи и договорённости</SectionTitle>
                <div className="bullet-list">
                  {analysis.actionItems.map((item, index) => (
                    <div key={index} className="bullet"><CheckCircle2 size={14} className="check" /><span>{item}</span></div>
                  ))}
                </div>
              </Card>
            )}
          </div>
        )}

        {analysis.chapters.length > 0 && (
          <Card>
            <div className="row-between">
              <SectionTitle icon={<ListOrdered size={13} />}>Главы</SectionTitle>
              <button
                className="btn btn-ghost btn-sm"
                onClick={() => {
                  const chapters = analysis.chapters.slice();
                  if (chapters.length && chapters[0].start > 1) chapters.unshift({ start: 0, title: "Начало" });
                  const text = chapters.map((c) => `${fmtTime(c.start, (transcript.duration ?? 0) >= 3600)} ${c.title}`).join("\n");
                  navigator.clipboard.writeText(text).then(() => toast("Таймкоды для YouTube скопированы", "success"));
                }}
              >
                <Clipboard size={13} /> Таймкоды для YouTube
              </button>
            </div>
            {analysis.chapters.map((chapter, index) => (
              <div key={index} className="chapter-row" onClick={() => onSeek(chapter.start)}>
                <span className="chapter-time">{fmtTime(chapter.start)}</span>
                <span className="grow">{chapter.title}</span>
                <ArrowRight size={14} className="muted" />
              </div>
            ))}
          </Card>
        )}

        {hasSpeakers(transcript) && <SpeakerShare transcript={transcript} />}

        {analysis.highlights.length > 0 && (
          <Card>
            <div className="row-between" style={{ marginBottom: 4 }}>
              <SectionTitle icon={<Film size={13} />}>Моменты для Shorts и Reels</SectionTitle>
              <Button size="sm" variant="ghost" onClick={() => onOpenClips(analysis.highlights[0])}>Открыть редактор</Button>
            </div>
            <div className="highlight-cards">
              {analysis.highlights.map((highlight) => (
                <button key={highlight.id} className="highlight-card" onClick={() => onOpenClips(highlight)}>
                  <div className="row-between">
                    <span className={`score ${highlight.score >= 8 ? "hot" : ""}`}>🔥 {highlight.score}</span>
                    <span className="small muted">{fmtTime(highlight.start)} · {Math.round(highlight.end - highlight.start)} с</span>
                  </div>
                  <div className="highlight-hook">{highlight.hook || highlight.title}</div>
                  <div className="highlight-title">{highlight.title}</div>
                </button>
              ))}
            </div>
          </Card>
        )}

        {ads.length > 0 && (
          <div className="ads-banner">
            <Megaphone size={18} className="muted" />
            <div className="grow">
              <div style={{ fontWeight: 600, fontSize: 13 }}>
                {transcript.adsCutStored
                  ? `Реклама вырезана из текста (${ads.length}, ${fmtDuration(adSeconds)})`
                  : `Похоже на рекламу: ${ads.length} ${ads.length === 1 ? "вставка" : "вставки"} · ${fmtDuration(adSeconds)}`}
              </div>
              <div className="small muted">
                {transcript.adsCutStored
                  ? "Аудио не изменено. Вернуть можно в любой момент."
                  : "Отмечена серым курсивом. Вырезать не рекомендуется: ИИ может ошибиться."}
              </div>
            </div>
            <Button size="sm" variant="ghost" onClick={() => api.setAdsCut(transcript.id, !transcript.adsCutStored).then(onChanged)}>
              {transcript.adsCutStored ? "Вернуть" : "Вырезать из текста"}
            </Button>
          </div>
        )}
      </>
    );
  }

  if (transcript.status === "done") {
    return (
      <>
        {ai.state === "ready" ? (
          <Card className="cta-card">
            <Sparkles size={24} style={{ color: "var(--accent)", flex: "none" }} />
            <div className="grow">
              <div style={{ fontWeight: 700 }}>Разобрать запись с ИИ</div>
              <div className="small muted" style={{ color: transcript.analysisError ? "var(--danger)" : undefined }}>
                {transcript.analysisError ?? "Сводка, главы, задачи, поиск рекламы и моменты для клипов — локально, без интернета"}
              </div>
            </div>
            <Button variant="primary" onClick={() => api.analyze(transcript.id).catch((e) => toast(String(e), "error"))}>Разобрать</Button>
          </Card>
        ) : (
          <AISetup ai={ai} onOpenSettings={onOpenSettings} toast={toast} />
        )}
        {hasSpeakers(transcript) && <SpeakerShare transcript={transcript} />}
      </>
    );
  }

  if (transcript.status === "failed" || transcript.status === "cancelled") {
    return (
      <Card className="cta-card">
        <AlertTriangle size={22} style={{ color: transcript.status === "failed" ? "var(--danger)" : "var(--muted)", flex: "none" }} />
        <div className="grow">
          <div style={{ fontWeight: 700 }}>{transcript.status === "failed" ? "Не получилось расшифровать" : "Расшифровка отменена"}</div>
          {transcript.errorMessage && <div className="small muted">{transcript.errorMessage}</div>}
        </div>
        <Button variant="primary" onClick={() => api.retryTranscript(transcript.id).then(onChanged).catch((e) => toast(String(e), "error"))}>Повторить</Button>
      </Card>
    );
  }

  return null;
}

function AISetup({
  ai,
  onOpenSettings,
  toast,
}: {
  ai: AiStatus;
  onOpenSettings: () => void;
  toast: (message: string, kind?: "info" | "success" | "error" | "warn") => void;
}) {
  if (ai.state === "checking") {
    return (
      <Card className="cta-card">
        <div className="mini-ring" />
        <div className="grow"><div style={{ fontWeight: 700 }}>Запускаю локальный ИИ…</div><div className="small muted">Это пара секунд</div></div>
      </Card>
    );
  }
  if (ai.state === "downloading") {
    return (
      <Card className="cta-card">
        <DownloadCloud size={22} style={{ color: "var(--accent)", flex: "none" }} />
        <div className="grow">
          <div style={{ fontWeight: 700 }}>Скачиваю модель…</div>
          <div className="small muted">Можно продолжать работать — это в фоне</div>
          <ProgressBar value={ai.progress ?? 0} />
        </div>
      </Card>
    );
  }
  if (ai.state === "needsModel") {
    return (
      <Card className="cta-card">
        <DownloadCloud size={24} style={{ color: "var(--accent)", flex: "none" }} />
        <div className="grow">
          <div style={{ fontWeight: 700 }}>Скачайте ИИ-модель</div>
          <div className="small muted">Qwen3 8B · 5,2 ГБ. Скачивается один раз — дальше всё работает офлайн.</div>
        </div>
        <Button variant="primary" onClick={() => api.aiDownloadModel(ai.model).catch((e) => toast(String(e), "error"))}>Скачать</Button>
        <Button variant="ghost" onClick={onOpenSettings}>Настройки</Button>
      </Card>
    );
  }
  if (ai.state === "notInstalled" || ai.state === "failed") {
    return (
      <Card className="cta-card">
        <Wand2 size={24} style={{ color: "var(--accent)", flex: "none" }} />
        <div className="grow">
          <div style={{ fontWeight: 700 }}>{ai.state === "failed" ? "ИИ недоступен" : "Включите локальный ИИ"}</div>
          <div className="small muted">{ai.error ?? "Нужен бесплатный движок Ollama. Всё работает на вашем компьютере."}</div>
        </div>
        <Button size="sm" onClick={() => openUrl("https://ollama.com/download/windows")}>Скачать Ollama</Button>
        <Button size="sm" onClick={() => api.aiPrepare().catch((e) => toast(String(e), "error"))}>Проверить</Button>
        <Button size="sm" variant="ghost" onClick={onOpenSettings}>Настройки</Button>
      </Card>
    );
  }
  return null;
}

function SpeakerShare({ transcript }: { transcript: Transcript }) {
  const totals: Record<number, number> = {};
  for (const segment of transcript.segments) {
    if (segment.speaker === undefined) continue;
    totals[segment.speaker] = (totals[segment.speaker] ?? 0) + (segment.end - segment.start);
  }
  const speakers = Object.keys(totals).map(Number).sort((a, b) => a - b);
  const sum = Math.max(1, speakers.reduce((acc, sp) => acc + totals[sp], 0));
  return (
    <Card>
      <SectionTitle icon={<Users size={13} />}>Кто сколько говорил</SectionTitle>
      <div className="speaker-share">
        {speakers.map((speaker) => (
          <span key={speaker} style={{ width: `${(totals[speaker] / sum) * 100}%`, background: speakerColor(speaker) }} />
        ))}
      </div>
      <div className="speaker-legend">
        {speakers.map((speaker) => (
          <div key={speaker} className="row" style={{ gap: 6 }}>
            <span className="speaker-dot" style={{ background: speakerColor(speaker) }} />
            <span className="small">{transcript.speakerNames?.[String(speaker)] || `Спикер ${speaker + 1}`}</span>
            <span className="small muted">{Math.round((totals[speaker] / sum) * 100)}% · {fmtDuration(totals[speaker])}</span>
          </div>
        ))}
      </div>
    </Card>
  );
}
