import { StrictMode } from "react";
import { createRoot } from "react-dom/client";

import { App } from "./App";
import { ForgeErrorBoundary, installFrontendDiagnostics } from "./diag";
import { initLang } from "./i18n";
import "./styles.css";

installFrontendDiagnostics();

// The UI's language loads first (its own chunk); every screen reads it synchronously.
const renderApp = () =>
  createRoot(document.getElementById("root")!).render(
    <StrictMode>
      <ForgeErrorBoundary>
        <App />
      </ForgeErrorBoundary>
    </StrictMode>,
  );

void initLang().then(renderApp, (err) => {
  console.error("initLang failed:", err);
  renderApp();
});
