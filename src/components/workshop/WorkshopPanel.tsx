import { useCallback, useEffect, useMemo, useRef, useState, type CSSProperties } from "react";
import { Anvil, CheckCircle2, ChevronDown, Circle, Cog, Crosshair, FlaskConical, Fuel, Layers, Leaf, Radar, Shield, TagPlus, TagX, Wrench, X } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { ModuleHeader } from "../ModuleHeader";
import { ModuleLoadingState } from "../ModuleLoadingState";
import { CreditAmount } from "../CreditAmount";
import { CargoCapacityIndicator } from "../CargoCapacityIndicator";
import { generationClassName } from "../../lib/generation";
import { formatDisplayNumber } from "../../lib/numberFormat";

type TradeSide = "buy" | "sell";
type WorkshopView = "shipyard" | "production";
type WorkshopCategory = "all" | "fuel" | "ammunition" | "modules";

type WorkshopGood = {
  code: string;
  name: string;
  branch: string;
  category: string;
  generation: number;
  quantity_unit: string;
  functional_type: string;
  fuel_type: string | null;
  cargo_volume_m3: number;
  purchase_capacity_quantity: number;
  buy_price_credits: number;
  inventory_quantity: number;
};


type FabricationIngredient = {
  good_code: string;
  name: string;
  quantity_required: number;
  quantity_unit: string;
  storage_source: "cargo" | "reserve_tank";
  available_quantity: number;
};
type CrewClass = "agriculture" | "engineering" | "science" | "warfare" | "defense";
type CrewKnowledge = {
  knowledge_type: string;
  knowledge_code: string;
  source_rank: number;
  source_node_index: number;
  learned_at: string;
};
type CrewResearchMember = {
  id: string;
  class_code: CrewClass;
  level: number;
  is_active: boolean;
  knowledge: CrewKnowledge[];
};
type CrewResearchPayload = {
  crew_members: CrewResearchMember[];
};
type FabricationRecipe = {
  recipe_code: string;
  output_good_code: string;
  output_name: string;
  output_functional_type: string;
  output_quantity: number;
  output_quantity_unit: string;
  unlocked: boolean;
  team_class_code: CrewClass | null;
  seconds_per_unit: number;
  ingredients: FabricationIngredient[];
  max_batches: number;
};
type FabricationJob = {
  job_id: string;
  recipe_code: string;
  output_name: string;
  output_functional_type: string;
  total_units: number;
  produced_units: number;
  remaining_units: number;
  output_quantity: number;
  output_quantity_unit: string;
  seconds_per_unit: number;
  next_unit_at: string;
  paused?: boolean;
  paused_remaining_seconds?: number | null;
  waiting_for_resources?: boolean;
};
type FabricationPayload = {
  recipes: FabricationRecipe[];
  active_jobs: FabricationJob[];
  active_job: FabricationJob | null;
  active_job_count: number;
  max_concurrent_jobs: number;
  server_now: string;
};
type LearnedFabricationRecipe = {
  recipe: FabricationRecipe;
  profession: CrewClass;
  generation: number;
  nodeIndex: number;
  learnedAt: string;
};

type SellGood = {
  code: string;
  name: string;
  branch: string;
  category: string;
  generation: number;
  quantity_unit: string;
  functional_type: string;
  cargo_volume_m3: number;
  buy_price_credits: number;
  sell_price_credits: number;
  inventory_quantity: number;
};

type WorkshopModule = {
  module_code: string;
  family: string;
  generation: number;
  name: string;
  description: string;
  tier: string;
  physical_volume_m3: number;
  packaged_volume_m3: number;
  cargo_capacity_m3: number;
  fuel_capacity: number;
  max_upgrades: number;
  food_capacity: number;
  water_capacity: number;
  liquid_capacity_l: number;
  probe_capacity: number;
  supported_probe_types: string[];
  crew_capacity: number;
  accepted_fuel_types: string[];
  reference_price_credits: number;
  buy_price_credits: number;
  installed_quantity: number;
  packaged_quantity: number;
};

type WorkshopState = {
  credits: number;
  cargo_capacity_m3: number;
  used_cargo_m3: number;
  free_cargo_m3: number;
  market_treasury_credits: number;
  hull_volume_m3: number;
  occupied_module_volume_m3: number;
  free_module_volume_m3: number;
  planet: { name: string; is_galactic_port: boolean };
  goods?: WorkshopGood[];
  sell_goods?: SellGood[];
  modules: WorkshopModule[];
};

const format = formatDisplayNumber;

const crewClassOrder: CrewClass[] = ["agriculture", "engineering", "science", "warfare", "defense"];

const crewClassLabels: Record<CrewClass, string> = {
  agriculture: "Agricultura",
  engineering: "Ingeniería",
  science: "Ciencia",
  warfare: "Guerra",
  defense: "Defensa",
};

const crewClassIcons: Record<CrewClass, typeof Leaf> = {
  agriculture: Leaf,
  engineering: Cog,
  science: FlaskConical,
  warfare: Crosshair,
  defense: Shield,
};

function crewGenerationLabel(level: number): string {
  const roman = ["", "I", "II", "III", "IV", "V", "VI"];
  return "G " + (roman[level] ?? String(level));
}

function learnedAtValue(value: string): number {
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : Number.MAX_SAFE_INTEGER;
}

function formatFabricationDuration(seconds: number): string {
  const totalSeconds = Math.max(0, Math.ceil(seconds));
  if (totalSeconds < 60) return totalSeconds + " s";

  const totalMinutes = Math.floor(totalSeconds / 60);
  const remainingSeconds = totalSeconds % 60;
  if (totalMinutes < 60) {
    return remainingSeconds
      ? totalMinutes + " min " + remainingSeconds + " s"
      : totalMinutes + " min";
  }

  const hours = Math.floor(totalMinutes / 60);
  const remainingMinutes = totalMinutes % 60;
  return remainingMinutes ? hours + " h " + remainingMinutes + " min" : hours + " h";
}

function quantityUnitLabel(unit: string): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  return "U";
}

function fabricationRecipeDescription(recipe: FabricationRecipe): string {
  const name = recipe.output_name.trim().toLocaleLowerCase("es");
  const descriptions: Record<string, string> = {
    "barra de cobrelita": "Convierte mineral y Petreoro en metal útil. La alquimia industrial de siempre, pero con más papeleo y menos alquimistas.",
    "proteína liofilizada": "Comida compacta para expediciones largas. Tiene todo lo necesario para sobrevivir y casi nada de lo necesario para disfrutarlo.",
    "placa de cobrelita": "Blindaje estructural para cuando la diplomacia, la suerte y el casco original dejan de cooperar.",
    "tuberías de cobrelita": "Conductos resistentes para transportar líquidos sin convertir cada pasillo en una piscina temática.",
    "tornillos de cobrelita": "Pequeños, imprescindibles y fáciles de perder justo cuando la nave empieza a desarmarse.",
    "retroalimentador de goteras": "Actualización irreversible para motores de generación 1: añade 20 L a su capacidad máxima de combustible.",
    "pizza sintética": "Una aproximación científica a la pizza. La ciencia confirma que es comestible; el departamento de gastronomía ha presentado su renuncia.",
  };
  return descriptions[name] ?? "Fabricación de precisión con materiales seleccionados. El resultado promete ser más fiable que el manual de mantenimiento.";
}

function formatGoodQuantity(good: WorkshopGood | SellGood, quantity: number): string {
  return formatDisplayNumber(quantity) + " " + quantityUnitLabel(good.quantity_unit);
}


function fabricationErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";
  if (message.includes("FABRICATION_RECIPE_NOT_UNLOCKED")) return "La receta requiere un equipo de la profesión correspondiente con ese conocimiento a bordo.";
  if (message.includes("INSUFFICIENT_RECIPE_INGREDIENT")) return "No hay suficientes ingredientes en la bodega o en los tanques de reserva.";
  if (message.includes("FABRICATION_JOB_NOT_ACTIVE")) return "El trabajo de fabricación ya no está activo.";
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "No hay espacio libre suficiente en la bodega.";
  if (message.includes("FABRICATION_MODULE_NOT_INSTALLED")) return "El Taller de fabricación no está instalado.";
  if (message.includes("FABRICATION_CAPACITY_REACHED")) return "El taller ya tiene ocupados todos sus puestos de fabricación.";
  return backendErrorMessage(error, "No se pudo completar la fabricación.");
}

function moduleCapacitySummary(module: WorkshopModule): string[] {
  const details = [
    format(module.physical_volume_m3) + " m³ instalados",
    format(module.packaged_volume_m3) + " m³ embalados",
  ];
  if (module.cargo_capacity_m3 > 0) details.push(format(module.cargo_capacity_m3) + " m³ de bodega");
  if (module.fuel_capacity > 0) details.push(format(module.fuel_capacity) + " L de combustible");
  if (module.max_upgrades > 0) details.push(module.max_upgrades === 1 ? "1 actualización" : format(module.max_upgrades) + " actualizaciones");
  if (module.food_capacity > 0) details.push(format(module.food_capacity) + " UN de alimentos");
  if (module.water_capacity > 0) details.push(format(module.water_capacity) + " L de agua");
  if (module.liquid_capacity_l > 0) details.push(format(module.liquid_capacity_l) + " L de reserva · un solo líquido");
  if (module.probe_capacity > 0) {
    const probeTypes = module.supported_probe_types
      .map((type) => type === "analysis" ? "análisis" : type.replaceAll("_", " "))
      .join(", ");
    details.push(module.probe_capacity + " sondas" + (probeTypes ? " · " + probeTypes : ""));
  }
  if (module.accepted_fuel_types.length > 0) {
    details.push("Combustible: " + module.accepted_fuel_types
      .map((fuelType) => fuelType === "petreoro" ? "Petreoro" : fuelType)
      .join(", "));
  }
  if (module.crew_capacity > 0) details.push(module.crew_capacity + " plazas");
  return details;
}

function modulePurchaseSpace(
  module: WorkshopModule,
  workshop: WorkshopState,
): { available: boolean; reason: string | null } {
  const installedCargoBays = workshop.modules
    .filter((item) => item.family === "cargo_bay")
    .reduce((total, item) => total + item.installed_quantity, 0);
  const packagedCargoBays = workshop.modules
    .filter((item) => item.family === "cargo_bay")
    .reduce((total, item) => total + item.packaged_quantity, 0);

  if (module.family === "cargo_bay" && installedCargoBays === 0) {
    if (packagedCargoBays > 0) {
      return { available: false, reason: "Instala primero la bodega de recuperación que ya está embalada." };
    }
    if (workshop.free_module_volume_m3 + 0.000001 < module.physical_volume_m3) {
      return { available: false, reason: "Volumen físico insuficiente en el casco." };
    }
    if (workshop.used_cargo_m3 > module.cargo_capacity_m3 + 0.000001) {
      return { available: false, reason: "La nueva bodega no tendría capacidad suficiente para la carga actual." };
    }
    return { available: true, reason: null };
  }

  if (workshop.free_cargo_m3 + 0.000001 < module.packaged_volume_m3) {
    return { available: false, reason: "Espacio insuficiente en la bodega." };
  }

  return { available: true, reason: null };
}

function maxPurchaseQuantity(good: WorkshopGood, workshop: WorkshopState): number {
  if (good.buy_price_credits <= 0) return 0;
  const byCredits = Math.floor(workshop.credits / good.buy_price_credits);
  const byStorage = Math.floor(Math.max(0, good.purchase_capacity_quantity));
  return Math.max(0, Math.min(10_000_000, byCredits, byStorage));
}

function maxSaleQuantity(good: SellGood, workshop: WorkshopState): number {
  if (good.sell_price_credits <= 0) return 0;
  const byInventory = Math.max(0, Math.floor(good.inventory_quantity));
  const byTreasury = Math.max(
    0,
    Math.floor((workshop.market_treasury_credits ?? 0) / good.sell_price_credits),
  );
  return Math.min(10_000_000, byInventory, byTreasury);
}

function workshopErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";

  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) return "La nave debe estar acoplada a un planeta para utilizar el Astillero.";
  if (message.includes("INSUFFICIENT_CREDITS")) return "No tienes créditos suficientes.";
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "La bodega no dispone de espacio suficiente.";
  if (message.includes("INSUFFICIENT_LIQUID_STORAGE_CAPACITY")) return "No hay capacidad libre en el motor ni en depósitos compatibles.";
  if (message.includes("INSUFFICIENT_HULL_VOLUME")) return "El casco no dispone de volumen físico suficiente para instalar este módulo.";
  if (message.includes("MODULE_PURCHASE_REQUIRES_GALACTIC_PORT")) return "Los módulos de nave solo se pueden comprar en el planeta del puerto galáctico.";
  if (message.includes("MODULE_NOT_AVAILABLE_AT_ASTILLERO")) return "Este módulo no está disponible en el Astillero.";
  if (message.includes("INSUFFICIENT_INVENTORY")) return "No tienes suficientes unidades en la bodega.";
  if (message.includes("INVALID_QUANTITY")) return "Introduce una cantidad válida.";
  if (message.includes("GOOD_NOT_AVAILABLE_AT_WORKSHOP") || message.includes("GOOD_NOT_AVAILABLE_AT_ASTILLERO")) return "Este artículo no se comercializa en el Astillero.";
  if (message.includes("BANK_TREASURY_NOT_FOUND")) return "No se encontró la tesorería del sistema.";
  if (message.includes("INSUFFICIENT_MARKET_TREASURY")) return "La tesorería no dispone de créditos suficientes para esta venta.";
  return backendErrorMessage(error, "No se pudo completar la operación. Vuelve a intentarlo.");
}




function ProductionWorkshopContent({ onTransactionComplete }: { onTransactionComplete: () => void }) {
  const [fabrication, setFabrication] = useState<FabricationPayload | null>(null);
  const [crewResearch, setCrewResearch] = useState<CrewResearchPayload | null>(null);
  const [selectedProfession, setSelectedProfession] = useState<CrewClass | null>(null);
  const [selectedGeneration, setSelectedGeneration] = useState<number | null>(null);
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [expandedRecipeCode, setExpandedRecipeCode] = useState<string | null>(null);
  const [busy, setBusy] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [serverOffsetMs, setServerOffsetMs] = useState(0);
  const [clockNow, setClockNow] = useState(() => Date.now());
  const lastJobProgressRef = useRef<Record<string, number>>({});

  const refresh = useCallback(async (includeCrewResearch = false) => {
    setLoading(true);
    setError(null);
    try {
      const fabricationRequest = supabase.rpc("get_ship_fabrication");
      const crewResearchRequest = includeCrewResearch
        ? supabase.rpc("get_crew_research")
        : Promise.resolve(null);
      const [fabricationResponse, crewResearchResponse] = await Promise.all([
        fabricationRequest,
        crewResearchRequest,
      ]);

      if (fabricationResponse.error) throw fabricationResponse.error;
      if (crewResearchResponse?.error) throw crewResearchResponse.error;

      const payload = fabricationResponse.data as unknown as FabricationPayload;
      const activeJobs = Array.isArray(payload.active_jobs)
        ? payload.active_jobs
        : payload.active_job ? [payload.active_job] : [];
      const normalizedPayload: FabricationPayload = {
        ...payload,
        active_jobs: activeJobs.map((job) => ({
          ...job,
          paused: Boolean(job.paused),
          paused_remaining_seconds: job.paused_remaining_seconds === null
            || job.paused_remaining_seconds === undefined
            ? null
            : Number(job.paused_remaining_seconds),
        })),
        active_job: activeJobs[0] ?? null,
        active_job_count: activeJobs.length,
        max_concurrent_jobs: Math.max(1, Number(payload.max_concurrent_jobs ?? 1)),
      };
      const localNow = Date.now();
      const serverTime = Date.parse(payload.server_now);
      if (Number.isFinite(serverTime)) setServerOffsetMs(serverTime - localNow);
      setClockNow(localNow);
      setFabrication(normalizedPayload);

      if (crewResearchResponse?.data) {
        setCrewResearch(crewResearchResponse.data as unknown as CrewResearchPayload);
      }
    } catch (rpcError) {
      setError(fabricationErrorMessage(rpcError));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { void refresh(true); }, [refresh]);

  const activeJobs = fabrication?.active_jobs ?? [];
  const activeJobCount = activeJobs.length;
  const maxConcurrentJobs = Math.max(1, fabrication?.max_concurrent_jobs ?? 1);
  const hasAvailableJobSlot = activeJobCount < maxConcurrentJobs;
  const activeJobIds = activeJobs.map((job) => job.job_id).join("|");
  const hasUnpausedJobs = activeJobs.some((job) => !job.paused);

  useEffect(() => {
    if (!activeJobIds || !hasUnpausedJobs) return;
    const clockTimer = window.setInterval(() => setClockNow(Date.now()), 200);
    const refreshTimer = window.setInterval(() => void refresh(), 1000);
    return () => {
      window.clearInterval(clockTimer);
      window.clearInterval(refreshTimer);
    };
  }, [activeJobIds, hasUnpausedJobs, refresh]);

  useEffect(() => {
    const previous = lastJobProgressRef.current;
    const next: Record<string, number> = {};
    let progressChanged = false;

    for (const job of activeJobs) {
      const previousUnits = previous[job.job_id];
      if (previousUnits !== undefined && job.produced_units > previousUnits) {
        progressChanged = true;
      }
      next[job.job_id] = job.produced_units;
    }

    if (Object.keys(previous).some((jobId) => next[jobId] === undefined)) {
      progressChanged = true;
    }

    lastJobProgressRef.current = next;
    if (progressChanged) onTransactionComplete();
  }, [activeJobs, onTransactionComplete]);

  const onboardCrew = useMemo(
    () => (crewResearch?.crew_members ?? []).filter((member) => member.is_active),
    [crewResearch],
  );

  const availableProfessions = useMemo(
    () => crewClassOrder.filter((classCode) => onboardCrew.some((member) => member.class_code === classCode)),
    [onboardCrew],
  );

  const learnedRecipes = useMemo(() => {
    if (!fabrication || !crewResearch) return [];

    return fabrication.recipes.flatMap((recipe): LearnedFabricationRecipe[] => {
      if (!recipe.unlocked || !recipe.team_class_code) return [];

      const sources = onboardCrew
        .filter((member) => member.class_code === recipe.team_class_code)
        .flatMap((member) => member.knowledge
          .filter((knowledge) => (
            knowledge.knowledge_type === "recipe"
            && knowledge.knowledge_code === recipe.recipe_code
          ))
          .map((knowledge) => ({
            source: knowledge,
            memberLevel: member.level,
          })))
        .sort((a, b) => (
          learnedAtValue(a.source.learned_at) - learnedAtValue(b.source.learned_at)
          || a.source.source_rank - b.source.source_rank
          || a.source.source_node_index - b.source.source_node_index
          || b.memberLevel - a.memberLevel
        ));

      const firstSource = sources[0]?.source;
      if (!firstSource || firstSource.source_rank < 1 || firstSource.source_rank > 6) return [];

      return [{
        recipe,
        profession: recipe.team_class_code,
        generation: firstSource.source_rank,
        nodeIndex: firstSource.source_node_index,
        learnedAt: firstSource.learned_at,
      }];
    });
  }, [fabrication, crewResearch, onboardCrew]);

  const activeProfession = selectedProfession && availableProfessions.includes(selectedProfession)
    ? selectedProfession
    : availableProfessions[0] ?? null;

  const professionRecipes = useMemo(
    () => learnedRecipes.filter((entry) => entry.profession === activeProfession),
    [learnedRecipes, activeProfession],
  );

  const availableGenerations = useMemo(
    () => [...new Set(professionRecipes.map((entry) => entry.generation))]
      .sort((a, b) => a - b),
    [professionRecipes],
  );

  const activeGeneration = selectedGeneration !== null && availableGenerations.includes(selectedGeneration)
    ? selectedGeneration
    : availableGenerations[0] ?? null;

  const visibleRecipes = useMemo(
    () => professionRecipes
      .filter((entry) => entry.generation === activeGeneration)
      .sort((a, b) => (
        learnedAtValue(a.learnedAt) - learnedAtValue(b.learnedAt)
        || a.nodeIndex - b.nodeIndex
        || a.recipe.output_name.localeCompare(b.recipe.output_name, "es")
      )),
    [professionRecipes, activeGeneration],
  );

  async function manufacture(recipe: FabricationRecipe, quantity: number) {
    if (
      busy
      || activeJobCount >= maxConcurrentJobs
      || !recipe.unlocked
      || quantity < 1
      || quantity > recipe.max_batches
    ) return;

    setBusy(recipe.recipe_code);
    setError(null);
    try {
      const { error: rpcError } = await supabase.rpc("fabricate_ship_good", {
        p_recipe_code: recipe.recipe_code,
        p_quantity: quantity,
      });
      if (rpcError) throw rpcError;
      setQuantities((current) => ({ ...current, [recipe.recipe_code]: 1 }));
      await refresh();
      onTransactionComplete();
    } catch (rpcError) {
      setError(fabricationErrorMessage(rpcError));
    } finally {
      setBusy(null);
    }
  }

  async function toggleFabricationPause(job: FabricationJob) {
    if (busy !== null) return;

    setBusy("fabrication-control");
    setError(null);
    try {
      const controlResponse = job.paused
        ? await supabase.rpc("resume_ship_fabrication", { p_job_id: job.job_id })
        : await supabase.rpc("pause_ship_fabrication", { p_job_id: job.job_id });
      if (controlResponse.error) throw controlResponse.error;
      await refresh();
    } catch (rpcError) {
      setError(fabricationErrorMessage(rpcError));
    } finally {
      setBusy(null);
    }
  }

  async function cancelFabrication(job: FabricationJob) {
    if (busy !== null) return;

    setBusy("fabrication-cancel");
    setError(null);
    try {
      const { error: rpcError } = await supabase.rpc("cancel_ship_fabrication", {
        p_job_id: job.job_id,
      });
      if (rpcError) throw rpcError;
      await refresh();
      onTransactionComplete();
    } catch (rpcError) {
      setError(fabricationErrorMessage(rpcError));
    } finally {
      setBusy(null);
    }
  }

  if (loading && !fabrication) {
    return <ModuleLoadingState message="Consultando recetas de fabricación…" />;
  }

  return (
    <section className="fabrication-workshop">
      {error ? <p className="fabrication-workshop__error" role="alert">{error}</p> : null}

      {activeJobs.length > 0 ? (
        <div className="fabrication-workshop__active-jobs" aria-live="polite">
          {activeJobs.map((job) => {
            const remainingMs = job.paused
              ? Math.max(0, Number(job.paused_remaining_seconds ?? 0) * 1000)
              : Math.max(0, Date.parse(job.next_unit_at) - (clockNow + serverOffsetMs));
            const unitProgress = Math.max(
              0,
              Math.min(100, (1 - remainingMs / (job.seconds_per_unit * 1000)) * 100),
            );
            const overallProgress = Math.min(
              100,
              ((job.produced_units + unitProgress / 100) / job.total_units) * 100,
            );
            const remainingSeconds = Math.ceil(remainingMs / 1000);

            return (
              <article className="fabrication-job" key={job.job_id}>
                <div className="fabrication-job__heading">
                  <strong>
                    {job.output_functional_type === "module_upgrade" ? <Wrench className="fabrication-upgrade-icon" size={13} strokeWidth={1.8} aria-hidden="true" /> : null}
                    {job.output_name}
                  </strong>
                  <div className="fabrication-job__actions">
                    <span className="fabrication-job__rate">
                      {job.paused ? "Pausada" : job.waiting_for_resources ? "Sin recursos" : remainingMs <= 0 ? "Entregando…" : remainingSeconds + " s"}
                    </span>
                    <button
                      type="button"
                      className="fabrication-job__control"
                      disabled={busy !== null}
                      onClick={() => void toggleFabricationPause(job)}
                    >
                      {busy === "fabrication-control" ? "…" : job.paused ? "Reanudar" : "Pausar"}
                    </button>
                    <button
                      type="button"
                      className="fabrication-job__control fabrication-job__control--cancel"
                      disabled={busy !== null}
                      aria-label="Cancelar fabricación"
                      title="Cancelar fabricación"
                      onClick={() => void cancelFabrication(job)}
                    >
                      {busy === "fabrication-cancel" ? "…" : <X size={14} strokeWidth={1.8} aria-hidden="true" />}
                    </button>
                  </div>
                </div>
                <div className="fabrication-job__quantity">
                  <strong>
                    {format(job.produced_units * job.output_quantity)}
                    {" / "}
                    {format(job.total_units * job.output_quantity)}
                    {" "}{quantityUnitLabel(job.output_quantity_unit)}
                  </strong>
                  <span>{job.remaining_units} {job.remaining_units === 1 ? "pendiente" : "pendientes"}</span>
                </div>
                <div
                  className="fabrication-job__track"
                  role="progressbar"
                  aria-label={"Progreso de fabricación de " + job.output_name}
                  aria-valuemin={0}
                  aria-valuemax={100}
                  aria-valuenow={Math.round(overallProgress)}
                >
                  <span style={{ width: overallProgress + "%" }} />
                </div>
              </article>
            );
          })}
        </div>
      ) : null}

      {availableProfessions.length > 1 ? (
        <nav className="crew-research__branches fabrication-workshop__branches" aria-label="Profesiones de fabricación">
          {availableProfessions.map((classCode) => {
            const Icon = crewClassIcons[classCode];
            return (
              <button
                key={classCode}
                type="button"
                className={activeProfession === classCode ? "is-selected" : ""}
                aria-label={crewClassLabels[classCode]}
                aria-pressed={activeProfession === classCode}
                title={crewClassLabels[classCode]}
                onClick={() => {
                  setSelectedProfession(classCode);
                  setSelectedGeneration(null);
                }}
              >
                <Icon size={17} strokeWidth={1.7} aria-hidden="true" />
              </button>
            );
          })}
        </nav>
      ) : null}

      {availableGenerations.length > 0 ? (
        <nav className="fabrication-workshop__generations" aria-label="Generaciones aprendidas">
          {availableGenerations.map((generation) => (
            <button
              key={generation}
              type="button"
              className={
                "fabrication-workshop__generation-button fabrication-workshop__generation-button--" + generation
                + (activeGeneration === generation ? " is-selected" : "")
              }
              aria-pressed={activeGeneration === generation}
              onClick={() => setSelectedGeneration(generation)}
            >
              {crewGenerationLabel(generation)}
            </button>
          ))}
        </nav>
      ) : null}

      {visibleRecipes.length > 0 ? (
        <div className="fabrication-workshop__recipes">
          {visibleRecipes.map(({ recipe, generation }) => {
            const maximum = Math.min(10000, Math.max(0, recipe.max_batches));
            const quantity = maximum
              ? Math.min(maximum, Math.max(1, quantities[recipe.recipe_code] ?? 1))
              : 0;
            const progress = maximum > 1 ? ((quantity - 1) / (maximum - 1)) * 100 : 0;
            const rangeStyle = { "--fabrication-range-progress": progress + "%" } as CSSProperties;
            const expanded = expandedRecipeCode === recipe.recipe_code;
            const recipeId = "fabrication-recipe-details-" + recipe.recipe_code;

            return (
              <article className={"fabrication-recipe fabrication-recipe--generation-" + generation + (expanded ? " is-expanded" : "")} key={recipe.recipe_code}>
                <button
                  type="button"
                  className="fabrication-recipe__summary"
                  aria-expanded={expanded}
                  aria-controls={recipeId}
                  onClick={() => setExpandedRecipeCode((current) => current === recipe.recipe_code ? null : recipe.recipe_code)}
                >
                  <strong>
                    {recipe.output_functional_type === "module_upgrade" ? <Wrench className="fabrication-upgrade-icon" size={13} strokeWidth={1.8} aria-hidden="true" /> : null}
                    {recipe.output_name}
                  </strong>
                  <ChevronDown className={expanded ? "is-expanded" : ""} size={15} aria-hidden="true" />
                </button>
                {expanded ? (
                  <div className="crew-hologram fabrication-recipe__details" id={recipeId}>
                    <p className="fabrication-recipe__description">{fabricationRecipeDescription(recipe)}</p>
                    <ul className="fabrication-recipe__ingredients" aria-label="Ingredientes necesarios">
                      {recipe.ingredients.map((ingredient) => {
                        const required = ingredient.quantity_required * Math.max(1, quantity);
                        const available = Number(ingredient.available_quantity ?? 0);
                        const complete = available + 0.000001 >= required;
                        return (
                          <li className={complete ? "is-complete" : ""} key={ingredient.good_code}>
                            {complete
                              ? <CheckCircle2 size={13} aria-hidden="true" />
                              : <Circle size={13} aria-hidden="true" />}
                            <span className="fabrication-recipe__ingredient-name">{ingredient.name}</span>
                            <small>• {format(available)} {quantityUnitLabel(ingredient.quantity_unit)} disponible</small>
                            <strong>{format(required)} {quantityUnitLabel(ingredient.quantity_unit)}</strong>
                          </li>
                        );
                      })}
                    </ul>
                    <div className="fabrication-recipe__divider" />
                    <div className="fabrication-recipe__controls">
                      <label className="fabrication-recipe__slider">
                        <span>
                          <span>{recipe.output_quantity > 1 ? "Lotes · " + format(recipe.output_quantity) + " " + quantityUnitLabel(recipe.output_quantity_unit) + " por lote" : "Unidades"}</span>
                          <strong>{quantity} / {maximum}</strong>
                        </span>
                        <input
                          type="range"
                          min={maximum ? 1 : 0}
                          max={Math.max(1, maximum)}
                          step="1"
                          value={quantity}
                          disabled={maximum <= 1 || busy !== null || !hasAvailableJobSlot}
                          aria-label={"Cantidad de fabricación: " + recipe.output_name}
                          style={rangeStyle}
                          onChange={(event) => setQuantities((current) => ({
                            ...current,
                            [recipe.recipe_code]: Number(event.target.value),
                          }))}
                        />
                      </label>
                      <button
                        type="button"
                        className="fabrication-recipe__button"
                        disabled={maximum === 0 || busy !== null || !hasAvailableJobSlot || quantity === 0}
                        onClick={() => void manufacture(recipe, quantity)}
                      >
                        <span>
                          {busy === recipe.recipe_code
                            ? "Iniciando…"
                            : !hasAvailableJobSlot
                              ? (activeJobs.some((job) => job.recipe_code === recipe.recipe_code) ? "En curso" : "Ocupado")
                              : "Crear"}
                        </span>
                        <small>{formatFabricationDuration(recipe.seconds_per_unit * quantity)}</small>
                      </button>
                    </div>
                  </div>
                ) : null}
              </article>
            );
          })}
        </div>
      ) : null}

      {!loading && fabrication && activeProfession && availableGenerations.length === 0 ? (
        <p className="fabrication-workshop__state">Sin tecnologías aprendidas.</p>
      ) : null}
    </section>
  );
}

export function WorkshopPanel({
  canTrade,
  hasFabricationModule,
  isDockedAtPlanet,
  planetName,
  systemCoordinate,
  onTransactionComplete,
}: {
  canTrade: boolean;
  hasFabricationModule: boolean;
  isDockedAtPlanet: boolean;
  planetName: string;
  systemCoordinate: string;
  onTransactionComplete: () => void;
}) {
  const [view, setView] = useState<WorkshopView>("shipyard");
  const [side, setSide] = useState<TradeSide>("buy");
  const [categoryFilter, setCategoryFilter] = useState<WorkshopCategory>("all");
  const [workshop, setWorkshop] = useState<WorkshopState | null>(null);
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const currentView: WorkshopView = !isDockedAtPlanet
    ? "production"
    : hasFabricationModule && view === "production"
      ? "production"
      : "shipyard";

  const loadWorkshop = useCallback(async () => {
    if (!isDockedAtPlanet || currentView !== "shipyard") {
      setWorkshop(null);
      setLoading(false);
      setError(null);
      return;
    }

    setLoading(true);
    setError(null);
    const { data, error: loadError } = await supabase.rpc("get_planet_workshop");

    if (loadError) {
      setWorkshop(null);
      setError(workshopErrorMessage(loadError));
    } else {
      setWorkshop(data as unknown as WorkshopState);
    }

    setLoading(false);
  }, [isDockedAtPlanet, currentView]);

  useEffect(() => {
    void loadWorkshop();
  }, [loadWorkshop]);

  useEffect(() => {
    if (workshop && !workshop.planet.is_galactic_port && categoryFilter === "modules") {
      setCategoryFilter("all");
    }
  }, [workshop, categoryFilter]);

  async function trade(good: WorkshopGood | SellGood, quantity: number) {
    if (!canTrade || !Number.isSafeInteger(quantity) || quantity <= 0 || busy !== null) return;

    setBusy(good.code);
    setError(null);

    const request = side === "buy"
      ? supabase.rpc("buy_workshop_good", {
          p_good_code: good.code,
          p_quantity: quantity,
        })
      : supabase.rpc("sell_workshop_good", {
          p_good_code: good.code,
          p_quantity: quantity,
        });
    const { error: tradeError } = await request;

    if (tradeError) {
      setError(workshopErrorMessage(tradeError));
      setBusy(null);
      return;
    }

    setQuantities((current) => ({ ...current, [good.code]: 1 }));
    await loadWorkshop();
    onTransactionComplete();
    setBusy(null);
  }

  async function buyModule(module: WorkshopModule) {
    const canAfford = workshop !== null && workshop.credits >= module.buy_price_credits;
    const moduleSpace = workshop === null
      ? { available: false, reason: null }
      : modulePurchaseSpace(module, workshop);
    if (!canTrade || !canAfford || !moduleSpace.available || busy !== null) return;

    setBusy(module.module_code);
    setError(null);
    const { error: purchaseError } = await supabase.rpc("buy_ship_module", {
      p_module_code: module.module_code,
    });

    if (purchaseError) {
      setError(workshopErrorMessage(purchaseError));
      setBusy(null);
      return;
    }

    await loadWorkshop();
    onTransactionComplete();
    setBusy(null);
  }

  const header = (
    <ModuleHeader
      title={currentView === "shipyard"
        ? "Astillero · " + (side === "buy" ? "Comprar" : "Vender")
        : hasFabricationModule ? "Taller de producción" : "Taller"}
      titleIcon={currentView === "shipyard" || !hasFabricationModule ? Wrench : Anvil}
      planetName={workshop?.planet.name || planetName}
      systemCoordinate={systemCoordinate}
      actionIcon={currentView === "shipyard" ? (side === "buy" ? TagX : TagPlus) : undefined}
      actionLabel={side === "buy" ? "Cambiar a vender" : "Cambiar a comprar"}
      actionTitle={side === "buy" ? "Vender bienes de la bodega" : "Comprar bienes del Astillero"}
      actionDisabled={busy !== null}
      actionPressed={side === "sell"}
      onAction={currentView === "shipyard" ? () => {
        setSide((current) => current === "buy" ? "sell" : "buy");
        setCategoryFilter("all");
        setError(null);
      } : undefined}
      secondaryActionIcon={isDockedAtPlanet && hasFabricationModule ? (currentView === "shipyard" ? Anvil : Wrench) : undefined}
      secondaryActionLabel={currentView === "shipyard" ? "Cambiar al Taller de producción" : "Cambiar al Astillero"}
      secondaryActionTitle={currentView === "shipyard" ? "Taller de producción" : "Astillero"}
      secondaryActionDisabled={busy !== null}
      secondaryActionPressed={hasFabricationModule && currentView === "production"}
      onSecondaryAction={isDockedAtPlanet && hasFabricationModule ? () => {
        setView((current) => current === "shipyard" ? "production" : "shipyard");
        setError(null);
      } : undefined}
    />
  );

  if (currentView === "production") {
    return (
      <section className="market-panel market-panel--production">
        {header}
        {hasFabricationModule ? <ProductionWorkshopContent onTransactionComplete={onTransactionComplete} /> : null}
      </section>
    );
  }

  if (loading && !workshop) {
    return (
      <section className="market-panel market-panel--loading">
        {header}
        <ModuleLoadingState message="Consultando astillero…" />
      </section>
    );
  }

  if (!workshop) {
    return (
      <section className="market-panel market-panel--locked">
        {header}
        <p className="market-panel__error" role="alert">{error ?? "No se pudo cargar el Astillero."}</p>
        <button type="button" className="market-panel__secondary-button" onClick={() => void loadWorkshop()}>
          Reintentar
        </button>
      </section>
    );
  }

  const goods: Array<WorkshopGood | SellGood> = side === "buy"
    ? workshop.goods ?? []
    : workshop.sell_goods ?? [];
  const categories: Array<{ id: WorkshopCategory; label: string; icon: typeof Layers }> = [
    { id: "all", label: "Todos los artículos", icon: Layers },
    { id: "fuel", label: "Combustibles", icon: Fuel },
    { id: "ammunition", label: "Munición", icon: Crosshair },
    ...(side === "buy" && workshop.planet.is_galactic_port
      ? [{ id: "modules" as const, label: "Módulos de nave", icon: Wrench }]
      : []),
  ];
  const visibleGoods = goods.filter((good) => {
    if (categoryFilter === "all") return true;
    if (categoryFilter === "modules") return false;
    if (categoryFilter === "fuel") return good.functional_type === "fuel";
    return good.branch === "warfare";
  });
  const visibleModules = side === "buy"
    && workshop.planet.is_galactic_port
    && (categoryFilter === "all" || categoryFilter === "modules")
    ? workshop.modules
    : [];
  const visibleItems = [
    ...visibleGoods.map((good) => ({
      kind: "good" as const,
      good,
      generation: good.generation,
      category: good.category,
      name: good.name,
    })),
    ...visibleModules.map((module) => ({
      kind: "module" as const,
      module,
      generation: module.generation,
      category: module.family,
      name: module.name,
    })),
  ].sort((a, b) =>
    a.generation - b.generation
    || a.category.localeCompare(b.category, "es")
    || a.name.localeCompare(b.name, "es"),
  );

  return (
    <section className="market-panel market-panel--workshop">
      {header}

      <CargoCapacityIndicator
        usedM3={workshop.used_cargo_m3}
        capacityM3={workshop.cargo_capacity_m3}
      />

      <div className="market-panel__filters" role="group" aria-label="Filtrar categorías del Astillero">
        {categories.map((category) => {
          const Icon = category.icon;
          return (
            <button
              type="button"
              key={category.id}
              className={"market-panel__filter" + (categoryFilter === category.id ? " is-active" : "")}
              aria-label={category.label}
              aria-pressed={categoryFilter === category.id}
              title={category.label}
              onClick={() => setCategoryFilter(category.id)}
            >
              <Icon size={19} strokeWidth={1.8} aria-hidden="true" />
            </button>
          );
        })}
      </div>

      {error ? <p className="market-panel__error" role="alert">{error}</p> : null}

      <div className="market-panel__goods">
        {visibleItems.map((item) => {
          if (item.kind === "module") {
            const module = item.module;
            const canAfford = workshop.credits >= module.buy_price_credits;
            const moduleSpace = modulePurchaseSpace(module, workshop);
            const canBuy = canTrade && canAfford && moduleSpace.available && busy === null;
            const moduleDetails = moduleCapacitySummary(module);
            return (
              <article className={"market-good market-good--buy market-module-good " + generationClassName(module.generation)} key={"module:" + module.module_code}>
                <div className="market-good__heading">
                  {module.family === "mdas" ? <Radar size={16} strokeWidth={1.8} aria-hidden="true" /> : null}
                  {module.family === "research" ? <FlaskConical size={16} strokeWidth={1.8} aria-hidden="true" /> : null}
                  {module.family === "fabrication" ? <Anvil size={16} strokeWidth={1.8} aria-hidden="true" /> : null}
                  <h2 className="market-good__name">{module.name}</h2>
                  <button
                    type="button"
                    className="market-good__button market-good__button--buy"
                    disabled={!canBuy}
                    aria-label={"Comprar " + module.name + " por " + module.buy_price_credits + " créditos"}
                    onClick={() => void buyModule(module)}
                  >
                    {busy === module.module_code
                      ? "Comprando…"
                      : <>Comprar · <CreditAmount value={module.buy_price_credits} iconSize={11} /></>}
                  </button>
                </div>
                <p className="market-module-good__description">{module.description}</p>
                <div className="market-module-good__details">
                  {moduleDetails.map((detail) => <span key={detail}>{detail}</span>)}
                </div>
                <div className="market-module-good__footer">
                  <span>{module.tier === "basic" ? "Básico" : module.tier}</span>
                  <span>Instalados: {module.installed_quantity} · En bodega: {module.packaged_quantity}</span>
                </div>
                {moduleSpace.reason ? (
                  <span className="market-module-good__availability">{moduleSpace.reason}</span>
                ) : !canAfford ? (
                  <span className="market-module-good__availability">Créditos insuficientes.</span>
                ) : null}
              </article>
            );
          }

          const good = item.good;
          const maximum = side === "buy"
            ? maxPurchaseQuantity(good as WorkshopGood, workshop)
            : maxSaleQuantity(good as SellGood, workshop);
          const quantity = maximum > 0
            ? Math.min(maximum, Math.max(1, quantities[good.code] ?? 1))
            : 0;
          const unitPrice = side === "buy"
            ? good.buy_price_credits
            : (good as SellGood).sell_price_credits;
          const totalPrice = unitPrice * Math.max(1, quantity);
          const rangeProgress = maximum > 1 ? ((quantity - 1) / (maximum - 1)) * 100 : 0;
          const rangeStyle = { "--market-range-progress": rangeProgress + "%" } as CSSProperties;

          return (
            <article className={"market-good market-good--" + side + " " + generationClassName(good.generation)} key={"good:" + good.code}>
              <div className="market-good__heading">
<h2 className="market-good__name">{good.name}</h2>
                <button
                  type="button"
                  className={"market-good__button market-good__button--" + side}
                  disabled={!canTrade || maximum === 0 || busy !== null || quantity <= 0}
                  aria-label={(side === "buy" ? "Comprar por " : "Vender por ") + totalPrice + " créditos"}
                  onClick={() => void trade(good, quantity)}
                >
                  {busy === good.code
                    ? (side === "buy" ? "Comprando…" : "Vendiendo…")
                    : <>{side === "buy" ? "Comprar" : "Vender"} · <CreditAmount value={totalPrice} iconSize={11} /></>}
                </button>
              </div>
              <label className="market-good__slider">
                <span>
                  <span>Cantidad</span>
                  <strong>{formatGoodQuantity(good, quantity)} / {formatGoodQuantity(good, maximum)}</strong>
                </span>
                <input
                  type="range"
                  min={maximum > 0 ? 1 : 0}
                  max={Math.max(1, maximum)}
                  step="1"
                  value={quantity}
                  aria-valuetext={formatGoodQuantity(good, quantity) + " de " + formatGoodQuantity(good, maximum)}
                  disabled={maximum === 0 || busy !== null}
                  aria-label={(side === "buy" ? "Cantidad a comprar: " : "Cantidad a vender: ") + good.name}
                  style={rangeStyle}
                  onChange={(event) => setQuantities((current) => ({
                    ...current,
                    [good.code]: Number(event.target.value),
                  }))}
                />
              </label>
            </article>
          );
        })}
        {visibleItems.length === 0 && (categoryFilter !== "modules" || workshop.planet.is_galactic_port) ? (
          <p className="market-panel__empty">
            {categoryFilter === "modules"
              ? "No hay módulos disponibles en este Astillero."
              : side === "buy"
                ? categoryFilter === "fuel" ? "No hay combustibles disponibles." : "No hay munición disponible."
                : "No tienes bienes disponibles para vender en esta categoría."}
          </p>
        ) : null}
      </div>
    </section>
  );
}
