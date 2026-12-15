import { useCallback, useEffect, useRef, useState } from "react";
import {
  Crosshair,
  FlaskConical,
  Leaf,
  RefreshCw,
  Shield,
  UserRound,
  Users,
  Wallet,
  Wrench,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";

type CrewClass = "agriculture" | "engineering" | "science" | "warfare" | "defense";

type AgencySlot = {
  class_code: CrewClass;
  candidate_id: string | null;
  professional_title: string | null;
  personal_name: string | null;
  level: number | null;
  hiring_cost_credits: number | null;
  restock_at: string | null;
};

type CrewMember = {
  id: string;
  class_code: CrewClass;
  professional_title: string;
  personal_name: string;
  level: number;
  experience_points: number;
  status: "reserve" | "onboard";
  assigned_ship_id: string | null;
  hiring_cost_credits: number;
  hired_at: string;
};

type RecruitmentAgencyState = {
  system: {
    x: number;
    y: number;
    z: number;
    name: string;
    jump_port_planet: number;
    port_planet_name: string;
  };
  is_at_port: boolean;
  credits: number;
  berth_capacity: number;
  onboard_count: number;
  owned_count: number;
  slots: AgencySlot[];
  crew_members: CrewMember[];
  server_now: string;
};

type HireResult = {
  crew_member: CrewMember;
  credits: number;
  restock_at: string;
  berth_capacity: number;
  onboard_count: number;
};

type CrewPanelProps = {
  system: { x: number; y: number; z: number } | null;
  canRecruit: boolean;
  now: number;
  serverClockReady: boolean;
  onTransactionComplete: () => void;
};

const classPresentation: Record<CrewClass, {
  label: string;
  icon: LucideIcon;
}> = {
  agriculture: { label: "Agricultura", icon: Leaf },
  engineering: { label: "Ingeniería", icon: Wrench },
  science: { label: "Ciencia", icon: FlaskConical },
  warfare: { label: "Guerra", icon: Crosshair },
  defense: { label: "Defensa", icon: Shield },
};

const classOrder: CrewClass[] = [
  "agriculture",
  "engineering",
  "science",
  "warfare",
  "defense",
];

const creditsFormat = new Intl.NumberFormat("es-ES", {
  maximumFractionDigits: 0,
});

function formatCredits(value: number): string {
  return creditsFormat.format(value);
}

function formatCountdown(restockAt: string, now: number, clockReady: boolean): string {
  if (!clockReady) return "SINCRONIZANDO";
  const remainingMs = Math.max(0, Date.parse(restockAt) - now);
  const totalSeconds = Math.ceil(remainingMs / 1000);
  const minutes = Math.floor(totalSeconds / 60);
  const seconds = totalSeconds % 60;
  return String(minutes).padStart(2, "0") + ":" + String(seconds).padStart(2, "0");
}

function recruitmentErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";
  if (message.includes("INSUFFICIENT_CREDITS")) {
    return "No tienes créditos suficientes para contratar a este candidato.";
  }
  if (message.includes("RECRUITMENT_ONLY_AT_JUMP_PORT")) {
    return "La contratación solo está disponible en el planeta-puerto del sistema.";
  }
  if (message.includes("RECRUITMENT_CANDIDATE_UNAVAILABLE")) {
    return "Otro jugador acaba de contratar a este candidato. La agencia se ha actualizado.";
  }
  if (message.includes("SHIP_NOT_FOUND")) {
    return "No se encontró una nave asociada a esta cuenta.";
  }
  return backendErrorMessage(error, "No se pudo completar la contratación. Vuelve a intentarlo.");
}

export function CrewPanel({
  system,
  canRecruit,
  now,
  serverClockReady,
  onTransactionComplete,
}: CrewPanelProps) {
  const [agency, setAgency] = useState<RecruitmentAgencyState | null>(null);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [busyCandidateId, setBusyCandidateId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const loadingRef = useRef(false);

  const loadAgency = useCallback(async (background = false) => {
    if (loadingRef.current) return;
    loadingRef.current = true;
    if (background) setRefreshing(true);
    else setLoading(true);
    setError(null);

    try {
      const { data, error: loadError } = await supabase.rpc("get_recruitment_agency");
      if (loadError) {
        setError(recruitmentErrorMessage(loadError));
        if (!background) setAgency(null);
      } else {
        setAgency(data as unknown as RecruitmentAgencyState);
      }
    } catch (loadError) {
      setError(recruitmentErrorMessage(loadError));
      if (!background) setAgency(null);
    } finally {
      loadingRef.current = false;
      setLoading(false);
      setRefreshing(false);
    }
  }, []);

  useEffect(() => {
    void loadAgency();
  }, [loadAgency, system?.x, system?.y, system?.z]);

  useEffect(() => {
    if (!system) return;
    let active = true;
    const channel = supabase
      .channel("crew-agency:" + system.x + ":" + system.y + ":" + system.z)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "recruitment_agency_slots",
          filter: "system_x=eq." + system.x,
        },
        () => {
          if (active) void loadAgency(true);
        },
      )
      .subscribe();

    const pollTimer = window.setInterval(() => {
      if (active && document.visibilityState === "visible") {
        void loadAgency(true);
      }
    }, 5_000);
    const onVisibilityChange = () => {
      if (active && document.visibilityState === "visible") void loadAgency(true);
    };
    document.addEventListener("visibilitychange", onVisibilityChange);

    return () => {
      active = false;
      window.clearInterval(pollTimer);
      document.removeEventListener("visibilitychange", onVisibilityChange);
      void supabase.removeChannel(channel);
    };
  }, [system?.x, system?.y, system?.z, loadAgency]);

  async function handleHire(candidateId: string) {
    if (busyCandidateId) return;
    setBusyCandidateId(candidateId);
    setError(null);
    setNotice(null);

    const { data, error: hireError } = await supabase.rpc(
      "hire_recruitment_candidate",
      { p_candidate_id: candidateId },
    );

    if (hireError) {
      setError(recruitmentErrorMessage(hireError));
      setBusyCandidateId(null);
      await loadAgency(true);
      return;
    }

    const result = data as unknown as HireResult;
    const member = result.crew_member;
    setNotice(
      member.professional_title + " " + member.personal_name + " contratado. " +
      (member.status === "onboard"
        ? "Se ha incorporado a bordo."
        : "Queda en reserva: no hay plazas de habitación disponibles."),
    );
    await loadAgency(true);
    onTransactionComplete();
    setBusyCandidateId(null);
  }

  const ownedCrew = agency?.crew_members ?? [];
  const onboardCrew = ownedCrew.filter((member) => member.status === "onboard").length;
  const reserveCrew = ownedCrew.filter((member) => member.status === "reserve").length;
  const slotsByClass = new Map((agency?.slots ?? []).map((slot) => [slot.class_code, slot]));
  const recruitmentUnlocked = canRecruit && agency?.is_at_port === true;

  return (
    <section className="crew-panel">
      <header className="crew-panel__header">
        <div className="crew-panel__heading">
          <p className="port-eyebrow">PERSONAL DE A BORDO</p>
          <h1>Tripulación</h1>
          <p className="crew-panel__system">
            {agency?.system.name ?? "Centro de contratación"}
            {agency?.system.port_planet_name ? " · Puerto " + agency.system.port_planet_name : ""}
          </p>
        </div>
        <button
          type="button"
          className="crew-panel__refresh"
          onClick={() => void loadAgency(true)}
          disabled={loading || refreshing}
          aria-label="Actualizar agencia"
          title="Actualizar agencia"
        >
          <RefreshCw size={15} className={refreshing ? "is-spinning" : ""} />
        </button>
      </header>

      {agency ? (
        <div className="crew-panel__economy">
          <div className="crew-panel__economy-item">
            <Wallet size={15} />
            <span>Saldo</span>
            <strong>{formatCredits(agency.credits)} cr.</strong>
          </div>
          <div className="crew-panel__economy-item">
            <Users size={15} />
            <span>A bordo</span>
            <strong>{agency.onboard_count} / {agency.berth_capacity}</strong>
          </div>
          <div className="crew-panel__economy-item">
            <UserRound size={15} />
            <span>En reserva</span>
            <strong>{reserveCrew}</strong>
          </div>
        </div>
      ) : null}

      {error ? <p className="crew-panel__feedback crew-panel__feedback--error" role="alert">{error}</p> : null}
      {notice ? <p className="crew-panel__feedback crew-panel__feedback--success" role="status">{notice}</p> : null}

      {loading && !agency ? (
        <div className="crew-panel__loading">Sincronizando el centro de contratación…</div>
      ) : null}

      {!loading && !agency ? (
        <div className="crew-panel__locked">
          <Users size={25} />
          <strong>No se pudo consultar la tripulación</strong>
          <p>{error ?? "Comprueba la conexión e inténtalo de nuevo."}</p>
          <button type="button" onClick={() => void loadAgency()}>Reintentar</button>
        </div>
      ) : null}

      {agency && !recruitmentUnlocked ? (
        <div className="crew-panel__locked">
          <Users size={24} />
          <strong>Centro de contratación fuera de alcance</strong>
          <p>La agencia solo permite contratar cuando la nave está acoplada al planeta-puerto de este sistema y no tiene un embarque activo.</p>
        </div>
      ) : null}

      {agency && recruitmentUnlocked ? (
        <section className="crew-panel__agency">
          <div className="crew-panel__section-heading">
            <div>
              <span>AGENCIA LOCAL</span>
              <h2>Candidatos disponibles</h2>
            </div>
            <small>5 clases · Inventario compartido</small>
          </div>
          <div className="crew-panel__candidate-grid">
            {classOrder.map((classCode) => {
              const slot = slotsByClass.get(classCode);
              const presentation = classPresentation[classCode];
              const Icon = presentation.icon;

              if (!slot) {
                return (
                  <article className={"crew-candidate crew-candidate--empty crew-candidate--" + classCode} key={classCode}>
                    <span className="crew-candidate__class">{presentation.label}</span>
                    <div className="crew-candidate__countdown">SIN REGISTRO</div>
                  </article>
                );
              }

              if (!slot.candidate_id && slot.restock_at) {
                return (
                  <article className={"crew-candidate crew-candidate--empty crew-candidate--" + classCode} key={classCode}>
                    <div className="crew-candidate__restock-icon"><Icon size={20} /></div>
                    <span className="crew-candidate__class">{presentation.label}</span>
                    <span className="crew-candidate__restock-label">NUEVO CANDIDATO EN</span>
                    <strong className="crew-candidate__countdown">
                      {formatCountdown(slot.restock_at, now, serverClockReady)}
                    </strong>
                  </article>
                );
              }

              if (!slot.candidate_id || !slot.professional_title || !slot.personal_name) {
                return (
                  <article className={"crew-candidate crew-candidate--empty crew-candidate--" + classCode} key={classCode}>
                    <span className="crew-candidate__class">{presentation.label}</span>
                    <div className="crew-candidate__countdown">SINCRONIZANDO</div>
                  </article>
                );
              }

              const busy = busyCandidateId === slot.candidate_id;
              return (
                <article className={"crew-candidate crew-candidate--" + classCode} key={slot.candidate_id}>
                  <div className="crew-candidate__topline">
                    <span className="crew-candidate__class">{presentation.label}</span>
                    <span className="crew-candidate__level">NIVEL {slot.level}</span>
                  </div>
                  <div className="crew-candidate__identity">
                    <span className="crew-candidate__icon"><Icon size={22} strokeWidth={1.7} /></span>
                    <div>
                      <strong>{slot.professional_title}</strong>
                      <span>{slot.personal_name}</span>
                    </div>
                  </div>
                  <div className="crew-candidate__price">
                    <span>Contratación</span>
                    <strong>{formatCredits(slot.hiring_cost_credits ?? 0)} cr.</strong>
                  </div>
                  <button
                    type="button"
                    className="crew-candidate__hire"
                    onClick={() => void handleHire(slot.candidate_id!)}
                    disabled={busyCandidateId !== null || !recruitmentUnlocked}
                  >
                    {busy ? "Contratando…" : "Contratar"}
                  </button>
                </article>
              );
            })}
          </div>
          <p className="crew-panel__agency-footnote">
            La agencia es compartida por todos los jugadores del sistema. Cada clase repone su candidato diez minutos después de una contratación.
          </p>
        </section>
      ) : null}

      {agency ? (
        <section className="crew-panel__roster">
          <div className="crew-panel__section-heading">
            <div>
              <span>PERSONAL PROPIO</span>
              <h2>Tripulantes contratados</h2>
            </div>
            <small>{agency.owned_count} en propiedad · {onboardCrew} a bordo · {reserveCrew} en reserva</small>
          </div>
          {ownedCrew.length === 0 ? (
            <div className="crew-panel__empty-roster">
              Todavía no has contratado personal. Los candidatos que contrates se incorporarán aquí.
            </div>
          ) : (
            <div className="crew-panel__roster-list">
              {ownedCrew.map((member) => {
                const presentation = classPresentation[member.class_code];
                const Icon = presentation.icon;
                return (
                  <article className="crew-member-row" key={member.id}>
                    <span className={"crew-member-row__icon crew-member-row__icon--" + member.class_code}>
                      <Icon size={18} />
                    </span>
                    <div className="crew-member-row__identity">
                      <strong>{member.professional_title} {member.personal_name}</strong>
                      <span>{presentation.label} · Nivel {member.level}</span>
                    </div>
                    <span className={"crew-member-row__status crew-member-row__status--" + member.status}>
                      {member.status === "onboard" ? "A bordo" : "Reserva"}
                    </span>
                  </article>
                );
              })}
            </div>
          )}
        </section>
      ) : null}
    </section>
  );
}
