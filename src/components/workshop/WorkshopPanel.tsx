import { useCallback, useEffect, useRef, useState, type CSSProperties } from "react";
import { Anvil, Crosshair, FlaskConical, Fuel, Layers, Radar, TagPlus, TagX, Wrench } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { ModuleHeader } from "../ModuleHeader";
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
type FabricationTeamMember = {
  id: string;
  personal_name: string;
  level: number;
  position: number;
  time_contribution_percent?: number;
  resource_contribution_percent?: number;
};
type FabricationRecipe = {
  recipe_code: string;
  output_good_code: string;
  output_name: string;
  output_quantity: number;
  output_quantity_unit: string;
  output_reference_price_credits: number;
  description: string;
  unlocked: boolean;
  specialist_name: string | null;
  team_class_code: string | null;
  team_size: number;
  team_highest_level: number | null;
  team_lowest_level: number | null;
  team_level_gap: number;
  time_reduction_percent: number;
  resource_reduction_percent: number;
  team_members: FabricationTeamMember[];
  seconds_per_unit: number;
  ingredients: FabricationIngredient[];
  max_batches: number;
};
type FabricationJob = {
  job_id: string;
  recipe_code: string;
  output_name: string;
  total_units: number;
  produced_units: number;
  remaining_units: number;
  output_quantity: number;
  output_quantity_unit: string;
  seconds_per_unit: number;
  started_at: string;
  next_unit_at: string;
  team_class_code: string | null;
  team_size: number;
  team_highest_level: number | null;
  team_lowest_level: number | null;
  team_level_gap: number;
  time_reduction_percent: number;
  resource_reduction_percent: number;
  team_members: FabricationTeamMember[];
};
type FabricationPayload = {
  recipes: FabricationRecipe[];
  active_job: FabricationJob | null;
  server_now: string;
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

function crewClassLabel(classCode: string | null): string {
  const labels: Record<string, string> = {
    agriculture: "agricultura",
    warfare: "guerra",
    defense: "defensa",
    science: "ciencia",
    engineering: "ingeniería",
  };
  return classCode ? labels[classCode] ?? classCode.replaceAll("_", " ") : "profesión";
}

function crewGenerationLabel(level: number): string {
  const roman = ["", "I", "II", "III", "IV", "V", "VI"];
  return "G" + (roman[level] ?? String(level));
}

function formatPercent(value: number): string {
  return Number(value ?? 0).toLocaleString("es-ES", {
    maximumFractionDigits: 2,
  });
}

function teamMemberContributionSummary(members: FabricationTeamMember[]): string {
  return (members ?? [])
    .map((member) => {
      const time = Number(member.time_contribution_percent ?? 0);
      const resources = Number(member.resource_contribution_percent ?? 0);
      const contribution = time > 0 || resources > 0
        ? "−" + formatPercent(time) + "% tiempo / −" + formatPercent(resources) + "% recursos"
        : "base";
      return member.personal_name + " · " + crewGenerationLabel(member.level) + " · " + contribution;
    })
    .join(" | ");
}

function teamLevelGapLabel(
  teamSize: number,
  highestLevel: number | null,
  lowestLevel: number | null,
  gap: number,
): string | null {
  if (teamSize <= 2 || highestLevel === null || lowestLevel === null) return null;
  return "Brecha de nivel: " + crewGenerationLabel(highestLevel)
    + "–" + crewGenerationLabel(lowestLevel)
    + " · " + gap + (gap === 1 ? " generación" : " generaciones");
}

function quantityUnitLabel(unit: string): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  return "U";
}

function formatGoodQuantity(good: WorkshopGood | SellGood, quantity: number): string {
  return quantity.toLocaleString("es-ES") + " " + quantityUnitLabel(good.quantity_unit);
}


function fabricationErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";
  if (message.includes("FABRICATION_RECIPE_NOT_UNLOCKED")) return "La receta requiere un equipo de la profesión correspondiente con ese conocimiento a bordo.";
  if (message.includes("INSUFFICIENT_RECIPE_INGREDIENT")) return "No hay suficientes ingredientes en la bodega o en los tanques de reserva.";
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "No hay espacio libre suficiente en la bodega.";
  if (message.includes("FABRICATION_MODULE_NOT_INSTALLED")) return "El Taller de fabricación no está instalado.";
  return backendErrorMessage(error, "No se pudo completar la fabricación.");
}

function moduleCapacitySummary(module: WorkshopModule): string[] {
  const details = [
    format(module.physical_volume_m3) + " m³ instalados",
    format(module.packaged_volume_m3) + " m³ embalados",
  ];
  if (module.cargo_capacity_m3 > 0) details.push(format(module.cargo_capacity_m3) + " m³ de bodega");
  if (module.fuel_capacity > 0) details.push(format(module.fuel_capacity) + " L de combustible");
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
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [busy, setBusy] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [serverOffsetMs, setServerOffsetMs] = useState(0);
  const [clockNow, setClockNow] = useState(() => Date.now());
  const lastJobProgressRef = useRef<{ jobId: string; producedUnits: number } | null>(null);

  const refresh = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const { data, error: rpcError } = await supabase.rpc("get_ship_fabrication");
      if (rpcError) throw rpcError;
      const payload = data as unknown as FabricationPayload;
      const localNow = Date.now();
      const serverTime = Date.parse(payload.server_now);
      if (Number.isFinite(serverTime)) setServerOffsetMs(serverTime - localNow);
      setClockNow(localNow);
      setFabrication(payload);
    } catch (rpcError) {
      setError(fabricationErrorMessage(rpcError));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { void refresh(); }, [refresh]);

  const activeJob = fabrication?.active_job ?? null;
  const activeJobId = activeJob?.job_id ?? null;

  useEffect(() => {
    if (!activeJobId) return;
    const clockTimer = window.setInterval(() => setClockNow(Date.now()), 200);
    const refreshTimer = window.setInterval(() => void refresh(), 1000);
    return () => {
      window.clearInterval(clockTimer);
      window.clearInterval(refreshTimer);
    };
  }, [activeJobId, refresh]);

  useEffect(() => {
    const previous = lastJobProgressRef.current;
    if (activeJob) {
      if (
        previous
        && previous.jobId === activeJob.job_id
        && activeJob.produced_units > previous.producedUnits
      ) {
        onTransactionComplete();
      }
      lastJobProgressRef.current = {
        jobId: activeJob.job_id,
        producedUnits: activeJob.produced_units,
      };
    } else if (previous) {
      lastJobProgressRef.current = null;
      onTransactionComplete();
    }
  }, [activeJob?.job_id, activeJob?.produced_units, onTransactionComplete]);

  async function manufacture(recipe: FabricationRecipe, quantity: number) {
    if (
      busy
      || activeJob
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

  const remainingMs = activeJob
    ? Math.max(0, Date.parse(activeJob.next_unit_at) - (clockNow + serverOffsetMs))
    : 0;
  const unitProgress = activeJob
    ? Math.max(0, Math.min(100, (1 - remainingMs / (activeJob.seconds_per_unit * 1000)) * 100))
    : 0;
  const remainingSeconds = Math.ceil(remainingMs / 1000);

  return (
    <section className="ship-loadout__section ship-loadout__crafting">
      <div className="ship-loadout__section-head">
        <div><p className="ship-loadout__eyebrow">Fabricación</p><h3>Mesa de creación</h3></div>
        <Anvil size={19} strokeWidth={1.7} aria-hidden="true" />
      </div>
      {error ? <p className="fabrication-workshop__error" role="alert">{error}</p> : null}
      {loading && !fabrication ? (
        <p className="fabrication-workshop__state">Consultando recetas y reservas…</p>
      ) : null}

      {activeJob ? (
        <div className="fabrication-job" aria-live="polite">
          <div className="fabrication-job__heading">
            <div>
              <span className="fabrication-job__eyebrow">Fabricación en curso</span>
              <strong>{activeJob.output_name}</strong>
            </div>
            <span className="fabrication-job__rate">{format(activeJob.seconds_per_unit)} s / unidad</span>
          </div>
          <div className="fabrication-job__team">
            <strong>
              {activeJob.team_size > 1
                ? "Equipo de " + crewClassLabel(activeJob.team_class_code) + " · " + activeJob.team_size
                : "Especialista · " + (activeJob.team_members?.[0]?.personal_name ?? "Tripulante")}
            </strong>
            <span>{teamMemberContributionSummary(activeJob.team_members ?? [])}</span>
            {teamLevelGapLabel(
              activeJob.team_size,
              activeJob.team_highest_level,
              activeJob.team_lowest_level,
              activeJob.team_level_gap,
            ) ? (
              <span>{teamLevelGapLabel(
                activeJob.team_size,
                activeJob.team_highest_level,
                activeJob.team_lowest_level,
                activeJob.team_level_gap,
              )}</span>
            ) : null}
            {activeJob.team_size > 1 ? (
              <span>
                −{formatPercent(activeJob.time_reduction_percent)}% tiempo
                {" · "}−{formatPercent(activeJob.resource_reduction_percent)}% recursos
              </span>
            ) : null}
          </div>
          <div className="fabrication-job__quantity">
            <strong>
              {format(activeJob.produced_units * activeJob.output_quantity)}
              {" / "}
              {format(activeJob.total_units * activeJob.output_quantity)}
              {" "}{quantityUnitLabel(activeJob.output_quantity_unit)}
            </strong>
            <span>
              {remainingMs <= 0
                ? "Entregando unidad…"
                : "Siguiente unidad en " + remainingSeconds + " s"}
            </span>
          </div>
          <div
            className="fabrication-job__track"
            role="progressbar"
            aria-label={"Progreso de fabricación de " + activeJob.output_name}
            aria-valuemin={0}
            aria-valuemax={100}
            aria-valuenow={Math.round(unitProgress)}
          >
            <span style={{ width: unitProgress + "%" }} />
          </div>
          <p className="fabrication-job__remaining">
            {activeJob.remaining_units}
            {" "}{activeJob.remaining_units === 1 ? "unidad pendiente" : "unidades pendientes"}
          </p>
        </div>
      ) : null}

      {fabrication ? (
        <div className="fabrication-workshop__recipes">
          {fabrication.recipes.map((recipe) => {
            const maximum = Math.max(0, recipe.max_batches);
            const quantity = maximum
              ? Math.min(maximum, Math.max(1, quantities[recipe.recipe_code] ?? 1))
              : 0;
            const progress = maximum > 1 ? ((quantity - 1) / (maximum - 1)) * 100 : 0;
            const rangeStyle = { "--fabrication-range-progress": progress + "%" } as CSSProperties;
            return (
              <article className="fabrication-recipe" key={recipe.recipe_code}>
                <div className="fabrication-recipe__heading">
                  <div className="fabrication-recipe__identity">
                    <h4>{recipe.output_name}</h4>
                    {recipe.unlocked ? (
                      <div className="fabrication-recipe__team">
                        <strong>
                          {recipe.team_size > 1
                            ? "Equipo de " + crewClassLabel(recipe.team_class_code) + " · " + recipe.team_size
                            : "Especialista · " + (recipe.specialist_name ?? "Tripulante")}
                        </strong>
                        <span>{teamMemberContributionSummary(recipe.team_members ?? [])}</span>
                        {teamLevelGapLabel(
                          recipe.team_size,
                          recipe.team_highest_level,
                          recipe.team_lowest_level,
                          recipe.team_level_gap,
                        ) ? (
                          <span>{teamLevelGapLabel(
                            recipe.team_size,
                            recipe.team_highest_level,
                            recipe.team_lowest_level,
                            recipe.team_level_gap,
                          )}</span>
                        ) : null}
                        {recipe.team_size > 1 ? (
                          <span>
                            −{formatPercent(recipe.time_reduction_percent)}% tiempo
                            {" · "}−{formatPercent(recipe.resource_reduction_percent)}% recursos
                          </span>
                        ) : null}
                      </div>
                    ) : (
                      <span>Conocimiento no disponible a bordo</span>
                    )}
                  </div>
                  <div className="fabrication-recipe__yield">
                    <strong>{format(recipe.output_quantity)} {quantityUnitLabel(recipe.output_quantity_unit)}</strong>
                    <span>
                      Precio / {quantityUnitLabel(recipe.output_quantity_unit)}
                      {" "}<CreditAmount value={recipe.output_reference_price_credits} iconSize={10} />
                    </span>
                  </div>
                </div>
                <p className="fabrication-recipe__description">{recipe.description}</p>
                <p className="fabrication-recipe__time">
                  Tiempo de fabricación: {format(recipe.seconds_per_unit)} s por unidad.
                </p>
                <div className="fabrication-recipe__ingredients">
                  {recipe.ingredients.map((ingredient) => (
                    <div className="fabrication-ingredient" key={ingredient.good_code}>
                      <div className="fabrication-ingredient__main">
                        <strong>{ingredient.name}</strong>
                        <span>{ingredient.storage_source === "cargo" ? "Bodega" : "Tanque de reserva"}</span>
                      </div>
                      <div className="fabrication-ingredient__amount">
                        <strong>
                          {format(ingredient.quantity_required * Math.max(1, quantity))}
                          {" "}{quantityUnitLabel(ingredient.quantity_unit)}
                        </strong>
                        <span>
                          {format(ingredient.available_quantity)}
                          {" "}{quantityUnitLabel(ingredient.quantity_unit)} disponibles
                        </span>
                      </div>
                    </div>
                  ))}
                </div>
                <div className="fabrication-recipe__controls">
                  <label className="fabrication-recipe__slider">
                    <span><span>Unidades</span><strong>{quantity} / {maximum}</strong></span>
                    <input
                      type="range"
                      min={maximum ? 1 : 0}
                      max={Math.max(1, maximum)}
                      step="1"
                      value={quantity}
                      disabled={!recipe.unlocked || maximum <= 1 || busy !== null || activeJob !== null}
                      aria-label={"Unidades de fabricación: " + recipe.output_name}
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
                    disabled={!recipe.unlocked || maximum === 0 || busy !== null || activeJob !== null || quantity === 0}
                    onClick={() => void manufacture(recipe, quantity)}
                  >
                    {busy === recipe.recipe_code
                      ? "Iniciando…"
                      : activeJob
                        ? "En fabricación"
                        : "Crear ×" + quantity}
                  </button>
                </div>
              </article>
            );
          })}
        </div>
      ) : null}
      {!loading && !fabrication && !error ? (
        <p className="fabrication-workshop__state">No hay recetas disponibles.</p>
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
  const [loading, setLoading] = useState(false);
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
        <span className="loading-label">Consultando Astillero…</span>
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
