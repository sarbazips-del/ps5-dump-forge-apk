// Adaptive mobile navigation (<= 699px):
// - Frosted-glass top header with standard 3-line hamburger toggle + active page title
// - Fixed bottom navigation bar with EXACTLY 4 primary tabs (Build, Queue, Workbench, Settings)
// - RTL/LTR-aware slide-out drawer holding ALL tabs (including those 4) with real edge-swipe physics,
//   scrim dismiss, Escape close, Android Back button (history popstate) close, and independent scroll.

import { Fragment, useCallback, useEffect, useRef, useState, type ReactNode } from "react";

import { APP_NAME } from "./api";
import logo from "./assets/logo.png";
import { Icon, type IconName } from "./icons";
import { useMessages } from "./i18n";
import "./mobile-nav.css";

export interface MobileNavItem<T extends string = string> {
  id: T;
  icon: IconName;
  label: string;
  /** Optional rendered queue label/badge node for compact display. */
  badge?: ReactNode;
  /** Optional connect online/offline dot node. */
  connDot?: ReactNode;
  /** Group key inside the drawer. */
  group: "primary" | "more";
}

const MOBILE_QUERY = "(max-width: 699px)";
const EDGE_ZONE_PX = 28;
const AXIS_LOCK_PX = 8;
const OPEN_THRESHOLD = 0.36;
const FLICK_VELOCITY = 0.32; // px / ms

/** Auto-detects layout direction from CSS/DOM without hardcoding language codes. */
function readLayoutRtl(): boolean {
  if (typeof document === "undefined") return false;
  return window.getComputedStyle(document.documentElement).direction === "rtl";
}

export function useLayoutRtl(): boolean {
  const [rtl, setRtl] = useState<boolean>(readLayoutRtl);
  useEffect(() => {
    const sync = () => setRtl(readLayoutRtl());
    sync();
    const obs = new MutationObserver(sync);
    obs.observe(document.documentElement, { attributes: true, attributeFilter: ["dir", "lang"] });
    return () => obs.disconnect();
  }, []);
  return rtl;
}

function isInteractiveTarget(target: EventTarget | null): boolean {
  if (!(target instanceof Element)) return false;
  return !!target.closest('input, textarea, select, [contenteditable="true"], [role="dialog"], [role="alertdialog"]');
}

function hasOpenModal(): boolean {
  return !!document.querySelector('[role="dialog"]:not(#mobile-drawer), [role="alertdialog"]');
}

export function MobileNav<T extends string>(props: {
  value: T;
  onChange: (next: T) => void;
  items: readonly MobileNavItem<T>[];
  /** The 4 primary tab IDs always visible in the bottom bar. */
  bottomIds: readonly T[];
  /** Extra footer controls inside the drawer (Connect status pill, Stop button, GitHub link, offline tag). */
  drawerFooter?: ReactNode | ((closeDrawer: () => void) => ReactNode);
  /** Optional subtle queue badge count shown next to hamburger when drawer is closed. */
  pendingCount: number;
  unseenCount: number;
  unseenFailed: boolean;
}) {
  const t = useMessages().app;
  const rtl = useLayoutRtl();
  const [open, setOpen] = useState(false);
  const openRef = useRef(open);
  openRef.current = open;
  const rtlRef = useRef(rtl);
  rtlRef.current = rtl;

  const layerRef = useRef<HTMLDivElement>(null);
  const drawerRef = useRef<HTMLElement>(null);
  const scrimRef = useRef<HTMLDivElement>(null);
  const toggleBtnRef = useRef<HTMLButtonElement>(null);

  // Android Back button support via browser history state (WebView goBack triggers popstate).
  const pushedHistoryRef = useRef(false);
  const ignoringPopRef = useRef(false);
  const closeReasonTabRef = useRef(false);

  const clearDragStyles = useCallback(() => {
    const layer = layerRef.current;
    const drawer = drawerRef.current;
    const scrim = scrimRef.current;
    if (layer) layer.classList.remove("is-dragging");
    if (drawer) {
      drawer.style.transform = "";
    }
    if (scrim) {
      scrim.style.opacity = "";
    }
  }, []);

  const setOpenSafe = useCallback(
    (next: boolean, fromPop = false) => {
      clearDragStyles();
      if (next === openRef.current) return;
      setOpen(next);
      if (next) {
        if (!pushedHistoryRef.current) {
          try {
            window.history.pushState({ forgeDrawer: true }, "");
            pushedHistoryRef.current = true;
          } catch {
            // Ignore restricted history contexts.
          }
        }
      } else {
        if (!fromPop && pushedHistoryRef.current) {
          pushedHistoryRef.current = false;
          ignoringPopRef.current = true;
          try {
            window.history.back();
          } catch {
            ignoringPopRef.current = false;
          }
        } else if (fromPop) {
          pushedHistoryRef.current = false;
        }
        if (!closeReasonTabRef.current) {
          // Restore focus to hamburger toggle when dismissed without switching tabs.
          requestAnimationFrame(() => toggleBtnRef.current?.focus());
        }
        closeReasonTabRef.current = false;
      }
    },
    [clearDragStyles],
  );

  // Listen to popstate (Android Back button / browser back).
  useEffect(() => {
    const onPop = () => {
      if (ignoringPopRef.current) {
        ignoringPopRef.current = false;
        return;
      }
      if (openRef.current) {
        pushedHistoryRef.current = false;
        setOpenSafe(false, true);
      }
    };
    window.addEventListener("popstate", onPop);
    return () => window.removeEventListener("popstate", onPop);
  }, [setOpenSafe]);

  // Escape key closes drawer.
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.preventDefault();
        setOpenSafe(false);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [open, setOpenSafe]);

  // Lock background page scroll while drawer is open.
  useEffect(() => {
    if (!open) return;
    const html = document.documentElement;
    const prevHtml = html.style.overflow;
    html.style.overflow = "hidden";
    return () => {
      html.style.overflow = prevHtml;
    };
  }, [open]);

  // Reset inline drag transforms cleanly if layout direction switches live (RTL <-> LTR).
  useEffect(() => {
    clearDragStyles();
  }, [rtl, clearDragStyles]);

  // Auto-close drawer if viewport expands past mobile breakpoint.
  useEffect(() => {
    const mq = window.matchMedia(MOBILE_QUERY);
    const onChange = () => {
      if (!mq.matches && openRef.current) setOpenSafe(false);
    };
    mq.addEventListener?.("change", onChange);
    return () => mq.removeEventListener?.("change", onChange);
  }, [setOpenSafe]);

  // Real edge-swipe gesture physics (touchstart / touchmove / touchend / touchcancel).
  useEffect(() => {
    let active = false;
    let mode: "open" | "close" = "open";
    let locked: "none" | "horizontal" | "vertical" = "none";
    let startX = 0;
    let startY = 0;
    let lastX = 0;
    let lastT = 0;
    let velocity = 0; // signed px/ms along inward opening direction
    let drawerW = 280;

    const finishDrag = (commit: boolean) => {
      const layer = layerRef.current;
      const drawer = drawerRef.current;
      const scrim = scrimRef.current;
      if (layer) layer.classList.remove("is-dragging");
      if (drawer) drawer.style.transform = "";
      if (scrim) scrim.style.opacity = "";
      active = false;
      locked = "none";
      if (commit) {
        setOpenSafe(mode === "open");
      }
    };

    const onTouchStart = (e: TouchEvent) => {
      if (!window.matchMedia(MOBILE_QUERY).matches) return;
      if (e.touches.length !== 1) {
        if (active) finishDrag(false);
        return;
      }
      const touch = e.touches[0];
      const isRtl = rtlRef.current;
      const isOpen = openRef.current;

      if (!isOpen) {
        if (hasOpenModal() || isInteractiveTarget(e.target)) return;
        const fromEdge = isRtl ? window.innerWidth - touch.clientX : touch.clientX;
        // Leave the outer 28px for OS system-back edge gestures on Android/iOS.
        if (fromEdge < 28 || fromEdge > Math.max(EDGE_ZONE_PX, 72)) return;
        mode = "open";
      } else {
        // Allow closing swipe starting anywhere on the drawer layer/scrim.
        const layer = layerRef.current;
        if (!layer || !layer.contains(e.target as Node)) return;
        mode = "close";
      }

      active = true;
      locked = "none";
      startX = touch.clientX;
      startY = touch.clientY;
      lastX = touch.clientX;
      lastT = performance.now();
      velocity = 0;
      drawerW = drawerRef.current?.getBoundingClientRect().width || Math.min(window.innerWidth * 0.82, 300);
    };

    const onTouchMove = (e: TouchEvent) => {
      if (!active || e.touches.length !== 1) return;
      const touch = e.touches[0];
      const dx = touch.clientX - startX;
      const dy = touch.clientY - startY;
      const isRtl = rtlRef.current;
      // Signed inward displacement: positive when moving toward opening the drawer.
      const inward = isRtl ? -dx : dx;

      if (locked === "none") {
        if (Math.hypot(dx, dy) < AXIS_LOCK_PX) return;
        if (Math.abs(dy) > Math.abs(dx) * 1.15) {
          // Vertical scroll wins immediately.
          locked = "vertical";
          active = false;
          return;
        }
        // Reject wrong-direction horizontal drags at start so inner content scrolling isn't hijacked.
        if (mode === "open" && inward <= 0) {
          active = false;
          return;
        }
        if (mode === "close" && inward >= 0) {
          locked = "vertical";
          active = false;
          return;
        }
        locked = "horizontal";
        layerRef.current?.classList.add("is-dragging");
      }

      if (locked !== "horizontal") return;
      if (e.cancelable) e.preventDefault();

      const now = performance.now();
      const dt = Math.max(1, now - lastT);
      const stepInward = isRtl ? -(touch.clientX - lastX) : touch.clientX - lastX;
      velocity = stepInward / dt;
      lastX = touch.clientX;
      lastT = now;

      const rawProgress = mode === "open" ? inward / drawerW : 1 + inward / drawerW;
      const p = Math.max(0, Math.min(1, rawProgress));
      // Translate offset in px: 0 = fully open, +drawerW (RTL) or -drawerW (LTR) = fully closed.
      const closedSign = isRtl ? 1 : -1;
      const tx = (1 - p) * drawerW * closedSign;
      if (drawerRef.current) {
        drawerRef.current.style.transform = `translate3d(${tx.toFixed(1)}px, 0, 0)`;
      }
      if (scrimRef.current) {
        scrimRef.current.style.opacity = p.toFixed(3);
      }
    };

    const onTouchEnd = () => {
      if (!active || locked !== "horizontal") {
        if (active) {
          active = false;
          locked = "none";
        }
        return;
      }
      const isRtl = rtlRef.current;
      const totalInward = isRtl ? -(lastX - startX) : lastX - startX;
      const rawProgress = mode === "open" ? totalInward / drawerW : 1 + totalInward / drawerW;
      const p = Math.max(0, Math.min(1, rawProgress));

      const shouldOpen =
        velocity > FLICK_VELOCITY ? true : velocity < -FLICK_VELOCITY ? false : p > OPEN_THRESHOLD;
      const commit = mode === "open" ? shouldOpen : !shouldOpen;
      finishDrag(commit);
    };

    const onTouchCancel = () => {
      if (active) finishDrag(false);
    };

    window.addEventListener("touchstart", onTouchStart, { passive: true });
    window.addEventListener("touchmove", onTouchMove, { passive: false });
    window.addEventListener("touchend", onTouchEnd, { passive: true });
    window.addEventListener("touchcancel", onTouchCancel, { passive: true });
    return () => {
      window.removeEventListener("touchstart", onTouchStart);
      window.removeEventListener("touchmove", onTouchMove);
      window.removeEventListener("touchend", onTouchEnd);
      window.removeEventListener("touchcancel", onTouchCancel);
    };
  }, [setOpenSafe]);

  const selectTab = (id: T, fromDrawer: boolean) => {
    props.onChange(id);
    if (fromDrawer) {
      closeReasonTabRef.current = true;
      setOpenSafe(false);
    }
  };

  const activeItem = props.items.find((it) => it.id === props.value);
  const bottomItems = props.bottomIds
    .map((id) => props.items.find((it) => it.id === id))
    .filter((it): it is MobileNavItem<T> => !!it);
  const primaryDrawerItems = props.items.filter((it) => it.group === "primary");
  const moreDrawerItems = props.items.filter((it) => it.group === "more");

  return (
    <>
      {/* Top mobile app bar with standard 3-line hamburger toggle (RTL: right side, LTR: left side). */}
      <header className="mobile-topbar">
        <button
          ref={toggleBtnRef}
          type="button"
          className="mobile-hamburger"
          aria-expanded={open}
          aria-controls="mobile-drawer"
          aria-label={open ? t.close : t.screens}
          onClick={() => setOpenSafe(!open)}
        >
          <Icon name={open ? "x" : "menu"} />
          {!open && (props.pendingCount > 0 || props.unseenCount > 0) && (
            <span
              className={`mobile-menu-dot${props.unseenFailed ? " failed" : ""}`}
              aria-hidden="true"
            />
          )}
        </button>
        <div className="mobile-topbar-title">
          {activeItem && <Icon name={activeItem.icon} />}
          <span>{activeItem?.label ?? APP_NAME}</span>
        </div>
        <div className="mobile-topbar-brand" aria-hidden="true">
          <img src={logo} alt="" />
        </div>
      </header>

      {/* Fixed frosted-glass bottom navigation bar: 4 primary tabs + "More" drawer trigger between Workbench and Settings. */}
      <nav className="mobile-bottom-nav" aria-label={t.screens}>
        {bottomItems.map((it, idx) => {
          const on = it.id === props.value;
          const insertMoreHere = idx === bottomItems.length - 1 && bottomItems.length === 4;
          const inMoreGroup = moreDrawerItems.some((m) => m.id === props.value);
          return (
            <Fragment key={it.id}>
              {insertMoreHere && (
                <button
                  type="button"
                  className={`mobile-bottom-item mobile-bottom-more${open || inMoreGroup ? " active" : ""}`}
                  aria-expanded={open}
                  aria-controls="mobile-drawer"
                  onClick={() => setOpenSafe(!open)}
                >
                  <span className="mobile-bottom-icon">
                    <Icon name={open ? "x" : "grid"} />
                    {!open && inMoreGroup && (
                      <span className="mobile-nav-unseen mobile-more-dot" aria-hidden="true" />
                    )}
                  </span>
                  <span className="mobile-bottom-label">{t.more}</span>
                </button>
              )}
              <button
                type="button"
                className={`mobile-bottom-item${on ? " active" : ""}`}
                aria-current={on ? "page" : undefined}
                onClick={() => selectTab(it.id, false)}
              >
                <span className="mobile-bottom-icon">
                  <Icon name={it.icon} />
                  {it.badge}
                </span>
                <span className="mobile-bottom-label">{it.label}</span>
              </button>
            </Fragment>
          );
        })}
      </nav>

      {/* Adaptive side drawer (auto RTL right-side / LTR left-side from document layout direction). */}
      <div
        ref={layerRef}
        className={`mobile-drawer-layer${open ? " is-open" : ""}`}
        aria-hidden={!open}
        inert={!open}
      >
        <div
          ref={scrimRef}
          className="mobile-drawer-scrim"
          onClick={() => setOpenSafe(false)}
        />
        <aside
          ref={drawerRef}
          id="mobile-drawer"
          className="mobile-drawer"
          role="dialog"
          aria-modal="true"
          aria-label={t.screens}
          tabIndex={-1}
        >
          <div className="mobile-drawer-head">
            <div className="mobile-drawer-brand">
              <img src={logo} alt="" />
              <span>{APP_NAME}</span>
            </div>
            <button
              type="button"
              className="mobile-drawer-close"
              aria-label={t.close}
              onClick={() => setOpenSafe(false)}
            >
              <Icon name="x" />
            </button>
          </div>

          <div className="mobile-drawer-body">
            <nav className="mobile-drawer-group" aria-label={t.screens}>
              {primaryDrawerItems.map((it) => {
                const on = it.id === props.value;
                return (
                  <button
                    key={it.id}
                    type="button"
                    className={`mobile-drawer-item${on ? " active" : ""}`}
                    aria-current={on ? "page" : undefined}
                    onClick={() => selectTab(it.id, true)}
                  >
                    <Icon name={it.icon} />
                    <span className="mobile-drawer-label">{it.label}</span>
                    {it.badge}
                    {it.connDot}
                  </button>
                );
              })}
            </nav>

            {moreDrawerItems.length > 0 && (
              <>
                <div className="mobile-drawer-sep" role="separator" />
                <nav className="mobile-drawer-group" aria-label={t.screens}>
                  {moreDrawerItems.map((it) => {
                    const on = it.id === props.value;
                    return (
                      <button
                        key={it.id}
                        type="button"
                        className={`mobile-drawer-item${on ? " active" : ""}`}
                        aria-current={on ? "page" : undefined}
                        onClick={() => selectTab(it.id, true)}
                      >
                        <Icon name={it.icon} />
                        <span className="mobile-drawer-label">{it.label}</span>
                        {it.badge}
                        {it.connDot}
                      </button>
                    );
                  })}
                </nav>
              </>
            )}
          </div>

          {props.drawerFooter && (
            <div className="mobile-drawer-foot">
              {typeof props.drawerFooter === "function"
                ? props.drawerFooter(() => {
                    closeReasonTabRef.current = true;
                    setOpenSafe(false);
                  })
                : props.drawerFooter}
            </div>
          )}
        </aside>
      </div>
    </>
  );
}
