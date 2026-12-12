import { Clock3, Orbit } from "lucide-react";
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
    <section className="interstellar-jump-screen" role="status" aria-live="off">
      <div className="interstellar-jump-screen__content">
        <h1>SALTANDO A OTRO SISTEMA</h1>

        <div className="interstellar-jump-screen__countdown">
          <Clock3 size={16} strokeWidth={1.8} aria-hidden="true" />
          <strong>{remainingSeconds !== null && remainingSeconds > 0
            ? formatCountdown(remainingSeconds)
            : remainingSeconds === null ? "--:--:--" : "LLEGANDO"}</strong>
        </div>

        <div className="interstellar-jump-screen__route" aria-hidden="true">
          <span className="interstellar-jump-screen__galaxy">
            <Orbit size={22} strokeWidth={1.55} />
          </span>
          {Array.from({ length: 5 }, (_, index) => (
            <span className="interstellar-jump-screen__dot" key={index}>•</span>
          ))}
          <span className="interstellar-jump-screen__galaxy">
            <Orbit size={22} strokeWidth={1.55} />
          </span>
        </div>
      </div>
    </section>
  );
}
