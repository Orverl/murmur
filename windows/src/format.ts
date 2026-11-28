export function fmtTime(seconds?: number, alwaysHours = false): string {
  if (seconds === undefined || seconds === null || !isFinite(seconds)) return "0:00";
  const s = Math.max(0, Math.floor(seconds));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = s % 60;
  if (h > 0 || alwaysHours) return `${h}:${String(m).padStart(2, "0")}:${String(sec).padStart(2, "0")}`;
  return `${m}:${String(sec).padStart(2, "0")}`;
}

export function fmtDuration(seconds?: number): string {
  if (seconds === undefined || seconds === null || !isFinite(seconds)) return "—";
  const s = Math.round(seconds);
  if (s >= 3600) return `${Math.floor(s / 3600)} ч ${Math.floor((s % 3600) / 60)} мин`;
  if (s >= 60) return `${Math.floor(s / 60)} мин ${s % 60} с`;
  return `${s} с`;
}

export function fmtSize(mb: number): string {
  return mb >= 1000 ? `${(mb / 1024).toFixed(1)} ГБ` : `${mb} МБ`;
}

export function fmtDate(iso: string): string {
  const d = new Date(iso);
  if (isNaN(d.getTime())) return "";
  const now = new Date();
  const sameDay = d.toDateString() === now.toDateString();
  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (sameDay) return d.toLocaleTimeString("ru-RU", { hour: "2-digit", minute: "2-digit" });
  if (d.toDateString() === yesterday.toDateString()) return "Вчера";
  return d.toLocaleDateString("ru-RU", { day: "numeric", month: "short" });
}

export function dateGroup(iso: string): string {
  const d = new Date(iso);
  const now = new Date();
  const startToday = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const startYesterday = new Date(startToday);
  startYesterday.setDate(startToday.getDate() - 1);
  const week = new Date(startToday);
  week.setDate(startToday.getDate() - 7);
  if (d >= startToday) return "Сегодня";
  if (d >= startYesterday) return "Вчера";
  if (d >= week) return "На этой неделе";
  return "Раньше";
}

export function statusText(t: {
  status: string;
  progress: number;
  analysisProgress?: number;
  duration?: number;
  createdAt: string;
  errorMessage?: string;
}): string {
  switch (t.status) {
    case "queued":
      return "В очереди";
    case "preparing":
      return "Подготовка звука…";
    case "transcribing":
      return `Расшифровка · ${Math.round(t.progress * 100)}%`;
    case "diarizing":
      return "Спикеры…";
    case "failed":
      return "Ошибка";
    case "cancelled":
      return "Отменено";
    case "done":
      if (t.analysisProgress !== undefined && t.analysisProgress !== null) return "ИИ разбирает…";
      return `${fmtDate(t.createdAt)}${t.duration ? ` · ${fmtTime(t.duration)}` : ""}`;
    default:
      return t.status;
  }
}

export function speakerColor(index: number): string {
  const palette = ["#8c6bff", "#26a9f2", "#fa8c33", "#33c78c", "#f25999", "#d9b826", "#597dff", "#e64d4d"];
  return palette[index % palette.length];
}

export function kindIcon(kind: string): string {
  return kind === "call" ? "phone" : kind === "video" ? "film" : "waveform";
}

export function isActive(status: string): boolean {
  return ["queued", "preparing", "transcribing", "diarizing"].includes(status);
}

export function clamp(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, value));
}

export function activeSegmentIndex(segments: { start: number; end: number }[], time: number): number {
  let lo = 0;
  let hi = segments.length - 1;
  let found = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (segments[mid].start <= time + 0.05) {
      found = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return found;
}

export function hasSpeakers(transcript: { segments: { speaker?: number }[] }): boolean {
  return speakerList(transcript).length > 1;
}

export function speakerList(transcript: { segments: { speaker?: number }[] }): number[] {
  return Array.from(new Set(transcript.segments.map((s) => s.speaker).filter((s): s is number => s !== undefined))).sort((a, b) => a - b);
}
