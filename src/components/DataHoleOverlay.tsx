import { LoaderPinwheel } from "lucide-react";

export function DataHoleOverlay() {
  return (
    <div className="data-hole-overlay" role="alertdialog" aria-modal="true" aria-labelledby="data-hole-title">
      <section className="data-hole-overlay__frame">
        <h1 id="data-hole-title" className="data-hole-overlay__title">
          <LoaderPinwheel className="data-hole-overlay__icon" strokeWidth={1.8} aria-hidden="true" />
          <span>Su nave ha caído en un agujero de datos</span>
        </h1>
        <p className="data-hole-overlay__instruction">Por favor, actualiza la página</p>
      </section>
    </div>
  );
}
