import { useEffect, useState } from "react";
import { Check, Earth, LandPlot, Orbit, Satellite } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { isProbeNotificationEnabled, resolveProbeNotificationReason, type ProbeNotificationPreferences, type ProbeStopReason } from "../../lib/notificationPreferences";

export type DeployedProbeStatus = {
  id: string;
  probe_name: string;
  status: "deployed";
  ready: boolean;
  stop_reason: ProbeStopReason | null;
  deployed_system_x: number;
  deployed_system_y: number;
  deployed_system_z: number;
  deployed_planet_number: number;
  deployed_planet_name: string | null;
  deployed_coordinate: string;
  deployment_cycles_planned: number;
  deployment_cycles_completed: number;
  remaining_life_cycles: number;
  capacity_m3: number;
  used_capacity_m3: number;
};

function formatAxisCoordinate(value: number): string {
  if (value === 0) return "A";
  return `${value < 0 ? "-" : ""}${String.fromCharCode(65 + Math.abs(value))}`;
}

type ProbeReadyAlertsProps = {
  shipId: string | null;
  onProbeStatusChange: (probes: DeployedProbeStatus[]) => void;
  notificationPreferences: ProbeNotificationPreferences;
};

export function ProbeReadyAlerts({
  shipId,
  onProbeStatusChange,
  notificationPreferences,
}: ProbeReadyAlertsProps) {
  const [probes, setProbes] = useState<DeployedProbeStatus[]>([]);
  const [dismissedProbeIds, setDismissedProbeIds] = useState<Set<string>>(() => new Set());

  useEffect(() => {
    let active = true;
    let inFlight = false;

    if (!shipId) {
      setProbes([]);
      onProbeStatusChange([]);
      return;
    }

    const refresh = async () => {
      if (inFlight) return;
      inFlight = true;
      const { data, error } = await supabase.rpc("get_ship_probe_status");
      inFlight = false;
      if (!active || error) return;

      const next = Array.isArray(data)
        ? data as unknown as DeployedProbeStatus[]
        : [];
      const currentlyReadyIds = new Set(
        next.filter((probe) => probe.ready).map((probe) => probe.id),
      );
      setDismissedProbeIds((current) => new Set(
        [...current].filter((id) => currentlyReadyIds.has(id)),
      ));
      setProbes(next);
      onProbeStatusChange(next);
    };

    void refresh();
    const refreshId = window.setInterval(() => {
      void refresh();
    }, 10_000);

    return () => {
      active = false;
      window.clearInterval(refreshId);
    };
  }, [shipId, onProbeStatusChange]);

  const readyProbes = probes.filter((probe) => (
    probe.ready
    && !dismissedProbeIds.has(probe.id)
    && isProbeNotificationEnabled(notificationPreferences, probe.stop_reason)
  ));

  if (readyProbes.length === 0) return null;

  return (
    <section className="supply-alert-stack probe-ready-alert-stack" aria-label="Sondas listas para recoger" aria-live="polite">
      {readyProbes.map((probe) => (
        <article className="supply-alert supply-alert--probe" key={probe.id} role="status">
          <Satellite className="supply-alert__icon" size={19} strokeWidth={1.8} aria-hidden="true" />
          <div className="supply-alert__body">
            <strong>{probe.probe_name}: {({
              capacity_full: "capacidad de carga completa; lista para ser recogida.",
              life_exhausted: "vida útil agotada; lista para ser recogida.",
              planned_cycles_complete: "ciclos programados completados; lista para ser recogida.",
              other: "lista para ser recogida.",
            })[resolveProbeNotificationReason(probe.stop_reason)]}</strong>
            <div className="probe-ready-alert__location">
              <span>
                <Orbit size={10} strokeWidth={1.8} aria-hidden="true" />
                [{formatAxisCoordinate(probe.deployed_system_x)}, {formatAxisCoordinate(probe.deployed_system_y)}, {formatAxisCoordinate(probe.deployed_system_z)}]
              </span>
              <span aria-hidden="true">|</span>
              <span>
                <Earth size={10} strokeWidth={1.8} aria-hidden="true" />
                {probe.deployed_planet_name ?? `Planeta ${probe.deployed_planet_number}`}
              </span>
              <span aria-hidden="true">|</span>
              <span>
                <LandPlot size={10} strokeWidth={1.8} aria-hidden="true" />
                {probe.deployed_coordinate}
              </span>
            </div>
            <button
              type="button"
              className="probe-ready-alert__confirm"
              aria-label={`Confirmar y cerrar aviso de ${probe.probe_name}`}
              title="Confirmar y cerrar aviso"
              onClick={() => {
                setDismissedProbeIds((current) => new Set(current).add(probe.id));
              }}
            >
              <Check size={12} strokeWidth={2.1} aria-hidden="true" />
              Confirmar
            </button>
          </div>
        </article>
      ))}
    </section>
  );
}
