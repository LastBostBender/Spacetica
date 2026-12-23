import { useCallback, useEffect, useState, type CSSProperties } from "react";
import {
  Cog,
  FlaskConical,
  Leaf,
  Layers,
  Package,
  Store,
  TagPlus,
  TagX,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { ModuleHeader } from "../ModuleHeader";
import { ModuleLoadingState } from "../ModuleLoadingState";
import { CreditAmount } from "../CreditAmount";
import { CargoCapacityIndicator } from "../CargoCapacityIndicator";
import { generationClassName } from "../../lib/generation";
import { P2PMarketPanel } from "./P2PMarketPanel";

type TradeSide = "buy" | "sell";
type MarketGood = {
  code: string;
  name: string;
  branch: string;
  category: string;
  quantity_unit: string;
  generation: number;
  cargo_volume_m3: number;
  purchase_capacity_quantity: number;
  buy_price_credits: number;
  sell_price_credits: number;
  inventory_quantity: number;
  functional_type?: string;
  trade_channel?: "market" | "workshop";
};
type MarketState = {
  credits: number;
  cargo_capacity_m3: number;
  used_cargo_m3: number;
  free_cargo_m3: number;
  market_treasury_credits: number;
  planet: { name: string; vocation: string; secondary_vocations: string[] };
  goods: MarketGood[];
  sell_goods: MarketGood[];
};
const branchLabels: Record<string, string> = {
  agriculture: "Agricultura",
  engineering: "Ingeniería",
  science: "Ciencia",
};

function MarketBranchIcon({ branch, size = 14 }: { branch: string; size?: number }) {
  if (branch === "agriculture") return <Leaf size={size} />;
  if (branch === "engineering") return <Cog size={size} />;
  if (branch === "science") return <FlaskConical size={size} />;
  return <Package size={size} />;
}

function quantityUnitLabel(unit: string): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  return "U";
}

function formatGoodQuantity(good: MarketGood, quantity: number): string {
  return quantity.toLocaleString("es-ES") + " " + quantityUnitLabel(good.quantity_unit);
}

function marketErrorMessage(error: unknown): string {
  return backendErrorMessage(error, "No se pudo completar la operación. Vuelve a intentarlo.");
}

function maxBuyQuantity(good: MarketGood, market: MarketState): number {
  if (good.buy_price_credits <= 0) return 0;
  const byCredits = Math.floor(market.credits / good.buy_price_credits);
  const byStorage = Math.floor(Math.max(0, good.purchase_capacity_quantity));
  return Math.max(0, Math.min(10_000_000, byCredits, byStorage));
}

function maxSellQuantity(good: MarketGood, market: MarketState): number {
  if (good.sell_price_credits <= 0) return 0;
  const byInventory = Math.max(0, Math.floor(good.inventory_quantity));
  const byTreasury = Math.max(0, Math.floor(market.market_treasury_credits / good.sell_price_credits));
  return Math.min(10_000_000, byInventory, byTreasury);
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
  const [portWorkshop, setPortWorkshop] = useState<{ goods?: MarketGood[] } | null>(null);
  const [portWorkshopLoading, setPortWorkshopLoading] = useState(false);
  const [marketMode, setMarketMode] = useState<"npc" | "p2p">("npc");
  const [side, setSide] = useState<TradeSide>("buy");
  const [categoryFilter, setCategoryFilter] = useState("all");
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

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

  useEffect(() => {
    if (!market || market.planet.vocation !== "neutral") {
      setPortWorkshop(null);
      setPortWorkshopLoading(false);
      return;
    }
    let active = true;
    setSide("buy");
    setPortWorkshopLoading(true);
    void supabase.rpc("get_planet_workshop").then(({ data, error: workshopError }) => {
      if (!active) return;
      if (workshopError) {
        setPortWorkshop(null);
        setError(marketErrorMessage(workshopError));
      } else {
        setPortWorkshop(data as unknown as { goods?: MarketGood[] });
      }
      setPortWorkshopLoading(false);
    });
    return () => { active = false; };
  }, [market]);

  useEffect(() => {
    if (!market || categoryFilter === "all") return;
    const currentGoods = side === "buy" ? market.goods : (market.sell_goods ?? []);
    if (!currentGoods.some((good) => good.branch === categoryFilter)) {
      setCategoryFilter("all");
    }
  }, [market, side, categoryFilter]);

  async function handleTrade(good: MarketGood, quantity: number) {
    if (!Number.isSafeInteger(quantity) || quantity <= 0) return;
    setBusy(good.code);
    setError(null);
    const request = good.trade_channel === "workshop"
      ? supabase.rpc("buy_workshop_good", { p_good_code: good.code, p_quantity: quantity })
      : side === "buy"
        ? supabase.rpc("buy_market_good", { p_good_code: good.code, p_quantity: quantity })
        : supabase.rpc("sell_market_good", { p_good_code: good.code, p_quantity: quantity });
    const { error: tradeError } = await request;
    if (tradeError) {
      setError(marketErrorMessage(tradeError));
      setBusy(null);
      return;
    }
    setQuantities((current) => ({ ...current, [good.code]: 1 }));
    await loadMarket();
    onTransactionComplete();
    setBusy(null);
  }

  if (marketMode === "p2p") {
    return (
      <P2PMarketPanel
        planetName={planetName}
        systemCoordinate={systemCoordinate}
        onTransactionComplete={onTransactionComplete}
        onBackToNpc={() => setMarketMode("npc")}
      />
    );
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
        <div className="market-mode-switch">
          <button type="button" className="is-active" aria-current="page">Mercado NPC</button>
          <button type="button" onClick={() => setMarketMode("p2p")}>Jugadores · P2P</button>
        </div>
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
        <ModuleLoadingState message="Consultando mercado…" />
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

  // NPC eligibility and effective prices are supplied by the backend.
  const isPortSupplyMarket = market.planet.vocation === "neutral";
  if (isPortSupplyMarket && portWorkshopLoading) {
    return (
      <section className="market-panel market-panel--loading">
        <ModuleHeader title="Suministros del planeta-puerto" titleIcon={Store} planetName={market.planet.name || planetName} systemCoordinate={systemCoordinate} />
        <ModuleLoadingState message="Consultando suministros del puerto…" />
      </section>
    );
  }
  const marketGoods = isPortSupplyMarket
    ? [
        ...market.goods.map((good) => ({ ...good, trade_channel: "market" as const })),
        ...(portWorkshop?.goods ?? [])
          .filter((good) => good.functional_type === "fuel")
          .map((good) => ({ ...good, trade_channel: "workshop" as const })),
      ]
    : (side === "buy" ? market.goods : (market.sell_goods ?? []));
  const availableBranches = Array.from(new Set(marketGoods.map((good) => good.branch)));
  const visibleGoods = marketGoods
    .filter((good) =>
      (side === "buy" || good.inventory_quantity > 0) &&
      (categoryFilter === "all" || good.branch === categoryFilter),
    )
    .sort((a, b) =>
      a.generation - b.generation
      || a.category.localeCompare(b.category, "es")
      || a.name.localeCompare(b.name, "es"),
    );
  const ActionIcon = side === "buy" ? TagX : TagPlus;

  return (
    <section className="market-panel">
      <ModuleHeader
        title={isPortSupplyMarket ? "Suministros del planeta-puerto" : side === "buy" ? "Mercado NPC especializado · Comprar" : "Mercado NPC especializado · Vender"}
        titleIcon={Store}
        planetName={market.planet.name || planetName}
        systemCoordinate={systemCoordinate}
        actionIcon={isPortSupplyMarket ? undefined : ActionIcon}
        actionLabel={side === "buy" ? "Cambiar a vender" : "Cambiar a comprar"}
        actionTitle={side === "buy" ? "Vender bienes de la bodega" : "Comprar bienes del mercado"}
        actionDisabled={busy !== null}
        actionPressed={side === "sell"}
        onAction={isPortSupplyMarket ? undefined : () => {
          setSide((current) => current === "buy" ? "sell" : "buy");
          setCategoryFilter("all");
          setError(null);
        }}
      />
      <div className="market-mode-switch">
        <button type="button" className="is-active" aria-current="page">{isPortSupplyMarket ? "Suministros del puerto" : "NPC especializado"}</button>
        <button type="button" onClick={() => setMarketMode("p2p")} disabled={busy !== null}>Jugadores · P2P</button>
      </div>

      <CargoCapacityIndicator
        usedM3={market.used_cargo_m3}
        capacityM3={market.cargo_capacity_m3}
      />

      {!isPortSupplyMarket ? <div
        className="market-panel__filters"
        role="group"
        aria-label="Filtrar bienes por rama"
      >
        <button
          type="button"
          className={"market-panel__filter" + (categoryFilter === "all" ? " is-active" : "")}
          aria-label="Todos los bienes"
          aria-pressed={categoryFilter === "all"}
          title="Todos los bienes"
          onClick={() => setCategoryFilter("all")}
        >
          <Layers size={19} strokeWidth={1.8} aria-hidden="true" />
        </button>
        {availableBranches.map((branch) => (
          <button
            type="button"
            className={"market-panel__filter" + (categoryFilter === branch ? " is-active" : "")}
            key={branch}
            aria-label={branchLabels[branch] ?? branch}
            aria-pressed={categoryFilter === branch}
            title={branchLabels[branch] ?? branch}
            onClick={() => setCategoryFilter(branch)}
          >
            <MarketBranchIcon branch={branch} size={19} />
          </button>
        ))}
      </div> : null}

      {error ? <p className="market-panel__error" role="alert">{error}</p> : null}

      <div className="market-panel__goods">
        {visibleGoods.map((good) => {
          const unitPrice = side === "buy" ? good.buy_price_credits : good.sell_price_credits;
          const maximum = side === "buy"
            ? maxBuyQuantity(good, market)
            : maxSellQuantity(good, market);
          const quantity = maximum === 0
            ? 0
            : Math.min(maximum, Math.max(1, quantities[good.code] ?? 1));
          const displayedPriceQuantity = Math.max(1, quantity);
          const totalPrice = unitPrice * displayedPriceQuantity;
          const rangeProgress = maximum > 1 ? ((quantity - 1) / (maximum - 1)) * 100 : 0;
          const rangeStyle = { "--market-range-progress": `${rangeProgress}%` } as CSSProperties;
          const busyThisGood = busy === good.code;

          return (
            <article className={"market-good market-good--" + side + " " + generationClassName(good.generation ?? 1)} key={good.code}>
              <div className="market-good__heading">
<h2 className="market-good__name">{good.name}</h2>
                <button
                  type="button"
                  className={"market-good__button market-good__button--" + side}
                  disabled={maximum === 0 || busy !== null || quantity <= 0}
                  aria-label={(side === "buy" ? "Comprar por " : "Vender por ") + totalPrice + " créditos"}
                  onClick={() => void handleTrade(good, quantity)}
                >
                  {busyThisGood
                    ? (side === "buy" ? "Comprando…" : "Vendiendo…")
                    : <>{side === "buy" ? "Comprar" : "Vender"} · <CreditAmount value={totalPrice} iconSize={11} /></>}
                </button>
              </div>
              <div className="market-good__unit-price">
                <span>Precio efectivo por unidad</span>
                <strong>{unitPrice.toLocaleString("es-ES")} cr. / {quantityUnitLabel(good.quantity_unit)}</strong>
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
        {visibleGoods.length === 0 ? (
          <p className="market-panel__empty">
            {side === "buy" ? "No hay bienes disponibles en este mercado." : "No tienes bienes de mercado en la bodega."}
          </p>
        ) : null}
      </div>
    </section>
  );
}
