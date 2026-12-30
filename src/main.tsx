import React from "react";
import ReactDOM from "react-dom/client";
import { BrowserRouter } from "react-router-dom";
import App from "./App";
import { PortraitViewport } from "./components/PortraitViewport";
import { AppErrorBoundary } from "./components/AppErrorBoundary";
import "./styles/index.css";

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <BrowserRouter basename={import.meta.env.BASE_URL}>
      <AppErrorBoundary>
        <PortraitViewport>
          <App />
        </PortraitViewport>
      </AppErrorBoundary>
    </BrowserRouter>
  </React.StrictMode>,
);
