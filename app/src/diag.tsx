// Cross-layer frontend error & diagnostic logger.
// Uses `transport.call` (never imports @tauri-apps directly) so `build:http` stays Tauri-free.

import { Component, type ErrorInfo, type ReactNode } from "react";
import { transport } from "forge-transport";
import { getChoice } from "./i18n";

export interface DiagLogsBundle {
  internalLogDir: string;
  externalLogDir: string;
  deviceSummary: string;
  crashLatest: string;
  previousExit: string;
  eventsTail: string;
  report: string;
}

type LogLevel = "INFO" | "WARN" | "ERROR" | "FATAL";

interface PendingEntry {
  section: string;
  level: LogLevel;
  message: string;
  detail: string;
}

let installed = false;
let flushing = false;
const pending: PendingEntry[] = [];

async function flushQueue(): Promise<void> {
  if (flushing || transport.web || pending.length === 0) return;
  flushing = true;
  try {
    while (pending.length > 0) {
      const entry = pending.shift()!;
      await transport.call("diag_write_event", {
        section: entry.section,
        level: entry.level,
        message: entry.message,
        detail: entry.detail,
      });
    }
  } catch {
    // Re-attempt silently on next event; never throw from the logger.
  } finally {
    flushing = false;
  }
}

export function diagLog(
  section: string,
  level: LogLevel,
  message: string,
  detail = "",
): void {
  if (transport.web) return;
  pending.push({
    section: section.slice(0, 48),
    level,
    message: message.slice(0, 500),
    detail: detail.slice(0, 8000),
  });
  if (pending.length > 100) pending.shift();
  void flushQueue();
}

export async function diagReadLogs(): Promise<DiagLogsBundle | null> {
  if (transport.web) return null;
  try {
    return await transport.call<DiagLogsBundle | null>("diag_read_logs");
  } catch {
    return null;
  }
}

export async function diagClearLogs(): Promise<void> {
  if (transport.web) return;
  await transport.call("diag_clear_logs");
}

export async function diagShareLogs(): Promise<void> {
  if (transport.web) return;
  await transport.call("diag_share_logs");
}

function formatError(err: unknown): { message: string; detail: string } {
  if (err instanceof Error) {
    return {
      message: `${err.name}: ${err.message}`,
      detail: err.stack ?? "",
    };
  }
  if (typeof err === "string") {
    return { message: err, detail: "" };
  }
  try {
    return { message: String(err), detail: JSON.stringify(err, null, 2) };
  } catch {
    return { message: "Unknown error", detail: "" };
  }
}

export function installFrontendDiagnostics(): void {
  if (installed || typeof window === "undefined") return;
  installed = true;

  diagLog("ui", "INFO", "WebView frontend initialized", `ua=${navigator.userAgent} url=${location.href}`);

  window.addEventListener("error", (ev) => {
    const info = ev.error
      ? formatError(ev.error)
      : { message: ev.message || "Window error", detail: "" };
    const loc = ev.filename ? `${ev.filename}:${ev.lineno}:${ev.colno}` : "";
    diagLog("window", "ERROR", info.message, [loc, info.detail].filter(Boolean).join("\n"));
  });

  window.addEventListener("unhandledrejection", (ev) => {
    const info = formatError(ev.reason);
    diagLog("promise", "ERROR", `Unhandled rejection: ${info.message}`, info.detail);
  });

  const origConsoleError = console.error.bind(console);
  console.error = (...args: unknown[]) => {
    try {
      const text = args
        .map((a) => (a instanceof Error ? `${a.name}: ${a.message}\n${a.stack ?? ""}` : String(a)))
        .join(" ");
      diagLog("console", "ERROR", text.slice(0, 400), text.length > 400 ? text : "");
    } catch {
      // ignore logger failure
    }
    origConsoleError(...args);
  };
}

interface BoundaryState {
  error: Error | null;
  info: ErrorInfo | null;
}

export class ForgeErrorBoundary extends Component<{ children: ReactNode }, BoundaryState> {
  state: BoundaryState = { error: null, info: null };

  static getDerivedStateFromError(error: Error): Partial<BoundaryState> {
    return { error };
  }

  componentDidCatch(error: Error, info: ErrorInfo): void {
    this.setState({ info });
    diagLog(
      "react",
      "FATAL",
      `${error.name}: ${error.message}`,
      `${error.stack ?? ""}\n\nComponent stack:${info.componentStack ?? ""}`,
    );
  }

  render(): ReactNode {
    const { error, info } = this.state;
    if (!error) return this.props.children;
    const report = [
      `PS5 Dump Forge UI Crash`,
      `${error.name}: ${error.message}`,
      error.stack ?? "",
      info?.componentStack ?? "",
    ]
      .filter(Boolean)
      .join("\n\n");
    const dt = diagText();
    const isRtl = getChoice() === "fa" || getChoice() === "ar";
    return (
      <div
        dir={isRtl ? "rtl" : "ltr"}
        style={{
          minHeight: "100vh",
          background: "#0a0f1a",
          color: "#e5e9f5",
          padding: 20,
          fontFamily: "system-ui, sans-serif",
        }}
      >
        <h2 style={{ color: "#ff6b6b", marginTop: 0 }}>{dt.crashTitle}</h2>
        <p style={{ color: "#9aa3b8", fontSize: 13 }}>
          {dt.crashHint}
        </p>
        <div style={{ display: "flex", flexWrap: "wrap", gap: 8, marginBottom: 12 }}>
          <button
            type="button"
            onClick={() => void navigator.clipboard?.writeText(report)}
          >
            {dt.copy}
          </button>
          <button type="button" onClick={() => void diagShareLogs()}>
            {dt.share}
          </button>
          <button type="button" onClick={() => location.reload()}>
            {dt.reload}
          </button>
        </div>
        <pre
          dir="ltr"
          style={{
            background: "#161a26",
            padding: 12,
            borderRadius: 12,
            border: "1px solid rgba(255,255,255,0.08)",
            overflow: "auto",
            fontSize: 11,
            whiteSpace: "pre-wrap",
            wordBreak: "break-word",
            textAlign: "left",
          }}
        >
          {report}
        </pre>
      </div>
    );
  }
}

export interface DiagText {
  title: string;
  hint: string;
  view: string;
  hide: string;
  refresh: string;
  copy: string;
  share: string;
  clear: string;
  copied: string;
  empty: string;
  pathLabel: string;
  crashTitle: string;
  crashHint: string;
  reload: string;
}

const EN_DIAG: DiagText = {
  title: "Diagnostics & crash logs",
  hint: "All startup stages, Java/Kotlin exceptions, Android exit signals, Rust panics, and UI errors are saved automatically for debugging.",
  view: "Show logs",
  hide: "Hide logs",
  refresh: "Refresh",
  copy: "Copy",
  share: "Share",
  clear: "Clear",
  copied: "Copied",
  empty: "No errors recorded yet.",
  pathLabel: "Log folder",
  crashTitle: "PS5 Dump Forge — UI Error",
  crashHint: "The error was saved automatically to the diagnostic log.",
  reload: "Reload",
};

const FA_DIAG: DiagText = {
  title: "گزارش خطا و عیب‌یابی",
  hint: "تمام مراحل اجرا، خطاهای جاوا/کاتلین، سیگنال‌های بسته‌شدن اندروید، پنیک‌های Rust و خطاهای رابط کاربری به‌صورت خودکار ذخیره می‌شوند.",
  view: "نمایش گزارش",
  hide: "مخفی کردن",
  refresh: "به‌روزرسانی",
  copy: "کپی",
  share: "اشتراک‌گذاری",
  clear: "پاک کردن",
  copied: "کپی شد",
  empty: "هنوز خطایی ثبت نشده است.",
  pathLabel: "پوشهٔ گزارش‌ها",
  crashTitle: "خطای رابط کاربری در PS5 Dump Forge",
  crashHint: "این خطا به‌صورت خودکار در گزارش عیب‌یابی ذخیره شد.",
  reload: "بارگذاری مجدد",
};

const AR_DIAG: DiagText = {
  title: "التشخيص وسجلات الأعطال",
  hint: "تُحفظ تلقائيًا جميع مراحل التشغيل وأخطاء Java/Kotlin وإشارات إغلاق أندرويد وأخطاء Rust والواجهة.",
  view: "عرض السجلات",
  hide: "إخفاء",
  refresh: "تحديث",
  copy: "نسخ",
  share: "مشاركة",
  clear: "مسح",
  copied: "تم النسخ",
  empty: "لم يتم تسجيل أخطاء بعد.",
  pathLabel: "مجلد السجلات",
  crashTitle: "خطأ في واجهة PS5 Dump Forge",
  crashHint: "تم حفظ الخطأ تلقائيًا في سجل التشخيص.",
  reload: "إعادة التحميل",
};

export function diagText(): DiagText {
  const lang = getChoice();
  if (lang === "fa") return FA_DIAG;
  if (lang === "ar") return AR_DIAG;
  return EN_DIAG;
}
