import { useCallback, useEffect, useRef, useState, type CSSProperties } from "react";
import {
  ArrowDownToLine,
  ArrowUpFromLine,
  Cog,
  FlaskConical,
  Leaf,
  Layers,
  Mountain,
  Package,
  Store,
  TagPlus,
  TagX,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { ModuleHeader } from "../ModuleHeader";
import { CreditAmount } from "../CreditAmount";

type TradeSide = "buy" | "sell";
type MarketGood = {
  code: string;
  name: string;
  branch: string;
  cargo_volume_m3: number;
  buy_price_credits: number;
  sell_price_credits: number;
  inventory_quantity: number;
};
type MarketState = {
  credits: number;
  cargo_capacity_m3: number;
  used_cargo_m3: number;
  free_cargo_m3: number;
  planet: { name: string };
  goods: MarketGood[];
  sell_goods: MarketGood[];
};
type TradeResult = { total_credits: number };

const volumeFormat = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 2 });
const volume = (value: number) => volumeFormat.format(value);

const branchLabels: Record<string, string> = {
  agriculture: "Agricultura",
  mining: "Minería",
  engineering: "Ingeniería",
  science: "Ciencia",
};

function MarketBranchIcon({ branch, size = 14 }: { branch: string; size?: number }) {
  if (branch === "agriculture") return <Leaf size={size} />;
  if (branch === "mining") return <Mountain size={size} />;
  if (branch === "engineering") return <Cog size={size} />;
  if (branch === "science") return <FlaskConical size={size} />;
  return <Package size={size} />;
}

function marketErrorMessage(error: unknown): string {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";
  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) return "La nave debe estar acoplada a un planeta para comerciar.";
  if (message.includes("INSUFFICIENT_CREDITS")) return "No tienes créditos suficientes.";
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "La bodega no dispone de espacio suficiente.";
  if (message.includes("INSUFFICIENT_GOOD_INVENTORY")) return "No tienes esa cantidad disponible en la bodega.";
  if (message.includes("INVALID_QUANTITY")) return "Introduce una cantidad válida.";
  if (message.includes("GOOD_SOLD_AT_WORKSHOP")) return "Este artículo se comercializa en el taller.";
  if (message.includes("SHIP_NOT_FOUND")) return "No se encontró una nave asociada a esta cuenta.";
  return backendErrorMessage(error, "No se pudo completar la operación. Vuelve a intentarlo.");
}

function maxBuyQuantity(good: MarketGood, market: MarketState): number {
  const byCredits = Math.floor(market.credits / good.buy_price_credits);
  const byCargo = Math.floor((market.free_cargo_m3 + 0.000001) / good.cargo_volume_m3);
  return Math.max(0, Math.min(10_000_000, byCredits, byCargo));
}

export function MarketPanel({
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
  const [market, setMarket] = useState<MarketState | null>(null);
  const [side, setSide] = useState<TradeSide>("buy");
  const [categoryFilter, setCategoryFilter] = useState("all");
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [loading, setLoading] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<{ message: string; totalCredits: number } | null>(null);
  const filterViewportRef = useRef<HTMLDivElement>(null);

  const loadMarket = useCallback(async () => {
    if (!canTrade) {
      setMarket(null);
      setLoading(false);
      setError(null);
      return;
    }
    setLoading(true);
    setError(null);
    const { data, error: loadError } = await supabase.rpc("get_planet_market");
    if (loadError) {
      setMarket(null);
      setError(marketErrorMessage(loadError));
    } else {
      setMarket(data as unknown as MarketState);
    }
    setLoading(false);
  }, [canTrade]);

  useEffect(() => { void loadMarket(); }, [loadMarket]);

  async function handleTrade(good: MarketGood, quantity: number) {
    if (!Number.isSafeInteger(quantity) || quantity <= 0) return;
    setBusy(good.code);
    setError(null);
    setNotice(null);
    const request = side === "buy"
      ? supabase.rpc("buy_market_good", { p_good_code: good.code, p_quantity: quantity })
      : supabase.rpc("sell_market_good", { p_good_code: good.code, p_quantity: quantity });
    const { data, error: tradeError } = await request;
    if (tradeError) {
      setError(marketErrorMessage(tradeError));
      setBusy(null);
      return;
    }
    const result = data as unknown as TradeResult;
    setNotice({
      message: (side === "buy" ? "Compra" : "Venta") + " registrada · " + quantity + " " + good.name,
      totalCredits: result.total_credits,
    });
    await loadMarket();
    onTransactionComplete();
    setBusy(null);
  }

  if (!canTrade) {
    return (
      <section className="market-panel market-panel--locked">
        <ModuleHeader
          title="Mercado"
          titleIcon={Store}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <div className="market-panel__locked-mark"><Store size={21} /></div>
        <p>Disponible cuando la nave está acoplada a un planeta y no tiene un embarque activo.</p>
      </section>
    );
  }
  if (loading && !market) {
    return (
      <section className="market-panel market-panel--loading">
        <ModuleHeader
          title="Mercado"
          titleIcon={Store}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <span className="loading-label">Consultando mercado…</span>
      </section>
    );
  }
  if (!market) {
    return (
      <section className="market-panel market-panel--locked">
        <ModuleHeader
          title="Mercado"
          titleIcon={Store}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <Store size={22} />
        <p className="market-panel__error" role="alert">{error ?? "No se pudo cargar el mercado."}</p>
        <button type="button" className="market-panel__secondary-button" onClick={() => void loadMarket()}>Reintentar</button>
      </section>
    );
  }

  const marketGoods = side === "buy" ? market.goods : market.sell_goods;
  const availableBranches = Array.from(new Set(marketGoods.map((good) => good.branch)));
  const visibleGoods = marketGoods.filter((good) =>
    (side === "buy" || good.inventory_quantity > 0) &&
    (categoryFilter === "all" || good.branch === categoryFilter),
  );
  const TitleIcon = side === "buy" ? TagPlus : TagX;
  const ActionIcon = side === "buy" ? TagX : TagPlus;

  return (
    <section className="market-panel">
      <ModuleHeader
        title={side === "buy" ? "Comprar" : "Vender"}
        titleIcon={TitleIcon}
        planetName={market.planet.name || planetName}
        systemCoordinate={systemCoordinate}
        actionIcon={ActionIcon}
        actionLabel={side === "buy" ? "Cambiar a vender" : "Cambiar a comprar"}
        actionTitle={side === "buy" ? "Vender bienes de la bodega" : "Comprar bienes del mercado"}
        actionDisabled={busy !== null}
        actionPressed={side === "sell"}
        onAction={() => {
          setSide((current) => current === "buy" ? "sell" : "buy");
          setCategoryFilter("all");
          filterViewportRef.current?.scrollTo({ left: 0 });
          setError(null);
          setNotice(null);
        }}
      />

      <div className="market-panel__fixed-stats">
        <div className="market-panel__fixed-stat"><strong><CreditAmount value={market.credits} iconSize={14} /></strong></div>
        <div className="market-panel__fixed-stat"><Package size={14} /><strong>{volume(market.used_cargo_m3)} / {volume(market.cargo_capacity_m3)} m³</strong></div>
      </div>

      <div
        ref={filterViewportRef}
        className="market-panel__filters"
        role="group"
        aria-label={`Categoría seleccionada: ${categoryFilter === "all" ? "Todos los bienes" : branchLabels[categoryFilter] ?? categoryFilter}. Desliza horizontalmente para cambiar.`}
        onScroll={(event) => {
          const container = event.currentTarget;
          const center = container.scrollLeft + container.clientWidth / 2;
          const items = Array.from(
            container.querySelectorAll<HTMLElement>("[data-market-category]"),
          );
          let nearestCategory = categoryFilter;
          let nearestDistance = Number.POSITIVE_INFINITY;

          for (const item of items) {
            const itemCenter = item.offsetLeft + item.offsetWidth / 2;
            const distance = Math.abs(itemCenter - center);
            if (distance < nearestDistance) {
              nearestDistance = distance;
              nearestCategory = item.dataset.marketCategory ?? categoryFilter;
            }
          }

          setCategoryFilter((current) => current === nearestCategory ? current : nearestCategory);
        }}
      >
        <span
          className={"market-panel__filter" + (categoryFilter === "all" ? " is-active" : "")}
          data-market-category="all"
          role="img"
          aria-label="Todos los bienes"
          aria-current={categoryFilter === "all" ? "true" : undefined}
        >
          <Layers size={19} strokeWidth={1.8} />
        </span>
        {availableBranches.map((branch) => (
          <span
            className={"market-panel__filter" + (categoryFilter === branch ? " is-active" : "")}
            key={branch}
            data-market-category={branch}
            role="img"
            aria-label={branchLabels[branch] ?? branch}
            aria-current={categoryFilter === branch ? "true" : undefined}
          >
            <MarketBranchIcon branch={branch} size={19} />
          </span>
        ))}
      </div>

      {error ? <p className="market-panel__error" role="alert">{error}</p> : null}
      {notice ? <p className="market-panel__notice" role="status">{notice.message} · <CreditAmount value={notice.totalCredits} iconSize={10} /></p> : null}

      <div className="market-panel__goods">
        {visibleGoods.map((good) => {
          const WatermarkIcon =
            good.branch === "agriculture" ? Leaf
              : good.branch === "mining" ? Mountain
                : good.branch === "engineering" ? Cog
                  : FlaskConical;
          const unitPrice = side === "buy" ? good.buy_price_credits : good.sell_price_credits;
          const maximum = side === "buy"
            ? maxBuyQuantity(good, market)
            : Math.max(0, good.inventory_quantity);
          const quantity = maximum === 0
            ? 0
            : Math.min(maximum, Math.max(1, quantities[good.code] ?? 1));
          const totalPrice = unitPrice * quantity;
          const totalVolume = good.cargo_volume_m3 * quantity;
          const rangeProgress = maximum > 1 ? ((quantity - 1) / (maximum - 1)) * 100 : 0;
          const rangeStyle = { "--market-range-progress": `${rangeProgress}%` } as CSSProperties;
          const busyThisGood = busy === good.code;

          return (
            <article className={"market-good market-good--" + side} key={good.code}>
              <div className="market-good__watermark-layer" aria-hidden="true">
                <WatermarkIcon className="market-good__watermark" size={54} strokeWidth={1.4} />
              </div>
              <h2 className="market-good__name">{good.name}</h2>
              <div className="market-good__details">
                <div>
                  <span>Precio unitario / total</span>
                  <strong><CreditAmount value={unitPrice} iconSize={9} /> / <CreditAmount value={totalPrice} iconSize={9} /></strong>
                </div>
                <div>
                  <span>Volumen unitario / total</span>
                  <strong>{volume(good.cargo_volume_m3)} / {volume(totalVolume)} m³</strong>
                </div>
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
                    aria-label={(side === "buy" ? "Cantidad a comprar: " : "Cantidad a vender: ") + good.name}
                    style={rangeStyle}
                    onChange={(event) => setQuantities((current) => ({
                      ...current,
                      [good.code]: Number(event.target.value),
                    }))}
                  />
                </label>
                <button
                  type="button"
                  className={"market-good__button market-good__button--" + side}
                  disabled={maximum === 0 || busy !== null || quantity <= 0}
                  onClick={() => void handleTrade(good, quantity)}
                >
                  {side === "buy" ? <ArrowDownToLine size={14} /> : <ArrowUpFromLine size={14} />}
                  {busyThisGood ? (side === "buy" ? "Comprando…" : "Vendiendo…") : (side === "buy" ? "Comprar" : "Vender")}
                </button>
              </div>
            </article>
          );
        })}
        {visibleGoods.length === 0 ? (
          <p className="market-panel__empty">
            {side === "buy" ? "No hay bienes disponibles en este mercado." : "No tienes bienes de mercado en la bodega."}
          </p>
        ) : null}
      </div>
    </section>
  );
}
