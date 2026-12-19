import { Clock3, LoaderPinwheel } from "lucide-react";
import type { InterstellarCarrierReservation } from "../../types/database";

type InterstellarJumpScreenProps = {
  reservation: InterstellarCarrierReservation;
  now: number;
};

function formatCountdown(seconds: number | null): string {
  if (seconds === null) return "--:--:--";

  const total = Math.max(0, Math.ceil(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const remainingSeconds = total % 60;

  return [hours, minutes, remainingSeconds]
    .map((value) => value.toString().padStart(2, "0"))
    .join(":");
}

export function InterstellarJumpScreen({ reservation, now }: InterstellarJumpScreenProps) {
  const departureMs = reservation.departed_at ? Date.parse(reservation.departed_at) : Number.NaN;
  const arrivalMs = departureMs + 6 * 60 * 60 * 1000;
  const remainingSeconds = Number.isFinite(arrivalMs)
    ? Math.max(0, (arrivalMs - now) / 1000)
    : null;

  return (
    <div
      className="data-hole-overlay interstellar-jump-screen"
      role="alertdialog"
      aria-modal="true"
      aria-labelledby="carrier-jump-title"
      aria-describedby="carrier-jump-countdown"
    >
      <section className="data-hole-overlay__hologram">
        <div className="data-hole-overlay__message">
          <LoaderPinwheel
            className="data-hole-overlay__icon"
            strokeWidth={1.8}
            aria-hidden="true"
          />
          <h1 id="carrier-jump-title" className="data-hole-overlay__title">
            PORTA-NAVES EN SALTO
          </h1>
        </div>
        <p
          id="carrier-jump-countdown"
          className="data-hole-overlay__instruction interstellar-jump-screen__countdown"
        >
          <Clock3 size={13} strokeWidth={1.8} aria-hidden="true" />
          <strong>
            {remainingSeconds !== null && remainingSeconds > 0
              ? formatCountdown(remainingSeconds)
              : remainingSeconds === null ? "--:--:--" : "LLEGANDO"}
          </strong>
        </p>
      </section>
    </div>
  );
}
