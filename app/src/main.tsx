import { StrictMode } from "react";
import { createRoot } from "react-dom/client";

import { App } from "./App";
import { ForgeErrorBoundary, installFrontendDiagnostics } from "./diag";
import { initLang } from "./i18n";
import "./styles.css";

installFrontendDiagnostics();

// The UI's language loads first (its own chunk); every screen reads it synchronously.
void initLang().then(() =>
  createRoot(document.getElementById("root")!).render(
    <StrictMode>
      <ForgeErrorBoundary>
        <App />
      </ForgeErrorBoundary>
    </StrictMode>,
  ),
);
