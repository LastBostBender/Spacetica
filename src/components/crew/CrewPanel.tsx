import { useCallback, useEffect, useRef, useState } from "react";
import {
  Crosshair,
  Earth,
  FlaskConical,
  FolderUsers,
  Galaxy,
  Leaf,
  Shield,
  UserRound,
  UserRoundGroup,
  Users,
  Wallet,
  Wrench,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { useAuth } from "../../hooks/useAuth";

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

type AgencySlotEvent = Partial<AgencySlot> & {
  system_x?: number;
  system_y?: number;
  system_z?: number;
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
  isAtJumpPort: boolean;
  hasCrew: boolean;
  planetName: string;
  systemCoordinate: string;
  now: number;
  serverClockReady: boolean;
  onCrewAvailabilityChange: (hasCrew: boolean) => void;
  onTransactionComplete: () => void;
};

type CachedAgency = {
  data: RecruitmentAgencyState;
  cachedAt: number;
};

const AGENCY_CACHE_TTL_MS = 60_000;
const recruitmentAgencyCache = new Map<string, CachedAgency>();

function makeAgencyCacheKey(
  userId: string,
  system: { x: number; y: number; z: number },
): string {
  return userId + ":" + system.x + ":" + system.y + ":" + system.z;
}

function isAgencyCacheFresh(entry: CachedAgency): boolean {
  const elapsed = Math.max(0, performance.now() - entry.cachedAt);
  if (elapsed >= AGENCY_CACHE_TTL_MS) return false;

  const serverTime = Date.parse(entry.data.server_now);
  if (!Number.isFinite(serverTime)) return false;

  const estimatedServerNow = serverTime + elapsed;
  return !entry.data.slots.some((slot) => (
    slot.restock_at !== null && Date.parse(slot.restock_at) <= estimatedServerNow
  ));
}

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
  isAtJumpPort,
  hasCrew,
  planetName,
  systemCoordinate,
  now,
  serverClockReady,
  onCrewAvailabilityChange,
  onTransactionComplete,
}: CrewPanelProps) {
  const { user } = useAuth();
  const userId = user?.id ?? null;
  const cacheKey = userId && system ? makeAgencyCacheKey(userId, system) : null;
  const cacheKeyRef = useRef<string | null>(cacheKey);
  cacheKeyRef.current = cacheKey;

  const [agency, setAgency] = useState<RecruitmentAgencyState | null>(null);
  const [loading, setLoading] = useState(true);
  const [busyCandidateId, setBusyCandidateId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [view, setView] = useState<"agency" | "crew">(
    isAtJumpPort ? "agency" : "crew",
  );

  useEffect(() => {
    setView(isAtJumpPort ? "agency" : "crew");
  }, [isAtJumpPort]);

  useEffect(() => {
    if (!agency) return;
    onCrewAvailabilityChange(
      agency.owned_count > 0 || agency.crew_members.length > 0,
    );
  }, [agency, onCrewAvailabilityChange]);

  const activeRequestRef = useRef<{ key: string; id: number } | null>(null);
  const pendingRefreshKeyRef = useRef<string | null>(null);
  const requestSequenceRef = useRef(0);

  const loadAgency = useCallback(async (force = false) => {
    if (!cacheKey) {
      setAgency(null);
      setError(null);
      setLoading(false);
      return;
    }

    const cached = recruitmentAgencyCache.get(cacheKey);
    if (cached) {
      setAgency(cached.data);
    } else {
      setAgency(null);
    }

    if (
      !force
      && cached
      && cached.data.is_at_port === canRecruit
      && isAgencyCacheFresh(cached)
    ) {
      setLoading(false);
      setError(null);
      return;
    }

    const activeRequest = activeRequestRef.current;
    if (activeRequest?.key === cacheKey) {
      if (force) pendingRefreshKeyRef.current = cacheKey;
      return;
    }

    if (!cached) setLoading(true);
    setError(null);

    const requestId = ++requestSequenceRef.current;
    activeRequestRef.current = { key: cacheKey, id: requestId };

    try {
      const { data, error: loadError } = await supabase.rpc("get_recruitment_agency");

      if (
        requestId !== requestSequenceRef.current
        || cacheKeyRef.current !== cacheKey
      ) {
        return;
      }

      if (loadError) {
        setError(recruitmentErrorMessage(loadError));
        if (!cached) setAgency(null);
      } else if (data) {
        const nextAgency = data as unknown as RecruitmentAgencyState;
        recruitmentAgencyCache.set(cacheKey, {
          data: nextAgency,
          cachedAt: performance.now(),
        });
        setAgency(nextAgency);
      } else {
        setError("El servidor no devolvió los datos de la agencia.");
        if (!cached) setAgency(null);
      }
    } catch (loadError) {
      if (requestId === requestSequenceRef.current && cacheKeyRef.current === cacheKey) {
        setError(recruitmentErrorMessage(loadError));
        if (!cached) setAgency(null);
      }
    } finally {
      if (activeRequestRef.current?.id === requestId) {
        activeRequestRef.current = null;
        setLoading(false);

        if (pendingRefreshKeyRef.current === cacheKey) {
          pendingRefreshKeyRef.current = null;
          if (cacheKeyRef.current === cacheKey) void loadAgency(true);
        }
      }
    }
  }, [cacheKey, canRecruit]);

  useEffect(() => {
    void loadAgency();
  }, [loadAgency]);

  useEffect(() => {
    if (!isAtJumpPort || !system || !userId || !cacheKey) return;

    let active = true;
    const channel = supabase
      .channel("crew-agency:" + userId + ":" + system.x + ":" + system.y + ":" + system.z)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "recruitment_agency_slots",
          filter: "system_x=eq." + system.x,
        },
        (payload) => {
          if (!active) return;

          const changedRow = (
            payload.eventType === "DELETE" ? payload.old : payload.new
          ) as AgencySlotEvent;

          if (
            changedRow.system_x !== system.x
            || changedRow.system_y !== system.y
            || changedRow.system_z !== system.z
          ) {
            return;
          }

          const cached = recruitmentAgencyCache.get(cacheKey);
          const currentSlot = cached?.data.slots.find(
            (slot) => slot.class_code === changedRow.class_code,
          );

          const eventMatchesCache = payload.eventType !== "DELETE"
            && currentSlot
            && currentSlot.candidate_id === (changedRow.candidate_id ?? null)
            && currentSlot.restock_at === (changedRow.restock_at ?? null);

          if (!eventMatchesCache) void loadAgency(true);
        },
      )
      .subscribe();

    return () => {
      active = false;
      void supabase.removeChannel(channel);
    };
  }, [cacheKey, isAtJumpPort, loadAgency, system, userId]);

  useEffect(() => {
    if (!cacheKey) return;

    const refreshIfStale = () => {
      if (document.visibilityState === "hidden") return;
      const cached = recruitmentAgencyCache.get(cacheKey);
      if (!cached || !isAgencyCacheFresh(cached)) void loadAgency(true);
    };

    document.addEventListener("visibilitychange", refreshIfStale);
    window.addEventListener("online", refreshIfStale);
    window.addEventListener("focus", refreshIfStale);

    return () => {
      document.removeEventListener("visibilitychange", refreshIfStale);
      window.removeEventListener("online", refreshIfStale);
      window.removeEventListener("focus", refreshIfStale);
    };
  }, [cacheKey, loadAgency]);

  const nextRestockAt = agency?.slots.reduce<string | null>((earliest, slot) => {
    if (!slot.restock_at) return earliest;
    if (!earliest || Date.parse(slot.restock_at) < Date.parse(earliest)) {
      return slot.restock_at;
    }
    return earliest;
  }, null) ?? null;

  useEffect(() => {
    if (!agency || !nextRestockAt) return;

    const dueAt = Date.parse(nextRestockAt);
    const serverNow = Date.parse(agency.server_now);
    if (!Number.isFinite(dueAt) || !Number.isFinite(serverNow)) return;

    const delay = Math.max(0, dueAt - serverNow) + 200;
    const timer = window.setTimeout(() => {
      if (document.visibilityState === "visible") void loadAgency(true);
    }, delay);

    return () => window.clearTimeout(timer);
  }, [agency, loadAgency, nextRestockAt]);

  async function handleHire(candidateId: string) {
    if (busyCandidateId) return;

    setBusyCandidateId(candidateId);
    setError(null);
    setNotice(null);

    try {
      const { data, error: hireError } = await supabase.rpc(
        "hire_recruitment_candidate",
        { p_candidate_id: candidateId },
      );

      if (hireError) {
        setError(recruitmentErrorMessage(hireError));
        await loadAgency(true);
        return;
      }

      if (!data) {
        setError("El servidor no devolvió la confirmación de contratación.");
        await loadAgency(true);
        return;
      }

      const result = data as unknown as HireResult;
      const member = result.crew_member;

      if (cacheKey) {
        setAgency((current) => {
          if (!current) return current;

          const updatedAgency: RecruitmentAgencyState = {
            ...current,
            credits: result.credits,
            onboard_count: result.onboard_count,
            owned_count: current.owned_count + 1,
            crew_members: [member, ...current.crew_members],
            slots: current.slots.map((slot) => (
              slot.class_code === member.class_code
                ? {
                    ...slot,
                    candidate_id: null,
                    professional_title: null,
                    personal_name: null,
                    level: null,
                    hiring_cost_credits: null,
                    restock_at: result.restock_at,
                  }
                : slot
            )),
            server_now: serverClockReady ? new Date(now).toISOString() : current.server_now,
          };

          recruitmentAgencyCache.set(cacheKey, {
            data: updatedAgency,
            cachedAt: performance.now(),
          });
          return updatedAgency;
        });
      }

      onCrewAvailabilityChange(true);
      setNotice(
        member.professional_title + " " + member.personal_name + " contratado. " +
        (member.status === "onboard"
          ? "Se ha incorporado a bordo."
          : "Queda en reserva: no hay plazas de habitación disponibles."),
      );
      onTransactionComplete();
    } catch (hireError) {
      setError(recruitmentErrorMessage(hireError));
      await loadAgency(true);
    } finally {
      setBusyCandidateId(null);
    }
  }

  const ownedCrew = agency?.crew_members ?? [];
  const reserveCrew = ownedCrew.filter((member) => member.status === "reserve").length;
  const slotsByClass = new Map((agency?.slots ?? []).map((slot) => [slot.class_code, slot]));
  const recruitmentUnlocked = canRecruit && agency?.is_at_port === true;
  const showAgencyView = isAtJumpPort && view === "agency";
  const showCrewView = !showAgencyView;
  const showViewToggle = isAtJumpPort && (
    hasCrew || (agency?.owned_count ?? 0) > 0
  );
  const headerPlanetName = isAtJumpPort
    ? agency?.system.port_planet_name ?? planetName
    : planetName;
  const HeaderIdentityIcon = showAgencyView ? FolderUsers : UserRoundGroup;
  const SwitchViewIcon = showAgencyView ? UserRoundGroup : FolderUsers;

  return (
    <section className="crew-panel">
      <header className="crew-panel__header">
        <div className="crew-panel__header-copy">
          <div className="crew-panel__header-title">
            <HeaderIdentityIcon size={16} aria-hidden="true" />
            <strong>
              {showAgencyView ? "Agencia de contratación" : "Tripulación"}
            </strong>
          </div>
          <div className="crew-panel__header-context">
            <span><Earth size={12} aria-hidden="true" />{headerPlanetName}</span>
            <span className="crew-panel__header-divider" aria-hidden="true">|</span>
            <span><Galaxy size={12} aria-hidden="true" />[{systemCoordinate}]</span>
          </div>
        </div>
        {showViewToggle ? (
          <button
            type="button"
            className="hangar-header__toggle"
            onClick={() => setView((current) => current === "agency" ? "crew" : "agency")}
            aria-label={showAgencyView ? "Mostrar propiedades de tripulación" : "Volver a la agencia de contratación"}
            title={showAgencyView ? "Mostrar propiedades de tripulación" : "Volver a la agencia de contratación"}
          >
            <SwitchViewIcon size={16} strokeWidth={1.8} aria-hidden="true" />
          </button>
        ) : null}
      </header>

      {agency && showAgencyView ? (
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
        <div className="crew-panel__loading">
          {isAtJumpPort ? "Sincronizando la agencia de contratación…" : "Sincronizando tripulación…"}
        </div>
      ) : null}

      {!loading && !agency ? (
        <div className="crew-panel__locked">
          <Users size={25} />
          <strong>No se pudo consultar la tripulación</strong>
          <p>{error ?? "Comprueba la conexión e inténtalo de nuevo."}</p>
          <button type="button" onClick={() => void loadAgency(true)}>Reintentar</button>
        </div>
      ) : null}

      {agency && showAgencyView && !recruitmentUnlocked ? (
        <div className="crew-panel__locked">
          <Users size={24} />
          <strong>Centro de contratación fuera de alcance</strong>
          <p>La agencia solo permite contratar cuando la nave está acoplada al planeta-puerto de este sistema y no tiene un embarque activo.</p>
        </div>
      ) : null}

      {agency && showAgencyView && recruitmentUnlocked ? (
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

      {agency && showCrewView ? (
        <section className="crew-panel__roster">
          <div className="crew-panel__section-heading">
            <div>
              <span>PERSONAL PROPIO</span>
              <h2>Propiedades de tripulación</h2>
            </div>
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
