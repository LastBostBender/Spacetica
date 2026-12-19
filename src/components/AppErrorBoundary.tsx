import { Component, type ErrorInfo, type PropsWithChildren } from "react";

type ErrorBoundaryState = {
  hasError: boolean;
};

export class AppErrorBoundary extends Component<PropsWithChildren, ErrorBoundaryState> {
  state: ErrorBoundaryState = { hasError: false };

  static getDerivedStateFromError(): ErrorBoundaryState {
    return { hasError: true };
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    console.error("Spacetica interface error", error, info.componentStack);
  }

  render() {
    if (this.state.hasError) {
      return (
        <main className="port-state">
          <section className="port-state__message">
            <p className="port-eyebrow">Interfaz de navegación</p>
            <h1>No se pudo abrir la interfaz.</h1>
            <p>Actualiza la página para volver a intentarlo.</p>
            <button type="button" onClick={() => window.location.reload()}>
              Actualizar
            </button>
          </section>
        </main>
      );
    }

    return this.props.children;
  }
}
