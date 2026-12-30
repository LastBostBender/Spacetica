import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  BaggageClaim, Cog, FlaskConical, History, Layers, Leaf, Package, Shield, Swords, Store, TagPlus, TagX, Wrench, X,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { generationClassName } from "../../lib/generation";
import { ModuleHeader } from "../ModuleHeader";
import { formatDisplayNumber } from "../../lib/numberFormat";
import { ModuleLoadingState } from "../ModuleLoadingState";
import { CreditAmount } from "../CreditAmount";

type P2PGood = {
  code: string;
  name: string;
  branch: string;
  category: string;
  functional_type: string;
  generation: number;
  quantity_unit: string;
  physical_state: string;
  probe_type: string | null;
  available_quantity: number;
};

type P2POrder = {
  id: string;
  side: "buy" | "sell";
  good_code: string;
  good_name: string;
  limit_price_credits: number;
  quantity_remaining: number;
  created_at: string;
  is_own: boolean;
};

type P2POwnOrder = {
  id: string;
  system_x: number;
  system_y: number;
  system_z: number;
  side: "buy" | "sell";
  good_code: string;
  good_name: string;
  limit_price_credits: number;
  quantity_total: number;
  quantity_remaining: number;
  quantity_cancelled: number;
  escrow_credits: number;
  can_cancel: boolean;
  status: "open" | "filled" | "cancelled";
  created_at: string;
};

type P2PFill = {
  id: string;
  good_code: string;
  good_name: string;
  quantity: number;
  unit_price_credits: number;
  gross_credits: number;
  commission_credits: number;
  seller_net_credits: number;
  created_at: string;
  side: "buy" | "sell";
};

type P2PMarketState = {
  ship_credits: number;
  commission_rate_percent: number;
  ship_at_market_port: boolean;
  system: {
    x: number;
    y: number;
    z: number;
    name: string;
    port_planet_number: number;
    port_planet_name: string;
  };
  goods: P2PGood[];
  open_orders: P2POrder[];
  my_orders: P2POwnOrder[];
  recent_fills: P2PFill[];
};

type Side = "publish" | "buy";

const branchLabels: Record<string, string> = {
  agriculture: "Agricultura",
  engineering: "Ingeniería",
  science: "Ciencia",
  warfare: "Guerra",
  defense: "Defensa",
};

function MarketBranchIcon({ branch, size = 14 }: { branch: string; size?: number }) {
  if (branch === "agriculture") return <Leaf size={size} />;
  if (branch === "engineering") return <Cog size={size} />;
  if (branch === "science") return <FlaskConical size={size} />;
  if (branch === "warfare") return <Swords size={size} />;
  if (branch === "defense") return <Shield size={size} />;
  return <Package size={size} />;
}

function unitLabel(unit: string): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  return "U";
}

function formatAxis(value: number): string {
  if (value === 0) return "A";
  return (value < 0 ? "-" : "") + String.fromCharCode(65 + Math.abs(value));
}

function formatSystemCoordinate(system: P2PMarketState["system"]): string {
  return formatAxis(system.x) + ", " + formatAxis(system.y) + ", " + formatAxis(system.z);
}

function formatTime(value: string): string {
  return new Date(value).toLocaleString("es-ES", {
    day: "2-digit",
    month: "short",
    hour: "2-digit",
    minute: "2-digit",
  });
}

function errorText(error: unknown): string {
  const message = (error as { message?: string } | null)?.message ?? "";
  if (message.includes("P2P_INSUFFICIENT_STORAGE_CAPACITY")) {
    return "No hay espacio suficiente para recuperar toda la mercancía restante.";
  }
  if (
    message.includes("P2P_MUST_BE_AT_ORDER_PORT")
    || message.includes("P2P_MUST_BE_AT_JUMP_PORT")
    || message.includes("P2P_MUST_BE_DOCKED_AT_JUMP_PORT")
  ) {
    return "Debes estar acoplado al planeta-puerto correspondiente.";
  }
  return backendErrorMessage(error, "No se pudo completar la operación P2P.");
}

export function P2PMarketPanel({
  planetName,
  systemCoordinate,
  onTransactionComplete,
  onBackToNpc,
}: {
  planetName: string;
  systemCoordinate: string;
  onTransactionComplete: () => void;
  onBackToNpc: () => void;
}) {
  const [market, setMarket] = useState<P2PMarketState | null>(null);
  const [side, setSide] = useState<Side>("publish");
  const [categoryFilter, setCategoryFilter] = useState("all");
  const [generationFilter, setGenerationFilter] = useState<number | null>(null);
  const [quantities, setQuantities] = useState<Record<string, number>>({});
  const [prices, setPrices] = useState<Record<string, number>>({});
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [historyOpen, setHistoryOpen] = useState(false);
  const actionLockRef = useRef(false);
  const requestIdRef = useRef<string | null>(null);

  const loadMarket = useCallback(async () => {
    setLoading(true);
    setError(null);
    const { data, error: loadError } = await supabase.rpc("get_p2p_market");
    if (loadError) {
      setMarket(null);
      setError(errorText(loadError));
    } else {
      setMarket(data as unknown as P2PMarketState);
    }
    setLoading(false);
  }, []);

  useEffect(() => { void loadMarket(); }, [loadMarket]);

  const catalog = useMemo(() => {
    if (!market) return [];
    if (side === "publish") {
      // available_quantity comes from warehouse cargo and compatible liquid deposits.
      // Food or fuel already mounted in consumable modules is not publishable stock.
      return market.goods
        .filter((good) => Math.floor(Number(good.available_quantity)) > 0)
        .map((good) => ({ good, order: null as P2POrder | null }));
    }
    return market.open_orders
      .filter((order) => order.side === "sell"
        && !order.is_own
        && !market.my_orders.some((ownOrder) => ownOrder.id === order.id)
        && Number(order.quantity_remaining) > 0)
      .map((order) => ({
        good: market.goods.find((good) => good.code === order.good_code),
        order,
      }))
      .filter((item): item is { good: P2PGood; order: P2POrder } => item.good !== undefined);
  }, [market, side]);

  const availableBranches = useMemo(
    () => Array.from(new Set(catalog.map((item) => item.good.branch)))
      .sort((a, b) => (branchLabels[a] ?? a).localeCompare(branchLabels[b] ?? b, "es")),
    [catalog],
  );

  const availableGenerations = useMemo(
    () => Array.from(new Set(catalog
      .filter((item) => categoryFilter === "all" || item.good.branch === categoryFilter)
      .map((item) => item.good.generation)))
      .sort((a, b) => a - b),
    [catalog, categoryFilter],
  );

  const visibleCatalog = useMemo(
    () => catalog
      .filter((item) =>
        (categoryFilter === "all" || item.good.branch === categoryFilter)
        && (generationFilter === null || item.good.generation === generationFilter),
      )
      .sort((a, b) =>
        a.good.generation - b.good.generation
        || a.good.name.localeCompare(b.good.name, "es")
        || (a.order?.limit_price_credits ?? 0) - (b.order?.limit_price_credits ?? 0),
      ),
    [catalog, categoryFilter, generationFilter],
  );

  useEffect(() => {
    if (categoryFilter !== "all" && !availableBranches.includes(categoryFilter)) {
      setCategoryFilter("all");
      setGenerationFilter(null);
    }
  }, [categoryFilter, availableBranches]);

  useEffect(() => {
    if (generationFilter !== null && !availableGenerations.includes(generationFilter)) {
      setGenerationFilter(null);
    }
  }, [generationFilter, availableGenerations]);

  async function createOrder(good: P2PGood, orderSide: "buy" | "sell", quantity: number, price: number, key: string) {
    if (!market?.ship_at_market_port || actionLockRef.current
      || !Number.isSafeInteger(quantity) || quantity <= 0
      || !Number.isSafeInteger(price) || price <= 0) return;

    actionLockRef.current = true;
    setBusy(key);
    setError(null);
    const requestId = requestIdRef.current ?? crypto.randomUUID();
    requestIdRef.current = requestId;
    const { error: createError } = await supabase.rpc("create_p2p_market_order", {
      p_side: orderSide,
      p_good_code: good.code,
      p_quantity: quantity,
      p_limit_price_credits: price,
      p_request_id: requestId,
    });

    if (createError) {
      setError(errorText(createError));
      setBusy(null);
      actionLockRef.current = false;
      return;
    }

    requestIdRef.current = null;
    setQuantities((current) => ({ ...current, [key]: 1 }));
    await loadMarket();
    onTransactionComplete();
    setBusy(null);
    actionLockRef.current = false;
  }

  async function cancelOrder(order: P2POwnOrder) {
    if (actionLockRef.current || order.status !== "open" || !order.can_cancel) return;
    actionLockRef.current = true;
    setBusy(order.id);
    setError(null);
    const { error: cancelError } = await supabase.rpc("cancel_p2p_market_order", {
      p_order_id: order.id,
    });

    if (cancelError) {
      setError(errorText(cancelError));
      setBusy(null);
      actionLockRef.current = false;
      return;
    }

    await loadMarket();
    onTransactionComplete();
    setBusy(null);
    actionLockRef.current = false;
  }

  if (loading && !market) {
    return (
      <section className="market-panel market-panel--loading">
        <ModuleHeader title="Arrabal portuario" titleIcon={BaggageClaim} planetName={planetName} systemCoordinate={systemCoordinate} />
        <ModuleLoadingState message="Consultando libro de órdenes…" />
      </section>
    );
  }

  if (!market) {
    return (
      <section className="market-panel market-panel--loading">
        <ModuleHeader title="Arrabal portuario" titleIcon={BaggageClaim} planetName={planetName} systemCoordinate={systemCoordinate} />
        <p className="market-panel__error" role="alert">{error ?? "No se pudo cargar el Arrabal portuario."}</p>
        <button type="button" className="market-panel__secondary-button" onClick={() => void loadMarket()}>Reintentar</button>
      </section>
    );
  }

  const ownOrders = market.my_orders.filter((order) => order.status === "open" && order.side === "sell");
  const ActionIcon = side === "publish" ? TagX : TagPlus;

  return (
    <section className="market-panel p2p-market-panel">
      <ModuleHeader
        title={"Arrabal portuario · " + (side === "publish" ? "Publicar" : "Comprar")}
        titleIcon={BaggageClaim}
        planetName={market.system.port_planet_name || planetName}
        systemCoordinate={formatSystemCoordinate(market.system)}
        actionIcon={ActionIcon}
        actionLabel={side === "publish" ? "Cambiar a comprar" : "Cambiar a publicar"}
        actionTitle={side === "publish" ? "Comprar publicaciones" : "Publicar bienes"}
        actionDisabled={busy !== null}
        actionPressed={side === "buy"}
        onAction={() => {
          requestIdRef.current = null;
          setSide((current) => current === "publish" ? "buy" : "publish");
          setCategoryFilter("all");
          setGenerationFilter(null);
          setError(null);
        }}
        secondaryActionIcon={Store}
        secondaryActionLabel="Volver al Mercado"
        secondaryActionTitle="Mercado NPC"
        onSecondaryAction={onBackToNpc}
        tertiaryActionIcon={History}
        tertiaryActionLabel="Ver historial de operaciones"
        tertiaryActionTitle="Historial"
        tertiaryActionDisabled={busy !== null}
        onTertiaryAction={() => setHistoryOpen(true)}
      />

      <nav className="crew-research__branches fabrication-workshop__branches p2p-market-panel__vocations" aria-label="Filtrar por vocación">
        <button type="button" className={categoryFilter === "all" ? "is-selected" : ""} aria-label="Todas las vocaciones" aria-pressed={categoryFilter === "all"} title="Todas las vocaciones" onClick={() => { setCategoryFilter("all"); setGenerationFilter(null); }}>
          <Layers size={17} strokeWidth={1.7} aria-hidden="true" />
        </button>
        {availableBranches.map((branch) => (
          <button type="button" key={branch} className={categoryFilter === branch ? "is-selected" : ""} aria-label={branchLabels[branch] ?? branch} aria-pressed={categoryFilter === branch} title={branchLabels[branch] ?? branch} onClick={() => { setCategoryFilter(branch); setGenerationFilter(null); }}>
            <MarketBranchIcon branch={branch} size={17} />
          </button>
        ))}
      </nav>

      {availableGenerations.length > 0 ? (
        <nav className="fabrication-workshop__generations p2p-market-panel__generations" aria-label="Filtrar por generación">
          {availableGenerations.map((generation) => (
            <button type="button" key={generation} className={"fabrication-workshop__generation-button fabrication-workshop__generation-button--" + generation + (generationFilter === generation ? " is-selected" : "")} aria-label={"Generación " + generation} aria-pressed={generationFilter === generation} onClick={() => setGenerationFilter((current) => current === generation ? null : generation)}>
              G {["", "I", "II", "III", "IV", "V", "VI"][generation] ?? generation}
            </button>
          ))}
        </nav>
      ) : null}

      {error ? <p className="market-panel__error" role="alert">{error}</p> : null}

      <div className="p2p-market-panel__catalog">
        {visibleCatalog.map(({ good, order }) => {
          if (side === "publish") {
            const key = good.code;
            const maximum = Math.max(0, Math.floor(good.available_quantity));
            const quantity = maximum > 0
              ? Math.min(maximum, Math.max(1, quantities[key] ?? 1))
              : 0;
            const price = Math.max(1, Math.floor(prices[key] ?? 1));
            const total = quantity * price;
            return (
              <article className={"market-good market-good--sell " + generationClassName(good.generation)} key={good.code}>
                <div className="market-good__heading">
                  <h2 className="market-good__name">
                    {good.functional_type === "module_upgrade" ? (
                      <Wrench className="market-good__type-icon" size={13} strokeWidth={1.8} aria-hidden="true" />
                    ) : null}
                    {good.name}
                  </h2>
                  <button
                    type="button"
                    className="market-good__button market-good__button--sell"
                    disabled={!market.ship_at_market_port || busy !== null || quantity <= 0}
                    onClick={() => void createOrder(good, "sell", quantity, price, key)}
                  >
                    {busy === key ? "Publicando…" : "Publicar"}
                  </button>
                </div>
                <div className="p2p-market-panel__product-meta">
                  <span>Disponible: {formatDisplayNumber(Math.floor(Number(good.available_quantity)))} {unitLabel(good.quantity_unit)}</span>
                  <span>Generación {good.generation}</span>
                </div>
                <div className="p2p-market-panel__product-controls">
                  <label className="market-good__slider">
                    <span><span>Cantidad a publicar</span><strong>{formatDisplayNumber(quantity)} / {formatDisplayNumber(maximum)} {unitLabel(good.quantity_unit)}</strong></span>
                    <input
                      type="range"
                      min={maximum > 0 ? 1 : 0}
                      max={Math.max(1, maximum)}
                      step="1"
                      value={quantity}
                      disabled={maximum <= 0 || busy !== null}
                      onChange={(event) => { requestIdRef.current = null; setQuantities((current) => ({ ...current, [key]: Number(event.target.value) })); }}
                    />
                  </label>
                  <label className="p2p-market-field">
                    <span>Precio límite · créditos / {unitLabel(good.quantity_unit)}</span>
                    <input
                      type="number"
                      min="1"
                      max="1000000000"
                      step="1"
                      value={price}
                      disabled={busy !== null}
                      onChange={(event) => {
                        setPrices((current) => ({ ...current, [key]: Math.max(1, Math.min(1_000_000_000, Math.floor(Number(event.target.value) || 1))) }));
                        requestIdRef.current = null;
                      }}
                    />
                  </label>
                </div>
              </article>
            );
          }

          if (!order) return null;
          const key = order.id;
          const maximum = Math.max(0, Math.min(
            Math.floor(order.quantity_remaining),
            Math.floor(market.ship_credits / order.limit_price_credits),
          ));
          const quantity = maximum > 0
            ? Math.min(maximum, Math.max(1, quantities[key] ?? maximum))
            : 0;
          return (
            <article className={"market-good market-good--buy " + generationClassName(good.generation)} key={order.id}>
              <div className="market-good__heading">
                <h2 className="market-good__name">
                    {good.functional_type === "module_upgrade" ? (
                      <Wrench className="market-good__type-icon" size={13} strokeWidth={1.8} aria-hidden="true" />
                    ) : null}
                    {good.name}
                  </h2>
                <button
                  type="button"
                  className="market-good__button market-good__button--buy"
                  disabled={!market.ship_at_market_port || busy !== null || maximum <= 0}
                  onClick={() => void createOrder(good, "buy", quantity, order.limit_price_credits, key)}
                >
                  {busy === key ? "Comprando…" : "Comprar"}
                </button>
              </div>
              <div className="p2p-market-panel__product-meta">
                <span>{formatDisplayNumber(order.limit_price_credits)} cr. / {unitLabel(good.quantity_unit)}</span>
                <span>{formatDisplayNumber(order.quantity_remaining)} {unitLabel(good.quantity_unit)} disponibles</span>
              </div>
              <label className="market-good__slider">
                <span><span>Cantidad</span><strong>{formatDisplayNumber(quantity)} / {formatDisplayNumber(maximum)} {unitLabel(good.quantity_unit)}</strong></span>
                <input
                  type="range"
                  min={maximum > 0 ? 1 : 0}
                  max={Math.max(1, maximum)}
                  step="1"
                  value={quantity}
                  disabled={maximum <= 0 || busy !== null}
                  onChange={(event) => setQuantities((current) => ({ ...current, [key]: Number(event.target.value) }))}
                />
              </label>
            </article>
          );
        })}
        {visibleCatalog.length === 0 ? (
          <p className="market-panel__empty">
            {side === "publish"
              ? "No tienes bienes disponibles para publicar con estos filtros."
              : "No hay publicaciones de venta para esta vocación y generación."}
          </p>
        ) : null}
      </div>

      {historyOpen ? (
        <div className="p2p-history-modal" role="presentation">
          <section className="p2p-history-modal__dialog" role="dialog" aria-modal="true" aria-labelledby="p2p-history-title">
            <header className="p2p-history-modal__header">
              <strong id="p2p-history-title">Historial del Arrabal</strong>
              <button type="button" aria-label="Cerrar historial" onClick={() => setHistoryOpen(false)}><X size={16} /></button>
            </header>
            <div className="p2p-history-modal__columns">
              <section className="p2p-history-modal__column" aria-labelledby="p2p-publications-title">
                <h3 id="p2p-publications-title">Publicidades</h3>
                <div className="p2p-own-orders">
                  {ownOrders.length ? ownOrders.map((order) => (
                    <article className="p2p-own-order" key={order.id}>
                      <div className="p2p-own-order__identity">
                        <strong>{order.good_name} × {formatDisplayNumber(order.quantity_remaining)}</strong>
                      </div>
                      <button
                        type="button"
                        className="p2p-own-order__cancel"
                        aria-label={"Cancelar publicación de " + order.good_name}
                        title={order.can_cancel ? "Cancelar publicación" : "Debes volver al planeta-puerto de esta orden"}
                        disabled={busy !== null || !order.can_cancel}
                        onClick={() => void cancelOrder(order)}
                      >
                        <X size={15} strokeWidth={1.9} aria-hidden="true" />
                      </button>
                    </article>
                  )) : <p className="market-panel__empty">No tienes publicidades activas.</p>}
                </div>
              </section>
              <section className="p2p-history-modal__column" aria-labelledby="p2p-fills-title">
                <h3 id="p2p-fills-title">Historial</h3>
                <div className="p2p-history-modal__list">
                  {market.recent_fills.length ? market.recent_fills.map((fill) => (
                    <article className="p2p-fill-row" key={fill.id}>
                      <div>
                        <strong>{fill.good_name}</strong>
                        <span>{fill.side === "buy" ? "Compra" : "Venta"} · {formatDisplayNumber(fill.quantity)} {unitLabel(market.goods.find((good) => good.code === fill.good_code)?.quantity_unit ?? "U")} · {formatDisplayNumber(fill.unit_price_credits)} cr. / unidad · {formatTime(fill.created_at)}</span>
                        <small>Bruto: {formatDisplayNumber(fill.gross_credits)} cr. · Comisión: {formatDisplayNumber(fill.commission_credits)} cr. · Neto vendedor: {formatDisplayNumber(fill.seller_net_credits)} cr.</small>
                      </div>
                      <strong>{formatDisplayNumber(fill.side === "sell" ? fill.seller_net_credits : fill.gross_credits)} cr.</strong>
                    </article>
                  )) : <p className="market-panel__empty">Aún no hay operaciones registradas.</p>}
                </div>
              </section>
            </div>
          </section>
        </div>
      ) : null}
    </section>
  );
}
