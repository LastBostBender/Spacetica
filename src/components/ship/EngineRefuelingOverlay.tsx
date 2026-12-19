import { Clock3, LoaderPinwheel } from "lucide-react";

type EngineRefuelingOverlayProps = {
  refuelingUntil: string;
  now: number;
};

function formatCountdown(seconds: number): string {
  const total = Math.max(0, Math.ceil(seconds));
  const minutes = Math.floor(total / 60);
  const remainingSeconds = total % 60;
  return [minutes, remainingSeconds]
    .map((value) => value.toString().padStart(2, "0"))
    .join(":");
}

export function EngineRefuelingOverlay({
  refuelingUntil,
  now,
}: EngineRefuelingOverlayProps) {
  const untilMs = Date.parse(refuelingUntil);
  const clockReady = now > 0;
  const remainingSeconds = clockReady && Number.isFinite(untilMs)
    ? Math.max(0, (untilMs - now) / 1000)
    : 60;

  return (
    <div
      className="data-hole-overlay engine-refueling-overlay"
      role="alertdialog"
      aria-modal="true"
      aria-labelledby="engine-refueling-title"
      aria-describedby="engine-refueling-instruction"
    >
      <section className="data-hole-overlay__hologram">
        <div className="data-hole-overlay__message">
          <LoaderPinwheel
            className="data-hole-overlay__icon"
            strokeWidth={1.8}
            aria-hidden="true"
          />
          <h1 id="engine-refueling-title" className="data-hole-overlay__title">
            PARADA TÉCNICA DE REPOSTAJE
          </h1>
        </div>
        <p id="engine-refueling-instruction" className="data-hole-overlay__instruction">
          Motor detenido. Trasvasando combustible de reserva al depósito de propulsión.
        </p>
        <p className="data-hole-overlay__instruction engine-refueling-overlay__status">
          <Clock3 size={13} strokeWidth={1.8} aria-hidden="true" />
          <span>
            {!clockReady
              ? "SINCRONIZANDO RELOJ"
              : remainingSeconds > 0 ? "REANUDACIÓN EN" : "SINCRONIZANDO REANUDACIÓN"}
          </span>
          {clockReady && remainingSeconds > 0 ? <strong>{formatCountdown(remainingSeconds)}</strong> : null}
        </p>
        <p className="data-hole-overlay__instruction engine-refueling-overlay__clarification">
          Nave segura y detenida para repostar. No es una situación de naufragio.
        </p>
      </section>
    </div>
  );
}
