import { useEffect, useRef, useState } from "react";
import { listen } from "@tauri-apps/api/event";
import { ArrowUp, Sparkles, SquarePen, Square } from "lucide-react";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";
import { api } from "../api";
import type { ChatMessage, Transcript } from "../types";
import { IconButton } from "../ui";

interface Bubble {
  role: "user" | "assistant";
  text: string;
}

export default function ChatPanel({
  transcript,
  onSeek,
  toast,
}: {
  transcript: Transcript;
  onSeek: (time: number) => void;
  toast: (message: string, kind?: "info" | "success" | "error" | "warn") => void;
}) {
  const [messages, setMessages] = useState<Bubble[]>([]);
  const [input, setInput] = useState("");
  const [requestId, setRequestId] = useState<string | null>(null);
  const scrollRef = useRef<HTMLDivElement | null>(null);
  const activeRequest = useRef<string | null>(null);

  useEffect(() => {
    setMessages([]);
    setInput("");
    setRequestId(null);
    activeRequest.current = null;
  }, [transcript.id]);

  useEffect(() => {
    const unlisteners: (() => void)[] = [];
    (async () => {
      unlisteners.push(await listen<{ requestId: string; text: string }>("chat-delta", (event) => {
        if (event.payload.requestId !== activeRequest.current) return;
        setMessages((list) => {
          if (list.length === 0) return list;
          const copy = [...list];
          const last = copy[copy.length - 1];
          if (last.role === "assistant") copy[copy.length - 1] = { ...last, text: last.text + event.payload.text };
          return copy;
        });
      }));
      unlisteners.push(await listen<{ requestId: string }>("chat-done", (event) => {
        if (event.payload.requestId !== activeRequest.current) return;
        activeRequest.current = null;
        setRequestId(null);
      }));
      unlisteners.push(await listen<{ requestId: string; message: string }>("chat-error", (event) => {
        if (event.payload.requestId !== activeRequest.current) return;
        activeRequest.current = null;
        setRequestId(null);
        setMessages((list) => {
          const copy = [...list];
          const last = copy[copy.length - 1];
          if (last?.role === "assistant") copy[copy.length - 1] = { ...last, text: `⚠️ ${event.payload.message}` };
          return copy;
        });
        toast(event.payload.message, "error");
      }));
    })();
    return () => unlisteners.forEach((fn) => fn());
  }, [toast]);

  useEffect(() => {
    const node = scrollRef.current;
    if (node) node.scrollTop = node.scrollHeight;
  }, [messages]);

  async function send(text: string) {
    const question = text.trim();
    if (!question || requestId) return;
    const history: ChatMessage[] = [
      ...messages.filter((m) => m.text).map((m) => ({ role: m.role, content: m.text })),
      { role: "user", content: question },
    ];
    setMessages((list) => [...list, { role: "user", text: question }, { role: "assistant", text: "" }]);
    setInput("");
    const id = crypto.randomUUID();
    activeRequest.current = id;
    setRequestId(id);
    try {
      await api.chatSend(id, transcript.id, history);
    } catch (error) {
      activeRequest.current = null;
      setRequestId(null);
      setMessages((list) => {
        const copy = [...list];
        const last = copy[copy.length - 1];
        if (last?.role === "assistant") copy[copy.length - 1] = { ...last, text: `⚠️ ${String(error)}` };
        return copy;
      });
    }
  }

  async function stop() {
    if (!requestId) return;
    await api.chatCancel(requestId).catch(() => {});
    activeRequest.current = null;
    setRequestId(null);
  }

  const suggestions = ["О чём эта запись?", "Какие решения приняли?", "Самые спорные моменты", "Сделай пост для Telegram"];

  return (
    <div className="chat-panel">
      <div className="chat-head">
        <Sparkles size={16} style={{ color: "var(--accent)" }} />
        <span className="grow">Чат с записью</span>
        {messages.length > 0 && (
          <IconButton title="Новый чат" onClick={() => { setMessages([]); setInput(""); }}>
            <SquarePen size={15} />
          </IconButton>
        )}
      </div>
      <div className="chat-scroll" ref={scrollRef}>
        {messages.length === 0 && (
          <>
            <div className="small muted" style={{ lineHeight: 1.5 }}>
              Спросите что угодно по записи — ответ будет со ссылками на моменты.
            </div>
            {suggestions.map((suggestion) => (
              <button key={suggestion} className="chat-suggestion" onClick={() => send(suggestion)}>
                {suggestion}
              </button>
            ))}
          </>
        )}
        {messages.map((message, index) => (
          <div key={index} className={`chat-bubble ${message.role}`}>
            {message.role === "assistant" ? (
              message.text ? (
                <ReactMarkdown
                  remarkPlugins={[remarkGfm]}
                  components={{
                    a: ({ href, children }) => {
                      if (href?.startsWith("murmur-seek://")) {
                        const seconds = Number(href.replace("murmur-seek://", ""));
                        return (
                          <a
                            href={href}
                            onClick={(event) => {
                              event.preventDefault();
                              onSeek(seconds);
                            }}
                          >
                            {children}
                          </a>
                        );
                      }
                      return <a href={href} target="_blank" rel="noreferrer">{children}</a>;
                    },
                  }}
                >
                  {linkTimestamps(message.text)}
                </ReactMarkdown>
              ) : (
                <div className="mini-ring" />
              )
            ) : (
              message.text
            )}
          </div>
        ))}
      </div>
      <div className="chat-input-row">
        <textarea
          className="textarea"
          rows={1}
          value={input}
          placeholder="Спросите про запись…"
          onChange={(e) => setInput(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.shiftKey) {
              e.preventDefault();
              send(input);
            }
          }}
        />
        <IconButton
          title={requestId ? "Остановить" : "Отправить"}
          onClick={() => (requestId ? stop() : send(input))}
          active={!!requestId}
        >
          {requestId ? <Square size={17} /> : <ArrowUp size={17} />}
        </IconButton>
      </div>
    </div>
  );
}

function linkTimestamps(text: string): string {
  return text.replace(
    /\[?(\d{1,2}):(\d{2})(?::(\d{2}))?\]?/g,
    (_match, a: string, b: string, c?: string) => {
      const seconds = c ? Number(a) * 3600 + Number(b) * 60 + Number(c) : Number(a) * 60 + Number(b);
      const label = c ? `${a}:${b}:${c}` : `${a}:${b}`;
      return `[▶ ${label}](murmur-seek://${seconds})`;
    },
  );
}
