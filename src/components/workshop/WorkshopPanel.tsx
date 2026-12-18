import { useCallback, useEffect, useState, type CSSProperties } from "react";
import { Coins, Crosshair, Fuel, Package, ShoppingCart, Wrench } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { ModuleHeader } from "../ModuleHeader";

type WorkshopGood = {
  code: string;
  name: string;
  branch: string;
  functional_type: string;
  fuel_type: string | null;
  fuel_units_per_item: number | null;
  cargo_volume_m3: number;
  buy_price_credits: number;
  inventory_quantity: number;
};

type WorkshopState = {
  credits: number;
  cargo_capacity_m3: number;
  used_cargo_m3: number;
  free_cargo_m3: number;
  planet: { name: string };
  goods: WorkshopGood[];
};

type PurchaseResult = {
  total_credits: number;
};

const numberFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 2 });
const format = (value: number) => numberFormat.format(value);

function maxPurchaseQuantity(good: WorkshopGood, workshop: WorkshopState): number {
  if (good.cargo_volume_m3 <= 0 || good.buy_price_credits <= 0) return 0;
  const byCredits = Math.floor(workshop.credits / good.buy_price_credits);
  const byCargo = Math.floor((workshop.free_cargo_m3 + 0.000001) / good.cargo_volume_m3);
  return Math.max(0, Math.min(10_000_000, byCredits, byCargo));
}

function workshopErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";

  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) return "La nave debe estar acoplada a un planeta para utilizar el taller.";
  if (message.includes("INSUFFICIENT_CREDITS")) return "No tienes créditos suficientes.";
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "La bodega no dispone de espacio suficiente.";
  if (message.includes("INVALID_QUANTITY")) return "Introduce una cantidad válida.";
  if (message.includes("GOOD_NOT_AVAILABLE_AT_WORKSHOP")) return "Este artículo no se comercializa en el taller.";
  if (message.includes("BANK_TREASURY_NOT_FOUND")) return "No se encontró la tesorería del sistema.";
  return backendErrorMessage(error, "No se pudo completar la compra. Vuelve a intentarlo.");
}

export function WorkshopPanel({
  canTrade,
  planetName,
  systemCoordinate,
  onTransactionComplete,
}: {
  canTrade: boolean;
  planetName: string;
  systemCoordinate: string;
  onTransactionComplete: () => void;
}) {
  const [workshop, setWorkshop] = useState<WorkshopState | null>(null);
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [loading, setLoading] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const loadWorkshop = useCallback(async () => {
    if (!canTrade) {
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
  }, [canTrade]);

  useEffect(() => {
    void loadWorkshop();
  }, [loadWorkshop]);

  async function buy(good: WorkshopGood, quantity: number) {
    if (!Number.isSafeInteger(quantity) || quantity <= 0 || busy !== null) return;

    setBusy(good.code);
    setError(null);
    setNotice(null);

    const { data, error: purchaseError } = await supabase.rpc("buy_workshop_good", {
      p_good_code: good.code,
      p_quantity: quantity,
    });

    if (purchaseError) {
      setError(workshopErrorMessage(purchaseError));
      setBusy(null);
      return;
    }

    const result = data as unknown as PurchaseResult;
    setNotice(
      "Compra registrada · " + quantity + " " + good.name
      + " · " + format(result.total_credits) + " cr.",
    );
    await loadWorkshop();
    onTransactionComplete();
    setBusy(null);
  }

  if (!canTrade) {
    return (
      <section className="market-panel market-panel--locked">
        <ModuleHeader
          title="Taller"
          titleIcon={Wrench}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <div className="market-panel__locked-mark"><Wrench size={21} /></div>
        <p>Disponible cuando la nave está acoplada a un planeta y no tiene un embarque activo.</p>
      </section>
    );
  }

  if (loading && !workshop) {
    return (
      <section className="market-panel market-panel--loading">
        <ModuleHeader
          title="Taller"
          titleIcon={Wrench}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <span className="loading-label">Consultando taller…</span>
      </section>
    );
  }

  if (!workshop) {
    return (
      <section className="market-panel market-panel--locked">
        <ModuleHeader
          title="Taller"
          titleIcon={Wrench}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <p className="market-panel__error" role="alert">{error ?? "No se pudo cargar el taller."}</p>
        <button type="button" className="market-panel__secondary-button" onClick={() => void loadWorkshop()}>
          Reintentar
        </button>
      </section>
    );
  }

  return (
    <section className="market-panel market-panel--workshop">
      <ModuleHeader
        title="Taller"
        titleIcon={Wrench}
        planetName={workshop.planet.name || planetName}
        systemCoordinate={systemCoordinate}
      />

      <div className="market-panel__fixed-stats">
        <div className="market-panel__fixed-stat">
          <Coins size={14} />
          <strong>{format(workshop.credits)} cr.</strong>
        </div>
        <div className="market-panel__fixed-stat">
          <Package size={14} />
          <strong>{format(workshop.used_cargo_m3)} / {format(workshop.cargo_capacity_m3)} m³</strong>
        </div>
      </div>

      {error ? <p className="market-panel__error" role="alert">{error}</p> : null}
      {notice ? <p className="market-panel__notice" role="status">{notice}</p> : null}

      <div className="market-panel__goods">
        {workshop.goods.map((good) => {
          const isFuel = good.functional_type === "fuel";
          const Icon = isFuel ? Fuel : Crosshair;
          const maximum = maxPurchaseQuantity(good, workshop);
          const quantity = maximum > 0
            ? Math.min(maximum, Math.max(1, quantities[good.code] ?? 1))
            : 0;
          const totalPrice = good.buy_price_credits * quantity;
          const totalVolume = good.cargo_volume_m3 * quantity;
          const rangeProgress = maximum > 1 ? ((quantity - 1) / (maximum - 1)) * 100 : 0;
          const rangeStyle = { "--market-range-progress": rangeProgress + "%" } as CSSProperties;
          const tag = isFuel ? "Combustible" : good.branch === "warfare" ? "Munición" : "Equipo";

          return (
            <article className="market-good market-good--buy" key={good.code}>
              <div className="market-good__watermark-layer" aria-hidden="true">
                <Icon className="market-good__watermark" size={54} strokeWidth={1.4} />
              </div>
              <h2 className="market-good__name">{good.name}</h2>
              <div className="market-good__details">
                <div>
                  <span>Precio unitario / total</span>
                  <strong>{format(good.buy_price_credits)} / {format(totalPrice)} cr.</strong>
                </div>
                <div>
                  <span>Volumen unitario / total</span>
                  <strong>{format(good.cargo_volume_m3)} / {format(totalVolume)} m³</strong>
                </div>
              </div>
              <div className="market-good__details">
                <div>
                  <span>Tipo</span>
                  <strong>{tag}</strong>
                </div>
                {isFuel && good.fuel_units_per_item !== null ? (
                  <div>
                    <span>Rendimiento</span>
                    <strong>{format(good.fuel_units_per_item)} UN / paquete</strong>
                  </div>
                ) : null}
              </div>
              <div className="market-good__trade">
                <label className="market-good__slider">
                  <span>
                    <span>Cantidad</span>
                    <strong>{quantity} / {maximum}</strong>
                  </span>
                  <input
                    type="range"
                    min={maximum > 0 ? 1 : 0}
                    max={Math.max(1, maximum)}
                    step="1"
                    value={quantity}
                    aria-valuetext={quantity + " de " + maximum + " unidades"}
                    disabled={maximum === 0 || busy !== null}
                    aria-label={"Cantidad a comprar: " + good.name}
                    style={rangeStyle}
                    onChange={(event) => setQuantities((current) => ({
                      ...current,
                      [good.code]: Number(event.target.value),
                    }))}
                  />
                </label>
                <button
                  type="button"
                  className="market-good__button market-good__button--buy"
                  disabled={maximum === 0 || busy !== null || quantity <= 0}
                  onClick={() => void buy(good, quantity)}
                >
                  <ShoppingCart size={13} />
                  {busy === good.code ? "Comprando…" : "Comprar"}
                </button>
              </div>
            </article>
          );
        })}

        {workshop.goods.length === 0 ? (
          <p className="market-panel__empty">No hay artículos disponibles en este taller.</p>
        ) : null}
      </div>
    </section>
  );
}
