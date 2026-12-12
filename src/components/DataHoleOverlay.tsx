import { LoaderPinwheel } from "lucide-react";

export function DataHoleOverlay() {
  return (
    <div
      className="data-hole-overlay"
      role="alertdialog"
      aria-modal="true"
      aria-labelledby="data-hole-title"
      aria-describedby="data-hole-instruction"
    >
      <section className="data-hole-overlay__hologram">
        <div className="data-hole-overlay__message">
          <LoaderPinwheel
            className="data-hole-overlay__icon"
            strokeWidth={1.8}
            aria-hidden="true"
          />
          <h1 id="data-hole-title" className="data-hole-overlay__title">
            Su nave ha caído en un agujero de datos
          </h1>
        </div>
        <p id="data-hole-instruction" className="data-hole-overlay__instruction">
          Por favor, actualiza la página
        </p>
      </section>
    </div>
  );
}
