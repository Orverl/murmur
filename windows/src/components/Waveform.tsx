import { useEffect, useRef } from "react";
import type React from "react";

export default function Waveform({
  peaks,
  duration,
  current,
  chapters,
  ads,
  onSeek,
}: {
  peaks: number[];
  duration: number;
  current: number;
  chapters: { start: number; title: string }[];
  ads: { start: number; end: number }[];
  onSeek: (time: number) => void;
}) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const wrapRef = useRef<HTMLDivElement | null>(null);
  const dragging = useRef(false);

  useEffect(() => {
    const canvas = canvasRef.current;
    const wrap = wrapRef.current;
    if (!canvas || !wrap) return;
    const draw = () => {
      const dpr = window.devicePixelRatio || 1;
      const width = wrap.clientWidth;
      const height = wrap.clientHeight;
      canvas.width = Math.max(1, Math.floor(width * dpr));
      canvas.height = Math.max(1, Math.floor(height * dpr));
      canvas.style.width = `${width}px`;
      canvas.style.height = `${height}px`;
      const ctx = canvas.getContext("2d");
      if (!ctx) return;
      ctx.scale(dpr, dpr);
      ctx.clearRect(0, 0, width, height);
      const style = getComputedStyle(document.documentElement);
      const accent = style.getPropertyValue("--accent").trim() || "#665ef5";
      const muted = style.getPropertyValue("--muted").trim() || "#8b93a6";

      for (const ad of ads) {
        if (!duration) continue;
        const x = (ad.start / duration) * width;
        const w = ((ad.end - ad.start) / duration) * width;
        ctx.fillStyle = "rgba(128,128,128,0.12)";
        ctx.fillRect(x, 0, Math.max(1, w), height);
      }

      const count = Math.max(1, Math.floor(width / 3));
      const progress = duration > 0 ? Math.min(1, Math.max(0, current / duration)) : 0;
      for (let i = 0; i < count; i++) {
        const bin = Math.min(peaks.length - 1, Math.floor((i / count) * peaks.length));
        const amp = Math.max(0.06, peaks[bin] ?? 0);
        const barHeight = Math.max(2, amp * (height - 8));
        const x = i * 3;
        const y = (height - barHeight) / 2;
        ctx.fillStyle = i / count <= progress ? accent : `${muted}55`;
        ctx.beginPath();
        ctx.roundRect(x, y, 2, barHeight, 1);
        ctx.fill();
      }

      for (const chapter of chapters) {
        if (!duration) continue;
        const x = (chapter.start / duration) * width;
        ctx.fillStyle = "rgba(128,128,128,0.4)";
        ctx.fillRect(x, 0, 1, height);
      }

      const px = progress * width;
      ctx.fillStyle = style.getPropertyValue("--text").trim() || "#fff";
      ctx.fillRect(Math.max(0, px - 1), 0, 2, height);
    };
    draw();
    const observer = new ResizeObserver(draw);
    observer.observe(wrap);
    return () => observer.disconnect();
  }, [peaks, duration, current, chapters, ads]);

  function timeAt(event: React.PointerEvent<HTMLCanvasElement>) {
    const rect = event.currentTarget.getBoundingClientRect();
    const fraction = Math.min(1, Math.max(0, (event.clientX - rect.left) / rect.width));
    return fraction * duration;
  }

  return (
    <div className="wave-wrap" ref={wrapRef}>
      <canvas
        ref={canvasRef}
        onPointerDown={(event) => {
          dragging.current = true;
          event.currentTarget.setPointerCapture(event.pointerId);
          onSeek(timeAt(event));
        }}
        onPointerMove={(event) => {
          if (dragging.current) onSeek(timeAt(event));
        }}
        onPointerUp={(event) => {
          dragging.current = false;
          onSeek(timeAt(event));
          event.currentTarget.releasePointerCapture(event.pointerId);
        }}
        onPointerCancel={() => (dragging.current = false)}
      />
    </div>
  );
}
