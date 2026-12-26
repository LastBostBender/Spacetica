import { useCallback, useEffect, useRef, useState } from "react";
import {
  CheckCircle2,
  Circle,
  ChevronDown,
  Crosshair,
  FlaskConical,
  FolderUsers,
  Leaf,
  Shield,
  UserRoundGroup,
  Users,
  Cog,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { useAuth } from "../../hooks/useAuth";
import { ModuleHeader } from "../ModuleHeader";
import { ModuleLoadingState } from "../ModuleLoadingState";
import { CreditAmount } from "../CreditAmount";

type CrewClass = "agriculture" | "engineering" | "science" | "warfare" | "defense";

type AgencySlot = {
  class_code: CrewClass;
  candidate_id: string | null;
  professional_title: string | null;
  personal_name: string | null;
  level: number | null;
  hiring_cost_credits: number | null;
  salary_per_hour_credits: number | null;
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
  status: "reserve" | "onboard";
  assigned_ship_id: string | null;
  hiring_cost_credits: number;
  hired_at: string;
  personal_credits: number;
  salary_per_hour_credits: number;
};

type ResearchNode = {
  rank: number;
  node_index: number;
  node_code: string;
  display_name: string;
  status: string;
};

type CrewResearchMember = {
  id: string;
  level: number;
  personal_credits: number;
  salary_per_hour_credits: number;
  promotion_cost_credits: number | null;
  is_active: boolean;
  nodes: ResearchNode[];
};

type CrewResearchState = {
  crew_members: CrewResearchMember[];
};

const rankRoman = ["I", "II", "III", "IV", "V", "VI"];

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
  payroll_debt_credits: number;
  slots: AgencySlot[];
  crew_members: CrewMember[];
  server_now: string;
};

type HireResult = {
  crew_member: Pick<CrewMember, "id" | "class_code" | "personal_name" | "status">;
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
  engineering: { label: "Ingeniería", icon: Cog },
  science: { label: "Ciencia", icon: FlaskConical },
  warfare: { label: "Guerra", icon: Crosshair },
  defense: { label: "Defensa", icon: Shield },
};


type CrewStoryContent = {
  introduction: (personalName: string) => string;
  dialogue: [string, string];
  quote: string;
};

/* Five narrative variants per class. The selected variant is stable per crew ID. */
const crewStories: Record<CrewClass, CrewStoryContent[]> = {
  agriculture: [
    {
      introduction: (name) => name + " convirtió el módulo hidropónico en una jungla comestible. La mitad de la cosecha crece en gravedad cero y la otra mitad insiste en seguir a " + name + " por los pasillos.",
      dialogue: [
        "—¿Por qué hay una sandía flotando junto al reactor?",
        "—Está madurando. Y, por favor, no la contradigas: es la jefa del invernadero.",
      ],
      quote: "«Quien siembra vientos recoge tomates… si instaló bien los soportes.»",
    },
    {
      introduction: (name) => name + " asegura que puede cultivar cualquier cosa en cualquier planeta. Su primer experimento fue una patata que desarrolló complejo de superioridad y ahora solo responde al título de tubérculo mayor.",
      dialogue: [
        "—¿La patata está lista para cosechar?",
        "—No. Está negociando mejores condiciones de suelo.",
      ],
      quote: "«A grandes males, raíces profundas y un buen sistema de riego.»",
    },
    {
      introduction: (name) => name + " diseñó un fertilizante tan eficaz que las zanahorias crecieron hasta tocar el techo. La tripulación tuvo que pedir permiso a una para pasar por el comedor.",
      dialogue: [
        "—¿Qué hacemos con esta cosecha gigante?",
        "—Primero, le ponemos nombre. Después, negociamos con ella.",
      ],
      quote: "«La paciencia es amarga, pero sus frutos pueden bloquear una compuerta.»",
    },
    {
      introduction: (name) => name + " salió a recolectar muestras botánicas y regresó con una planta carnívora domesticada. La llama Pepita; Pepita llama a toda la tripulación 'aperitivo'.",
      dialogue: [
        "—¿Es seguro acercarse a la maceta?",
        "—Claro. Ya ha comido y hoy está de buen humor.",
      ],
      quote: "«No dejes para mañana el riego que puedes automatizar hoy.»",
    },
    {
      introduction: (name) => name + " descubrió un hongo extraterrestre que brilla al ritmo de las comunicaciones de la nave. Ahora el laboratorio tiene iluminación ambiental y una colonia que exige vacaciones.",
      dialogue: [
        "—¿Has comprobado si el hongo es comestible?",
        "—Sí. Él nos ha comprobado primero y ha dicho que no.",
      ],
      quote: "«En la duda, cultiva; en la cosecha, no preguntes qué está cantando.»",
    },
  ],
  engineering: [
    {
      introduction: (name) => name + " reparó una compuerta que llevaba meses chirriando. Ahora se abre sin ruido, pero reproduce una fanfarria cada vez que alguien entra. " + name + " lo considera una mejora de seguridad.",
      dialogue: [
        "—¿Podemos quitar la música de la puerta?",
        "—Por supuesto. Pero perderíamos el aviso de entrada triunfal.",
      ],
      quote: "«Avería que no suena, avería que trabaja en secreto.»",
    },
    {
      introduction: (name) => name + " imprimió en 3D una llave inglesa multifunción. Tiene diecisiete herramientas, una cafetera y una función que nadie ha conseguido desactivar: reproduce el himno de la nave.",
      dialogue: [
        "—¿Cuál es la herramienta para ajustar el motor?",
        "—La número doce. La trece prepara un capuchino.",
      ],
      quote: "«Dame un punto de apoyo y moveré el universo; dame un destornillador y al menos dejaré de oír ese ruido.»",
    },
    {
      introduction: (name) => name + " afirma que los motores también tienen sentimientos. Tras una semana de mantenimiento, el propulsor responde mejor, aunque ahora se niega a arrancar los lunes.",
      dialogue: [
        "—El motor no quiere encender.",
        "—Es lunes. Dale un minuto y háblale con respeto.",
      ],
      quote: "«Lo que no se puede reparar con una llave, quizá necesite una llave más grande.»",
    },
    {
      introduction: (name) => name + " instaló un sistema de diagnóstico que detecta fallos antes de que ocurran. La única alerta recurrente es: 'Alguien volverá a tocar este panel sin leer las instrucciones'.",
      dialogue: [
        "—¿Qué significa la luz roja?",
        "—Que el sistema te ha visto acercarte con un destornillador.",
      ],
      quote: "«Medir dos veces, cortar una y guardar el repuesto por si acaso.»",
    },
    {
      introduction: (name) => name + " recalibró el generador de gravedad. Desde entonces, los objetos caen correctamente, salvo la taza de " + name + ", que flota por un antiguo conflicto personal.",
      dialogue: [
        "—¿La gravedad vuelve a estar estable?",
        "—Sí. La taza tiene una excepción administrativa.",
      ],
      quote: "«La gravedad es una ley; el mantenimiento, una negociación diaria.»",
    },
  ],
  science: [
    {
      introduction: (name) => name + " aisló una bacteria capaz de imitar voces humanas. El cultivo ya sabe pedir café, cancelar reuniones y decir 'eso no entra en el presupuesto' con una precisión inquietante.",
      dialogue: [
        "—¿Quién acaba de decir que la reunión se suspende?",
        "—La placa de Petri. Y parece tener autoridad.",
      ],
      quote: "«En ciencia no hay preguntas tontas; solo cultivos que escuchan demasiado.»",
    },
    {
      introduction: (name) => name + " detectó una señal inteligente procedente del espacio profundo. Tras tres días de análisis, el mensaje resultó ser una estrella pulsando en código morse: '¿Podrían bajar el volumen?'.",
      dialogue: [
        "—¿Hemos contactado con otra civilización?",
        "—Sí. Y ya se ha quejado de nuestro ruido.",
      ],
      quote: "«La verdad está ahí fuera, pero primero hay que calibrar el telescopio.»",
    },
    {
      introduction: (name) => name + " dejó una muestra fermentando para estudiar microorganismos en microgravedad. El experimento desarrolló burbujas, carácter propio y una nota formal solicitando mejores condiciones de laboratorio.",
      dialogue: [
        "—¿Cuánto lleva creciendo ese cultivo?",
        "—Lo suficiente para pedir vacaciones y un microscopio privado.",
      ],
      quote: "«No todo lo que burbujea es un descubrimiento; a veces es el almuerzo.»",
    },
    {
      introduction: (name) => name + " investigó una anomalía temporal en el laboratorio. El reloj se atrasó cinco minutos, el café se enfrió y " + name + " presentó el informe antes de empezar el experimento.",
      dialogue: [
        "—¿Has descubierto cómo viajar en el tiempo?",
        "—No, pero ya entregué tarde el informe de mañana.",
      ],
      quote: "«La ciencia avanza paso a paso; el tiempo, cuando quiere, a saltos.»",
    },
    {
      introduction: (name) => name + " encontró un organismo transparente que cambia de color según el estado de ánimo de quien lo observa. La tripulación intenta mantener la calma; el organismo lleva toda la semana en rojo.",
      dialogue: [
        "—¿Por qué está rojo el espécimen?",
        "—Porque alguien volvió a etiquetar las muestras con letra ilegible.",
      ],
      quote: "«Observar sin intervenir es difícil cuando el espécimen te está juzgando.»",
    },
  ],
  warfare: [
    {
      introduction: (name) => name + " preparó un simulacro táctico tan complejo que el equipo rival se rindió al recibir el manual de instrucciones. " + name + " lo registró como una victoria sin disparar un solo proyectil.",
      dialogue: [
        "—¿Cuál fue la maniobra decisiva?",
        "—El índice del manual. Nadie llegó a la página dos.",
      ],
      quote: "«La mejor batalla es la que termina antes de que alguien encuentre el botón.»",
    },
    {
      introduction: (name) => name + " juega al ajedrez estratégico contra el ordenador de combate. Ganó tantas veces que la máquina pidió cambiar de departamento y ahora calcula rutas de evacuación.",
      dialogue: [
        "—¿El ordenador ha presentado una queja?",
        "—Sí. Dice que esto ya no es entrenamiento, sino acoso deportivo.",
      ],
      quote: "«Conócete a ti mismo y conoce al rival; luego revisa que el tablero esté bien orientado.»",
    },
    {
      introduction: (name) => name + " diseñó una táctica de distracción basada en lanzar señuelos luminosos. Funcionó perfectamente: el adversario siguió las luces y la tripulación acabó persiguiéndolas también.",
      dialogue: [
        "—¿El enemigo mordió el anzuelo?",
        "—Sí. Nosotros también. La operación fue un éxito compartido.",
      ],
      quote: "«Divide y vencerás; reúne después al equipo para explicar dónde se perdió.»",
    },
    {
      introduction: (name) => name + " convirtió el comedor en un centro de entrenamiento táctico. Ahora cada bandeja tiene una ruta de aproximación y nadie puede servirse postre sin autorización de mando.",
      dialogue: [
        "—¿Necesito permiso para una segunda ración?",
        "—Depende. ¿Es una maniobra ofensiva o una retirada estratégica?",
      ],
      quote: "«El valor no consiste en no tener miedo, sino en no confundirlo con hambre.»",
    },
    {
      introduction: (name) => name + " negoció una tregua durante un ejercicio de combate. La otra parte aceptó porque " + name + " llevaba tres horas explicando el plan alternativo con diagramas y flechas.",
      dialogue: [
        "—¿Cómo conseguiste que se rindieran?",
        "—Les ofrecí el resumen ejecutivo. Tenía cuarenta páginas.",
      ],
      quote: "«La pluma es más poderosa que la espada; el esquema táctico, más largo que ambas.»",
    },
  ],
  defense: [
    {
      introduction: (name) => name + " inspecciona tanto el casco que ha detectado un tornillo ligeramente preocupado. La nave está protegida; el tornillo recibe ahora seguimiento psicológico.",
      dialogue: [
        "—¿El casco presenta alguna vulnerabilidad?",
        "—Ninguna. Pero el tornillo de estribor necesita hablar.",
      ],
      quote: "«Más vale prevenir que reparar a tres años luz de casa.»",
    },
    {
      introduction: (name) => name + " ajustó los escudos para desviar micrometeoritos. El sistema funciona tan bien que también desvía las cucharillas; el comedor ya trabaja en una solución diplomática.",
      dialogue: [
        "—¿Por qué mi cuchara rebota en el escudo?",
        "—Está protegida. Quizá demasiado protegida.",
      ],
      quote: "«Un escudo a tiempo evita cien informes de daños.»",
    },
    {
      introduction: (name) => name + " instaló sensores capaces de detectar vibraciones mínimas. Desde entonces, la nave alerta de cada paso, bostezo y estornudo. " + name + " lo llama tranquilidad preventiva.",
      dialogue: [
        "—¿Qué ha activado la alarma?",
        "—Un estornudo en la cubierta tres. Estamos investigando el origen.",
      ],
      quote: "«La vigilancia eterna es agotadora; por eso inventamos los turnos.»",
    },
    {
      introduction: (name) => name + " reforzó la esclusa hasta convertirla en la puerta más segura de la galaxia. El único inconveniente es que ahora se necesitan tres autorizaciones para salir a tirar la basura.",
      dialogue: [
        "—¿Puedo abrir la esclusa?",
        "—Claro. Solo faltan dos firmas y la autorización de la propia puerta.",
      ],
      quote: "«La seguridad no tiene precio, aunque el papeleo sí tiene páginas.»",
    },
    {
      introduction: (name) => name + " organizó un simulacro de evacuación tan eficiente que toda la tripulación llegó al punto de reunión antes de que sonara la alarma. La alarma presentó una reclamación por falta de protagonismo.",
      dialogue: [
        "—¿Por qué estamos todos fuera si no hay emergencia?",
        "—Era un simulacro. La alarma aún está intentando alcanzarnos.",
      ],
      quote: "«Esperar lo inesperado es fácil; lo difícil es encontrar dónde guardarlo.»",
    },
  ],
};

function crewStoryVariantIndex(classCode: CrewClass, personalName: string): number {
  // The same name and class identify the character before and after hiring.
  // This keeps the exact agency story when the candidate becomes crew.
  const stableIdentity = personalName.trim().toLocaleLowerCase("es");
  const seed = classCode + ":" + stableIdentity;
  let hash = 2166136261;
  for (let index = 0; index < seed.length; index += 1) {
    hash ^= seed.charCodeAt(index);
    hash = Math.imul(hash, 16777619);
  }
  return (hash >>> 0) % crewStories[classCode].length;
}

function CrewStoryDetails({
  classCode,
  personalName,
  id,
}: {
  classCode: CrewClass;
  personalName: string;
  id: string;
}) {
  const variants = crewStories[classCode];
  const story = variants[crewStoryVariantIndex(classCode, personalName)];

  return (
    <div className="crew-story" id={id}>
      <p className="crew-story__introduction">{story.introduction(personalName)}</p>
      <div className="crew-story__dialogue">
        {story.dialogue.map((line, index) => (
          <p key={index}>{line}</p>
        ))}
      </div>
      <blockquote className="crew-story__quote">{story.quote}</blockquote>
    </div>
  );
}

const classOrder: CrewClass[] = [
  "agriculture",
  "engineering",
  "science",
  "warfare",
  "defense",
];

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
  if (message.includes("CREW_BERTH_CAPACITY_REACHED")) {
    return "No hay literas libres. Envía a alguien a reserva o amplía el alojamiento.";
  }
  if (message.includes("CREW_ASSIGNMENT_ONLY_AT_JUMP_PORT")) {
    return "Solo puedes embarcar personal o enviarlo a reserva en el planeta-puerto.";
  }
  if (message.includes("CREW_ASSIGNMENT_ONLY_WHILE_DOCKED")) {
    return "La composición de la tripulación solo se puede cambiar con la nave acoplada.";
  }
  return backendErrorMessage(error, "No se pudo completar la operación de tripulación. Vuelve a intentarlo.");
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
  const [busyMemberId, setBusyMemberId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [expandedCandidateId, setExpandedCandidateId] = useState<string | null>(null);
  const [expandedMemberId, setExpandedMemberId] = useState<string | null>(null);
  const [researchCrew, setResearchCrew] = useState<CrewResearchMember[]>([]);
  const [busyPromotionId, setBusyPromotionId] = useState<string | null>(null);

  const loadCrewResearch = useCallback(async () => {
    if (!userId) {
      setResearchCrew([]);
      return;
    }
    const { data, error: researchError } = await supabase.rpc("get_crew_research");
    if (researchError) {
      setError(backendErrorMessage(researchError, "No se pudieron consultar los requisitos de ascenso."));
      return;
    }
    const result = data as unknown as CrewResearchState;
    setResearchCrew(result.crew_members ?? []);
  }, [userId]);

  useEffect(() => {
    void loadCrewResearch();
  }, [loadCrewResearch]);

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
    if (!userId || !cacheKey) return;

    const channel = supabase
      .channel("crew-wallet:" + userId)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "crew_members",
          filter: "owner_player_id=eq." + userId,
        },
        () => {
          void loadAgency(true);
          void loadCrewResearch();
        },
      )
      .subscribe();

    return () => {
      void supabase.removeChannel(channel);
    };
  }, [cacheKey, loadAgency, loadCrewResearch, userId]);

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

      await Promise.all([loadAgency(true), loadCrewResearch()]);

      onCrewAvailabilityChange(true);
      setNotice(member.personal_name + " se ha incorporado a tu tripulación.");
      if (member.status === "reserve") {
        setView("crew");
        setExpandedMemberId(member.id);
      }
      onTransactionComplete();
    } catch (hireError) {
      setError(recruitmentErrorMessage(hireError));
      await loadAgency(true);
    } finally {
      setBusyCandidateId(null);
    }
  }

  async function handleCrewAssignment(member: CrewMember) {
    if (busyMemberId) return;

    setBusyMemberId(member.id);
    setError(null);
    setNotice(null);

    try {
      const { error: assignmentError } = await supabase.rpc(
        "assign_crew_member",
        {
          p_crew_member_id: member.id,
          p_assign_to_ship: member.status === "reserve",
        },
      );

      if (assignmentError) {
        setError(recruitmentErrorMessage(assignmentError));
        return;
      }

      setNotice(
        member.status === "reserve"
          ? member.personal_name + " se ha embarcado."
          : member.personal_name + " ha pasado a la reserva.",
      );
      await Promise.all([loadAgency(true), loadCrewResearch()]);
      onTransactionComplete();
    } catch (assignmentError) {
      setError(recruitmentErrorMessage(assignmentError));
      await loadAgency(true);
    } finally {
      setBusyMemberId(null);
    }
  }

  async function handleCrewPromotion(member: CrewMember) {
    if (busyPromotionId) return;

    setBusyPromotionId(member.id);
    setError(null);
    setNotice(null);

    try {
      const { data, error: promotionError } = await supabase.rpc(
        "promote_crew_member",
        { p_crew_member_id: member.id },
      );

      if (promotionError) {
        const message = promotionError.message ?? "";
        if (message.includes("CURRENT_RANK_NODES_INCOMPLETE")) {
          setError("Todavía quedan nodos de su nivel por aprender.");
        } else if (message.includes("INSUFFICIENT_PERSONAL_CREDITS")) {
          setError("El saldo personal no cubre el costo del ascenso.");
        } else if (message.includes("PROMOTION_SPECIALIST_NOT_ONBOARD")) {
          setError("El ascenso solo puede realizarse con el tripulante a bordo.");
        } else if (message.includes("MAXIMUM_CREW_LEVEL_REACHED")) {
          setError("Este tripulante ya alcanzó el nivel máximo.");
        } else {
          setError(backendErrorMessage(promotionError, "No se pudo completar el ascenso."));
        }
        return;
      }

      const result = data as { new_level?: number } | null;
      setNotice(
        member.personal_name + " ha ascendido al nivel " + String(result?.new_level ?? member.level + 1) + ".",
      );
      await Promise.all([loadAgency(true), loadCrewResearch()]);
      onTransactionComplete();
    } catch (promotionError) {
      setError(backendErrorMessage(promotionError, "No se pudo completar el ascenso."));
    } finally {
      setBusyPromotionId(null);
    }
  }

  const ownedCrew = agency?.crew_members ?? [];
  // Reserve members are managed from the recruitment agency at a jump port.
  // Away from port, the roster represents only personnel currently aboard.
  const visibleCrew = isAtJumpPort
    ? ownedCrew
    : ownedCrew.filter((member) => member.status === "onboard");
  const slotsByClass = new Map((agency?.slots ?? []).map((slot) => [slot.class_code, slot]));
  const recruitmentUnlocked = canRecruit && agency?.is_at_port === true;
  const hasFreeBerth = Boolean(
    agency && agency.onboard_count < agency.berth_capacity,
  );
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
  const firstAgencyCandidateId = classOrder
    .map((classCode) => slotsByClass.get(classCode))
    .find((slot) => Boolean(
      slot?.candidate_id && slot.professional_title && slot.personal_name
    ))?.candidate_id ?? null;
  const agencyCandidateIds = classOrder
    .map((classCode) => slotsByClass.get(classCode)?.candidate_id ?? "")
    .filter(Boolean)
    .join("|");
  const firstOwnedMemberId = visibleCrew[0]?.id ?? null;
  const ownedMemberIds = visibleCrew.map((member) => member.id).join("|");

  useEffect(() => {
    if (!firstAgencyCandidateId) return;
    setExpandedCandidateId((current) => (
      current && agencyCandidateIds.split("|").includes(current)
        ? current
        : firstAgencyCandidateId
    ));
  }, [agencyCandidateIds, firstAgencyCandidateId]);

  useEffect(() => {
    if (!firstOwnedMemberId) return;
    setExpandedMemberId((current) => (
      current && ownedMemberIds.split("|").includes(current)
        ? current
        : firstOwnedMemberId
    ));
  }, [firstOwnedMemberId, ownedMemberIds]);

  return (
    <section className={"crew-panel" + (loading && !agency && !error ? " is-loading" : "")}>
      <ModuleHeader
        title={showAgencyView ? "Agencia de contratación" : "Tripulación"}
        titleIcon={HeaderIdentityIcon}
        planetName={headerPlanetName}
        systemCoordinate={systemCoordinate}
        actionIcon={showViewToggle ? SwitchViewIcon : undefined}
        actionLabel={showAgencyView ? "Mostrar propiedades de tripulación" : "Volver a la agencia de contratación"}
        onAction={showViewToggle
          ? () => setView((current) => current === "agency" ? "crew" : "agency")
          : undefined}
      />

      {error ? <p className="crew-panel__feedback crew-panel__feedback--error" role="alert">{error}</p> : null}
      {notice ? <p className="crew-panel__feedback crew-panel__feedback--success" role="status">{notice}</p> : null}

      {loading && !agency && !error ? (
        <ModuleLoadingState message={isAtJumpPort ? "Sincronizando la agencia de contratación…" : "Sincronizando tripulación…"} />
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
                    <div className="crew-candidate__restock-icon"><Icon size={15} /></div>
                    <div className="crew-candidate__restock-copy">
                      <span className="crew-candidate__restock-label">{presentation.label.toUpperCase()} · NUEVO EN</span>
                      <strong className="crew-candidate__countdown">
                        {formatCountdown(slot.restock_at, now, serverClockReady)}
                      </strong>
                    </div>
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
              const expanded = expandedCandidateId === slot.candidate_id;
              const storyId = "crew-candidate-story-" + slot.candidate_id;
              return (
                <article className={"crew-candidate crew-candidate--" + classCode} key={slot.candidate_id}>
                  <button
                    type="button"
                    className="crew-candidate__summary"
                    onClick={() => setExpandedCandidateId((current) => (
                      current === slot.candidate_id ? null : slot.candidate_id
                    ))}
                    aria-expanded={expanded}
                    aria-controls={storyId}
                    aria-label={"Mostrar historia de " + slot.personal_name}
                  >
                    <span className="crew-candidate__icon">
                      <Icon size={20} strokeWidth={1.6} />
                    </span>
                    <span className="crew-candidate__identity">
                      <strong>{slot.personal_name}</strong>
                      <span>{slot.professional_title}</span>
                    </span>
                    <ChevronDown
                      className={"crew-candidate__expand" + (expanded ? " is-expanded" : "")}
                      size={16}
                      aria-hidden="true"
                    />
                  </button>
                  {expanded ? (
                    <div className="crew-hologram">
                      <CrewStoryDetails
                        id={storyId}
                        classCode={classCode}
                        personalName={slot.personal_name}
                      />
                      <div className="crew-hologram__footer">
                        <div className="crew-hologram__salary">
                          <span>Salario</span>
                          <strong>
                            <CreditAmount value={slot.salary_per_hour_credits ?? 0} iconSize={9} />
                            {" / h de vuelo"}
                          </strong>
                        </div>
                        <button
                          type="button"
                          className="crew-candidate__hire"
                          onClick={() => void handleHire(slot.candidate_id!)}
                          disabled={busyCandidateId !== null || !recruitmentUnlocked}
                        >
                          {busy ? "Contratando…" : (
                            <>
                              {hasFreeBerth ? "Contratar" : "Reservar"} ·{" "}
                              <CreditAmount value={slot.hiring_cost_credits ?? 0} iconSize={9} />
                            </>
                          )}
                        </button>
                      </div>
                    </div>
                  ) : null}
                </article>
              );
            })}
          </div>
        </section>
      ) : null}

      {agency && showCrewView ? (
        <section className="crew-panel__roster">
          {visibleCrew.length === 0 ? (
            <div className="crew-panel__empty-roster">
              {ownedCrew.length === 0
                ? "Todavía no has contratado personal. Los candidatos que contrates se incorporarán aquí."
                : "No hay tripulantes embarcados. El personal en reserva solo está disponible en el planeta-puerto."}
            </div>
          ) : (
            <div className="crew-panel__roster-list">
              {visibleCrew.map((member) => {
                const presentation = classPresentation[member.class_code];
                const Icon = presentation.icon;
                const expanded = expandedMemberId === member.id;
                const storyId = "crew-member-story-" + member.id;
                const progression = researchCrew.find((item) => item.id === member.id) ?? null;
                const currentLevelNodes = progression?.nodes.filter((node) => node.rank === member.level) ?? [];
                const promotionCost = progression?.promotion_cost_credits ?? 0;
                const personalBalance = progression?.personal_credits ?? 0;
                const researchComplete = currentLevelNodes.length > 0
                  && currentLevelNodes.every((node) => node.status === "unlocked");
                const moneyComplete = Boolean(progression && personalBalance >= promotionCost && promotionCost > 0);
                const canPromote = member.status === "onboard"
                  && Boolean(progression?.is_active)
                  && member.level < 6
                  && researchComplete
                  && moneyComplete;
                return (
                  <article
                    className={
                      "crew-member-row crew-member-row--" + member.class_code +
                      (member.status === "reserve" ? " crew-member-row--reserve" : "")
                    }
                    key={member.id}
                  >
                    <button
                      type="button"
                      className="crew-member-row__summary"
                      onClick={() => setExpandedMemberId((current) => (
                        current === member.id ? null : member.id
                      ))}
                      aria-expanded={expanded}
                      aria-controls={storyId}
                      aria-label={"Mostrar historia de " + member.personal_name}
                    >
                      <span className={"crew-member-row__icon crew-member-row__icon--" + member.class_code}>
                        <Icon size={20} strokeWidth={1.6} />
                      </span>
                      <span className="crew-member-row__identity">
                        <strong>{member.personal_name}</strong>
                        <span>{member.professional_title}</span>
                      </span>
                      <ChevronDown
                        className={"crew-member-row__expand" + (expanded ? " is-expanded" : "")}
                        size={16}
                        aria-hidden="true"
                      />
                    </button>
                    {expanded ? (
                      <div className="crew-hologram">
                        <CrewStoryDetails
                          id={storyId}
                          classCode={member.class_code}
                          personalName={member.personal_name}
                        />
                        {member.status === "onboard" && member.level < 6 ? (
                          <section className="crew-promotion">
                            <header className="crew-promotion__heading">
                              <strong>Requisitos para subir de nivel</strong>
                              <span>{rankRoman[member.level - 1]} → {rankRoman[member.level]}</span>
                            </header>
                            <ul className="crew-promotion__requirements">
                              {progression ? currentLevelNodes.map((node) => {
                                const complete = node.status === "unlocked";
                                return (
                                  <li className={complete ? "is-complete" : ""} key={node.node_code}>
                                    {complete ? <CheckCircle2 size={12} /> : <Circle size={12} />}
                                    <span>{node.display_name || "Nodo " + node.node_index}</span>
                                  </li>
                                );
                              }) : (
                                <li><Circle size={12} /><span>Consultando investigación…</span></li>
                              )}
                              <li className={moneyComplete ? "is-complete" : ""}>
                                {moneyComplete ? <CheckCircle2 size={12} /> : <Circle size={12} />}
                                <span>Dinero para el ascenso</span>
                                <strong>
                                  <CreditAmount value={personalBalance} iconSize={8} />
                                  {" / "}
                                  <CreditAmount value={promotionCost} iconSize={8} />
                                </strong>
                              </li>
                            </ul>
                          </section>
                        ) : null}
                        {member.status === "onboard" ? (
                          <div className="crew-promotion__footer">
                            <div className="crew-promotion__finances">
                              <div>
                                <span>Salario</span>
                                <strong>
                                  <CreditAmount value={progression?.salary_per_hour_credits ?? 0} iconSize={9} />
                                  {" / h de vuelo"}
                                </strong>
                              </div>
                              <div>
                                <span>Saldo</span>
                                <strong><CreditAmount value={personalBalance} iconSize={9} /></strong>
                              </div>
                            </div>
                            {member.level < 6 ? (
                              <button
                                type="button"
                                className="crew-candidate__hire crew-promotion__button"
                                onClick={() => void handleCrewPromotion(member)}
                                disabled={!canPromote || busyPromotionId !== null}
                                title={!researchComplete ? "Faltan nodos de investigación" : !moneyComplete ? "Saldo personal insuficiente" : "Subir de nivel"}
                              >
                                {busyPromotionId === member.id ? "Subiendo…" : "Subir de nivel"}
                              </button>
                            ) : (
                              <span className="crew-promotion__max">NIVEL MÁXIMO</span>
                            )}
                          </div>
                        ) : null}
                        {agency.is_at_port ? (
                          <div className="crew-hologram__footer crew-hologram__footer--assignment">
                            <button
                              type="button"
                              className="crew-candidate__hire"
                              onClick={() => void handleCrewAssignment(member)}
                              disabled={
                                busyMemberId !== null
                                || (member.status === "reserve" && !hasFreeBerth)
                              }
                            >
                              {busyMemberId === member.id
                                ? "Actualizando…"
                                : member.status === "reserve"
                                  ? hasFreeBerth ? "Embarcar" : "Sin literas"
                                  : "Enviar a reserva"}
                            </button>
                          </div>
                        ) : null}
                      </div>
                    ) : null}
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
