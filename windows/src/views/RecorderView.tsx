import { useEffect, useRef, useState } from "react";
import { Circle, Info, Lock, Mic, Square, Users, Volume2 } from "lucide-react";
import { api } from "../api";
import { fmtTime } from "../format";
import type { RecorderState } from "../types";
import { Button, Card } from "../ui";

export default function RecorderView({
  recorder,
  onStart,
  onStop,
  onOpenSettings,
}: {
  recorder: RecorderState;
  onStart: (mic: boolean, system: boolean) => void;
  onStop: () => void;
  onOpenSettings: () => void;
}) {
  const [mic, setMic] = useState(true);
  const [system, setSystem] = useState(true);
  const [live, setLive] = useState<RecorderState>(recorder);
  const timer = useRef<number | null>(null);

  useEffect(() => setLive(recorder), [recorder]);

  useEffect(() => {
    if (live.state !== "recording") {
      if (timer.current) window.clearInterval(timer.current);
      timer.current = null;
      return;
    }
    timer.current = window.setInterval(async () => {
      try {
        const next = await api.recorderLevels();
        setLive(next);
      } catch {
        /* ignore */
      }
    }, 150);
    return () => {
      if (timer.current) window.clearInterval(timer.current);
      timer.current = null;
    };
  }, [live.state]);

  const recording = live.state === "recording";
  const finishing = live.state === "finishing";

  return (
    <div className="page-scroll">
      <div className="page record-page">
        <div>
          <h1 className="page-title">Запись созвона</h1>
          <div className="page-sub" style={{ maxWidth: 560 }}>
            Zoom, Telegram, WhatsApp, Meet, Discord — что угодно. После звонка сразу будет текст, спикеры и сводка.
          </div>
        </div>

        <button
          className={`big-record ${recording ? "recording" : ""}`}
          disabled={finishing || (!mic && !system)}
          onClick={() => (recording ? onStop() : onStart(mic, system))}
          title={recording ? "Остановить запись" : "Начать запись"}
        >
          {finishing ? (
            <div className="mini-ring" style={{ width: 34, height: 34, borderWidth: 3 }} />
          ) : recording ? (
            <div className="rec-square" />
          ) : (
            <Circle size={44} strokeWidth={2.4} />
          )}
        </button>

        <div>
          {recording ? (
            <div className="rec-time">{fmtTime(live.elapsed, live.elapsed >= 3600)}</div>
          ) : finishing ? (
            <div className="muted">Сохраняю и отправляю на расшифровку…</div>
          ) : (
            <div className="muted small">Нажмите, чтобы начать запись</div>
          )}
        </div>

        {(recording || finishing) && (
          <div className="meters">
            <div>
              <div className="meter-label"><Mic size={14} /> Вы</div>
              <div className="meter"><div style={{ width: `${Math.min(100, live.micLevel * 100)}%` }} /></div>
            </div>
            <div>
              <div className="meter-label"><Volume2 size={14} /> Собеседники</div>
              <div className="meter"><div style={{ width: `${Math.min(100, live.systemLevel * 100)}%` }} /></div>
            </div>
          </div>
        )}

        {live.error && (
          <div className="banner warn" style={{ maxWidth: 560, textAlign: "left" }}>
            <Info size={18} style={{ flex: "none" }} />
            <div className="grow small">{live.error}</div>
            <Button size="sm" onClick={onOpenSettings}>Настройки</Button>
          </div>
        )}

        <Card className="rec-settings">
          <div className="form-row">
            <div className="row" style={{ gap: 10 }}>
              <Mic size={18} style={{ color: "var(--accent)" }} />
              <div>
                <div className="option-title">Мой микрофон</div>
                <div className="option-sub">Ваш голос отдельной дорожкой</div>
              </div>
            </div>
            <button
              className={`switch ${mic ? "on" : ""}`}
              disabled={recording || finishing}
              onClick={() => setMic((v) => !v)}
            >
              <span />
            </button>
          </div>
          <div className="form-row">
            <div className="row" style={{ gap: 10 }}>
              <Volume2 size={18} style={{ color: "var(--accent)" }} />
              <div>
                <div className="option-title">Звук собеседников</div>
                <div className="option-sub">Весь звук системы: Zoom, Telegram, браузер</div>
              </div>
            </div>
            <button
              className={`switch ${system ? "on" : ""}`}
              disabled={recording || finishing}
              onClick={() => setSystem((v) => !v)}
            >
              <span />
            </button>
          </div>
        </Card>

        <div className="rec-note">
          <div><Lock size={15} style={{ flex: "none", marginTop: 1 }} /> Работает даже с мессенджерами, которые запрещают запись экрана: Murmur записывает только звук, на уровне системы.</div>
          <div><Users size={15} style={{ flex: "none", marginTop: 1 }} /> Ваш голос и собеседники пишутся на разные дорожки — в расшифровке точно видно, где «Я».</div>
          <div><Square size={15} style={{ flex: "none", marginTop: 1 }} /> Предупредите собеседников о записи — во многих странах это требование закона.</div>
        </div>
      </div>
    </div>
  );
}
