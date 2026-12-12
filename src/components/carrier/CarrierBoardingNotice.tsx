import { Clock3, DoorOpen, LoaderCircle, Ship } from "lucide-react";
import type { InterstellarCarrierReservation } from "../../types/database";

type CarrierBoardingNoticeProps = {
  reservation: InterstellarCarrierReservation;
  now: number;
  busy: boolean;
  error: string | null;
  onDisembark: () => void;
};

function formatDuration(seconds: number): string {
  const total = Math.max(0, Math.ceil(seconds));
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const remainingSeconds = total % 60;

  if (hours > 0) return `${hours} h ${minutes.toString().padStart(2, "0")} min`;
  if (minutes > 0) return `${minutes} min ${remainingSeconds.toString().padStart(2, "0")} s`;
  return `${remainingSeconds} s`;
}

export function CarrierBoardingNotice({
  reservation,
  now,
  busy,
  error,
  onDisembark,
}: CarrierBoardingNoticeProps) {
  const isBoarded = reservation.status === "boarded";
  const departureMs = Date.parse(reservation.cycle_started_at) + 120 * 60 * 1000;
  const secondsToDeparture = Math.max(0, (departureMs - now) / 1000);
  const disembarkCutoffMs = departureMs - 5 * 60 * 1000;
  const canDisembark = isBoarded && now < disembarkCutoffMs;

  return (
    <aside className={`carrier-boarding-notice${isBoarded ? "" : " is-transit"}`} role="status" aria-live="polite">
      <div className="carrier-boarding-notice__main">
        <div className="carrier-boarding-notice__identity">
          <Ship size={17} strokeWidth={1.8} aria-hidden="true" />
          <div>
            <strong>{isBoarded ? "Embarque confirmado" : "Salto en curso"}</strong>
            <span>{isBoarded ? "Tu nave está a bordo del porta-naves" : "El desembarco será automático al llegar"}</span>
          </div>
        </div>
        {isBoarded ? (
          <div className="carrier-boarding-notice__countdown">
            <span><Clock3 size={12} /> Salida en</span>
            <strong>{secondsToDeparture > 0 ? formatDuration(secondsToDeparture) : "Inminente"}</strong>
          </div>
        ) : null}
      </div>

      {isBoarded ? (
        <div className="carrier-boarding-notice__actions">
          <button type="button" disabled={!canDisembark || busy} onClick={onDisembark}>
            {busy ? <LoaderCircle className="travel-ticket__spin" size={14} /> : <DoorOpen size={14} />}
            Desembarcar
          </button>
          <small>{canDisembark ? "Pierdes el billete completo, sin devolución." : "Desembarque cerrado durante los últimos 5 min."}</small>
        </div>
      ) : null}

      {error ? <p className="carrier-boarding-notice__error" role="alert">{error}</p> : null}
    </aside>
  );
}
