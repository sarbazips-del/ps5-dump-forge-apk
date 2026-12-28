import { useEffect, useState } from "react";

import logoUrl from "./assets/logo.png";
import { androidRequestAllFiles, androidStorageInfo, isAndroid } from "./android";
import { useMessages } from "./i18n";
import { useLayoutRtl } from "./MobileNav";

const DISMISS_KEY = "forge.android.allFilesDismissed";

export function AndroidPermissionModal(props: {
  forceOpen?: boolean;
  onClose?: () => void;
}) {
  const c = useMessages().permModal;
  const rtl = useLayoutRtl();
  const onAndroid = isAndroid();
  const [open, setOpen] = useState(false);
  const [granted, setGranted] = useState(false);
  const [waiting, setWaiting] = useState(false);

  const check = async (autoOpen: boolean) => {
    if (!onAndroid) return;
    const info = await androidStorageInfo();
    if (!info) return;
    const ok = info.allFilesGranted === true;
    setGranted(ok);
    if (ok) {
      if (waiting) {
        setWaiting(false);
        setOpen(true);
      } else if (!props.forceOpen) {
        setOpen(false);
      }
      return;
    }
    if (props.forceOpen) {
      setOpen(true);
    } else if (autoOpen && sessionStorage.getItem(DISMISS_KEY) !== "1") {
      setOpen(true);
    }
  };

  useEffect(() => {
    if (!onAndroid) return;
    void check(true);
    const onVisible = () => {
      if (document.visibilityState === "visible") void check(false);
    };
    const onFocus = () => void check(false);
    document.addEventListener("visibilitychange", onVisible);
    window.addEventListener("focus", onFocus);
    return () => {
      document.removeEventListener("visibilitychange", onVisible);
      window.removeEventListener("focus", onFocus);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [onAndroid, props.forceOpen]);

  useEffect(() => {
    if (props.forceOpen && onAndroid) setOpen(true);
  }, [props.forceOpen, onAndroid]);

  if (!onAndroid || !open) return null;

  const close = () => {
    sessionStorage.setItem(DISMISS_KEY, "1");
    setOpen(false);
    props.onClose?.();
  };

  const request = async () => {
    setWaiting(true);
    const res = await androidRequestAllFiles();
    if (res.granted) {
      setGranted(true);
      setWaiting(false);
    }
  };

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-label={c.title}
      dir={rtl ? "rtl" : "ltr"}
      style={{
        position: "fixed",
        inset: 0,
        zIndex: 9999,
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        padding: 18,
        background: "radial-gradient(circle at 50% 20%, rgba(30,64,175,0.28), rgba(8,10,18,0.88) 65%)",
        backdropFilter: "blur(12px)",
        WebkitBackdropFilter: "blur(12px)",
        animation: "forgePermFade 220ms ease-out",
      }}
    >
      <style>{`
        @keyframes forgePermFade { from { opacity: 0; } to { opacity: 1; } }
        @keyframes forgePermPop { from { opacity: 0; transform: translateY(16px) scale(0.96); } to { opacity: 1; transform: translateY(0) scale(1); } }
      `}</style>
      <div
        style={{
          width: "100%",
          maxWidth: 440,
          borderRadius: 24,
          background: "linear-gradient(180deg, rgba(24,30,52,0.96), rgba(14,17,29,0.98))",
          border: granted
            ? "1px solid rgba(34,197,94,0.45)"
            : "1px solid rgba(56,189,248,0.32)",
          boxShadow: granted
            ? "0 24px 60px rgba(0,0,0,0.6), 0 0 40px rgba(34,197,94,0.18)"
            : "0 24px 60px rgba(0,0,0,0.6), 0 0 40px rgba(56,189,248,0.16)",
          padding: "26px 22px 22px",
          color: "#f1f5f9",
          animation: "forgePermPop 260ms cubic-bezier(.22,1,.36,1)",
          maxHeight: "92vh",
          overflowY: "auto",
        }}
      >
        <div style={{ display: "flex", flexDirection: "column", alignItems: "center", textAlign: "center" }}>
          <div
            style={{
              width: 78,
              height: 78,
              borderRadius: 22,
              background: granted
                ? "radial-gradient(circle, rgba(34,197,94,0.28), rgba(23,27,48,0.95))"
                : "radial-gradient(circle, rgba(56,189,248,0.26), rgba(23,27,48,0.95))",
              border: granted
                ? "1px solid rgba(34,197,94,0.5)"
                : "1px solid rgba(56,189,248,0.4)",
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              marginBottom: 14,
              boxShadow: "0 10px 28px rgba(0,0,0,0.4)",
            }}
          >
            {granted ? (
              <svg width="38" height="38" viewBox="0 0 24 24" fill="none" stroke="#4ade80" strokeWidth="2.4" strokeLinecap="round" strokeLinejoin="round">
                <path d="M20 6 9 17l-5-5" />
              </svg>
            ) : (
              <img src={logoUrl} alt="PS5 Dump Forge" style={{ width: 58, height: 58, borderRadius: 14 }} />
            )}
          </div>

          <span
            style={{
              fontSize: 11,
              fontWeight: 700,
              letterSpacing: rtl ? 0 : "0.06em",
              textTransform: rtl ? "none" : "uppercase",
              color: granted ? "#4ade80" : "#38bdf8",
              background: granted ? "rgba(34,197,94,0.14)" : "rgba(56,189,248,0.14)",
              border: granted ? "1px solid rgba(34,197,94,0.3)" : "1px solid rgba(56,189,248,0.28)",
              padding: "4px 12px",
              borderRadius: 999,
              marginBottom: 10,
            }}
          >
            {granted ? "✓" : c.badge}
          </span>

          <h2 style={{ margin: "0 0 8px", fontSize: 20, fontWeight: 700, lineHeight: 1.3 }}>
            {granted ? c.grantedTitle : c.title}
          </h2>
          <p style={{ margin: "0 0 18px", fontSize: 13.5, lineHeight: 1.6, color: "#a5b4cf" }}>
            {granted ? c.grantedSub : c.subtitle}
          </p>
        </div>

        {!granted && (
          <div style={{ display: "flex", flexDirection: "column", gap: 10, marginBottom: 18 }}>
            {[
              {
                color: "#38bdf8",
                bg: "rgba(56,189,248,0.14)",
                title: c.f1Title,
                desc: c.f1Desc,
                icon: (
                  <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="#38bdf8" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
                    <path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z" />
                  </svg>
                ),
              },
              {
                color: "#f59e0b",
                bg: "rgba(245,158,11,0.14)",
                title: c.f2Title,
                desc: c.f2Desc,
                icon: (
                  <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="#f59e0b" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
                    <path d="M13 2 3 14h9l-1 8 10-12h-9l1-8z" />
                  </svg>
                ),
              },
              {
                color: "#818cf8",
                bg: "rgba(129,140,248,0.14)",
                title: c.f3Title,
                desc: c.f3Desc,
                icon: (
                  <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="#818cf8" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
                    <path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z" />
                    <path d="m9 12 2 2 4-4" />
                  </svg>
                ),
              },
            ].map((item) => (
              <div
                key={item.title}
                style={{
                  display: "flex",
                  gap: 12,
                  alignItems: "flex-start",
                  padding: "11px 13px",
                  borderRadius: 14,
                  background: "rgba(255,255,255,0.04)",
                  border: "1px solid rgba(255,255,255,0.07)",
                }}
              >
                <div
                  style={{
                    flexShrink: 0,
                    width: 38,
                    height: 38,
                    borderRadius: 11,
                    background: item.bg,
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "center",
                  }}
                >
                  {item.icon}
                </div>
                <div style={{ minWidth: 0 }}>
                  <div style={{ fontSize: 13.5, fontWeight: 600, color: "#f8fafc", marginBottom: 2 }}>
                    {item.title}
                  </div>
                  <div style={{ fontSize: 12, lineHeight: 1.5, color: "#94a3b8" }}>{item.desc}</div>
                </div>
              </div>
            ))}
          </div>
        )}

        {!granted && (
          <p style={{ margin: "0 0 14px", fontSize: 11.5, lineHeight: 1.5, color: "#7f92b4", textAlign: "center" }}>
            {c.hint}
          </p>
        )}

        <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
          {granted ? (
            <button
              type="button"
              onClick={close}
              style={{
                width: "100%",
                padding: "13px 16px",
                borderRadius: 14,
                border: "none",
                background: "linear-gradient(135deg, #22c55e, #16a34a)",
                color: "#fff",
                fontWeight: 700,
                fontSize: 15,
                cursor: "pointer",
                boxShadow: "0 8px 22px rgba(34,197,94,0.32)",
              }}
            >
              {c.done}
            </button>
          ) : (
            <>
              <button
                type="button"
                onClick={() => void request()}
                style={{
                  width: "100%",
                  padding: "13px 16px",
                  borderRadius: 14,
                  border: "none",
                  background: "linear-gradient(135deg, #0ea5e9, #2563eb)",
                  color: "#fff",
                  fontWeight: 700,
                  fontSize: 15,
                  cursor: "pointer",
                  boxShadow: "0 10px 24px rgba(37,99,235,0.38)",
                }}
              >
                {c.grant}
              </button>
              <button
                type="button"
                onClick={close}
                style={{
                  width: "100%",
                  padding: "10px 16px",
                  borderRadius: 12,
                  border: "1px solid rgba(255,255,255,0.1)",
                  background: "transparent",
                  color: "#94a3b8",
                  fontWeight: 500,
                  fontSize: 13.5,
                  cursor: "pointer",
                }}
              >
                {c.later}
              </button>
            </>
          )}
        </div>
      </div>
    </div>
  );
}
