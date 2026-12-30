import { Earth, LandPlot, MapPin, Siren } from "lucide-react";
import type { RescueMissionBoard } from "./MissionsPanel";

type RescueMissionAlert = RescueMissionBoard["available_rescue_missions"][number];

export type FoundRescueMissionAlert = {
  id: string;
  ship_name: string;
  reference_planet_name: string;
  coordinate: string;
};

function formatCountdown(seconds: number): string {
  const safeSeconds = Math.max(0, seconds);
  const hours = Math.floor(safeSeconds / 3600);
  const minutes = Math.floor((safeSeconds % 3600) / 60);
  const remainingSeconds = safeSeconds % 60;
  return [hours, minutes, remainingSeconds]
    .map((value) => String(value).padStart(2, "0"))
    .join(":");
}

export function RescueMissionAlerts({
  missions,
  foundMissions,
  now,
  onOpenMissions,
  onOpenFound,
}: {
  missions: RescueMissionAlert[];
  foundMissions: FoundRescueMissionAlert[];
  now: number;
  onOpenMissions: () => void;
  onOpenFound: (missionId: string) => void;
}) {
  if (missions.length === 0 && foundMissions.length === 0) return null;

  return (
    <section
      className="supply-alert-stack rescue-mission-alert-stack"
      aria-label="Nuevas señales de auxilio"
      aria-live="polite"
    >
      {missions.map((mission) => {
        const deadline = Date.parse(mission.deadline_at);
        const remaining = Number.isFinite(deadline)
          ? Math.max(0, Math.ceil((deadline - now) / 1000))
          : 0;

        return (
          <article className="supply-alert supply-alert--rescue" key={mission.id} role="status">
            <Siren className="supply-alert__icon" size={19} strokeWidth={1.8} aria-hidden="true" />
            <div className="supply-alert__body">
              <strong>Nueva señal de auxilio: {mission.ship_name}</strong>
              <div className="rescue-mission-alert__location">
                <span>
                  <MapPin size={10} strokeWidth={1.8} aria-hidden="true" />
                  {mission.reference_planet_name} · {mission.coordinate}
                </span>
                <span aria-hidden="true">|</span>
                <span>Rescate {formatCountdown(remaining)}</span>
              </div>
              <button
                type="button"
                className="rescue-mission-alert__open"
                onClick={onOpenMissions}
              >
                Ver señal
              </button>
            </div>
          </article>
        );
      })}
      {foundMissions.map((mission) => (
        <article className="supply-alert supply-alert--rescue" key={"found:" + mission.id} role="status">
          <Siren className="supply-alert__icon" size={19} strokeWidth={1.8} aria-hidden="true" />
          <div className="supply-alert__body">
            <strong>Nave localizada: {mission.ship_name}</strong>
            <div className="rescue-mission-alert__location">
              <span><Earth size={10} strokeWidth={1.8} aria-hidden="true" />{mission.reference_planet_name}</span>
              <span aria-hidden="true">|</span>
              <span><LandPlot size={10} strokeWidth={1.8} aria-hidden="true" />{mission.coordinate}</span>
            </div>
            <button
              type="button"
              className="rescue-mission-alert__open"
              onClick={() => onOpenFound(mission.id)}
            >
              Ver sonda
            </button>
          </div>
        </article>
      ))}
    </section>
  );
}
