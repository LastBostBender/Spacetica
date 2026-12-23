import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ArrowLeft, ArrowRightLeft, ShoppingCart, Tag, X } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { ModuleHeader } from "../ModuleHeader";
import { ModuleLoadingState } from "../ModuleLoadingState";
import { CreditAmount } from "../CreditAmount";

type P2PGood = {
  code: string;
  name: string;
  branch: string;
  category: string;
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

type Side = "buy" | "sell";
type P2PView = "market" | "publications" | "history";

function unitLabel(unit: string): string {
  if (unit === "kg") return "kg";
  if (unit === "L") return "L";
  if (unit === "package") return "paq.";
  return "U";
}

function goodUnit(market: P2PMarketState, goodCode: string): string {
  return unitLabel(market.goods.find((good) => good.code === goodCode)?.quantity_unit ?? "U");
}

function formatAxis(value: number): string {
  if (value === 0) return "A";
  return (value < 0 ? "-" : "") + String.fromCharCode(65 + Math.abs(value));
}

function formatSystemCoordinate(system: P2PMarketState["system"]): string {
  return "[" + formatAxis(system.x) + ", " + formatAxis(system.y) + ", " + formatAxis(system.z) + "]";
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
  const [side, setSide] = useState<Side>("buy");
  const [p2pView, setP2pView] = useState<P2PView>("market");
  const [goodCode, setGoodCode] = useState("");
  const [quantity, setQuantity] = useState(1);
  const [price, setPrice] = useState(1);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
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
      const next = data as unknown as P2PMarketState;
      setMarket(next);
      setGoodCode((current) =>
        current && next.goods.some((good) => good.code === current)
          ? current
          : next.goods[0]?.code ?? "",
      );
    }
    setLoading(false);
  }, []);

  useEffect(() => {
    void loadMarket();
  }, [loadMarket]);

  const selectedGood = useMemo(
    () => market?.goods.find((good) => good.code === goodCode) ?? null,
    [market, goodCode],
  );

  const maximum = useMemo(() => {
    if (!market || !selectedGood || price <= 0) return 0;
    if (side === "sell") return Math.max(0, Math.floor(selectedGood.available_quantity));
    return Math.max(0, Math.min(10_000_000, Math.floor(market.ship_credits / price)));
  }, [market, selectedGood, side, price]);

  const effectiveQuantity = maximum > 0
    ? Math.min(maximum, Math.max(1, Math.floor(quantity)))
    : 0;

  async function createOrder() {
    if (!market?.ship_at_market_port || actionLockRef.current || !selectedGood
      || !Number.isSafeInteger(effectiveQuantity) || effectiveQuantity <= 0
      || !Number.isSafeInteger(price) || price <= 0) return;

    actionLockRef.current = true;
    setBusy("create");
    setError(null);
    const requestId = requestIdRef.current ?? crypto.randomUUID();
    requestIdRef.current = requestId;
    const { error: createError } = await supabase.rpc("create_p2p_market_order", {
      p_side: side,
      p_good_code: selectedGood.code,
      p_quantity: effectiveQuantity,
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
    setQuantity(1);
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
        <ModuleHeader title="Mercado P2P" titleIcon={ArrowRightLeft} planetName={planetName} systemCoordinate={systemCoordinate} />
        <div className="market-mode-switch">
          <button type="button" onClick={onBackToNpc}>Mercado NPC</button>
          <button type="button" className="is-active" aria-current="page">Jugadores</button>
        </div>
        <ModuleLoadingState message="Consultando libro de órdenes…" />
      </section>
    );
  }

  if (!market) {
    return (
      <section className="market-panel market-panel--loading">
        <ModuleHeader title="Mercado P2P" titleIcon={ArrowRightLeft} planetName={planetName} systemCoordinate={systemCoordinate} />
        <div className="market-mode-switch">
          <button type="button" onClick={onBackToNpc}>Mercado NPC</button>
          <button type="button" className="is-active" aria-current="page">Jugadores</button>
        </div>
        <p className="market-panel__error" role="alert">{error ?? "No se pudo cargar el mercado P2P."}</p>
        <button type="button" className="market-panel__secondary-button" onClick={() => void loadMarket()}>Reintentar</button>
      </section>
    );
  }

  const selectedOrders = market.open_orders.filter((order) => order.good_code === goodCode);
  const buyOrders = selectedOrders.filter((order) => order.side === "buy");
  const sellOrders = selectedOrders.filter((order) => order.side === "sell");
  const openOwnOrders = market.my_orders.filter((order) => order.status === "open");
  const historicalOrders = market.my_orders.filter((order) => order.status !== "open");

  return (
    <section className="market-panel p2p-market-panel">
      <ModuleHeader
        title="Mercado P2P"
        titleIcon={ArrowRightLeft}
        planetName={market.system.port_planet_name || planetName}
        systemCoordinate={formatSystemCoordinate(market.system)}
        actionIcon={ArrowLeft}
        actionLabel="Volver al mercado NPC"
        actionTitle="Mercado NPC"
        onAction={onBackToNpc}
      />

      <div className="market-mode-switch">
        <button type="button" onClick={onBackToNpc}>Mercado NPC</button>
        <button type="button" className="is-active" aria-current="page">Jugadores</button>
      </div>

      <div className="p2p-market-panel__port">
        <span>{market.system.name} · Puerto {market.system.port_planet_number}</span>
        <strong>{market.system.port_planet_name}</strong>
        <span>Comisión comercial vigente {market.commission_rate_percent.toFixed(2)}% · descontada del importe del vendedor</span>
      </div>

      <div className="market-mode-switch p2p-market-panel__views" role="tablist" aria-label="Secciones del mercado P2P">
        <button type="button" role="tab" aria-selected={p2pView === "market"} className={p2pView === "market" ? "is-active" : ""} onClick={() => setP2pView("market")}>Mercado</button>
        <button type="button" role="tab" aria-selected={p2pView === "publications"} className={p2pView === "publications" ? "is-active" : ""} onClick={() => setP2pView("publications")}>Mis publicaciones</button>
        <button type="button" role="tab" aria-selected={p2pView === "history"} className={p2pView === "history" ? "is-active" : ""} onClick={() => setP2pView("history")}>Historial</button>
      </div>

      {error ? <p className="market-panel__error" role="alert">{error}</p> : null}

      <div className="p2p-market-panel__layout" data-view={p2pView}>
        <div className="p2p-market-panel__main" hidden={p2pView !== "market"}>
          <section className="p2p-market-card">
            <div className="p2p-market-card__heading">
              <strong>Publicar orden</strong>
              <span>Disponible: <CreditAmount value={market.ship_credits} /></span>
            </div>

            <div className="p2p-market-panel__side">
              <button type="button" className={side === "buy" ? "is-active" : ""} aria-pressed={side === "buy"} onClick={() => { setSide("buy"); setQuantity(1); requestIdRef.current = null; }} disabled={busy !== null}>
                <ShoppingCart size={13} /> Comprar
              </button>
              <button type="button" className={side === "sell" ? "is-active" : ""} aria-pressed={side === "sell"} onClick={() => { setSide("sell"); setQuantity(1); requestIdRef.current = null; }} disabled={busy !== null}>
                <Tag size={13} /> Vender
              </button>
            </div>

            <label className="p2p-market-field">
              <span>Bien</span>
              <select value={goodCode} disabled={busy !== null} onChange={(event) => { setGoodCode(event.target.value); setQuantity(1); requestIdRef.current = null; }}>
                {market.goods.map((good) => (
                  <option key={good.code} value={good.code}>
                    {good.name}{side === "sell" ? " · " + good.available_quantity.toLocaleString("es-ES") + " " + unitLabel(good.quantity_unit) : ""}
                  </option>
                ))}
              </select>
            </label>

            <div className="p2p-market-panel__inputs">
              <label className="p2p-market-field">
                <span>Cantidad máxima: {maximum.toLocaleString("es-ES")} {selectedGood ? unitLabel(selectedGood.quantity_unit) : ""}</span>
                <input
                  type="number"
                  min={maximum > 0 ? 1 : 0}
                  max={maximum}
                  step="1"
                  value={effectiveQuantity}
                  disabled={maximum <= 0 || busy !== null}
                  onChange={(event) => { setQuantity(Math.max(1, Math.min(maximum || 1, Number(event.target.value) || 1))); requestIdRef.current = null; }}
                />
              </label>
              <label className="p2p-market-field">
                <span>Precio límite · créditos por {selectedGood ? unitLabel(selectedGood.quantity_unit) : "unidad"}</span>
                <input
                  type="number"
                  min="1"
                  max="1000000000"
                  step="1"
                  value={price}
                  disabled={busy !== null}
                  onChange={(event) => { setPrice(Math.max(1, Math.min(1_000_000_000, Math.floor(Number(event.target.value) || 1)))); requestIdRef.current = null; }}
                />
              </label>
            </div>

            <div className="p2p-market-card__summary">
              <span>{side === "buy" ? "Créditos que quedarán en custodia" : "Bienes que quedarán en custodia"}</span>
              <strong>
                {side === "buy"
                  ? <CreditAmount value={effectiveQuantity * price} />
                  : selectedGood ? effectiveQuantity.toLocaleString("es-ES") + " " + unitLabel(selectedGood.quantity_unit) : "—"}
              </strong>
            </div>

            <button
              type="button"
              className="p2p-market-card__submit"
              disabled={!market.ship_at_market_port || busy !== null || maximum <= 0 || effectiveQuantity <= 0 || !selectedGood}
              onClick={() => void createOrder()}
            >
              {busy === "create" ? "Publicando…" : side === "buy" ? "Publicar compra" : "Publicar venta"}
            </button>
            <p className="p2p-market-card__note">
              Publicar y cancelar requieren que la nave esté acoplada al planeta-puerto de la orden. Las órdenes permanecen activas al cambiar de ubicación.
            </p>
          </section>

          <section className="p2p-market-card">
            <div className="p2p-market-card__heading">
              <strong>Libro de órdenes</strong>
              <span>{selectedGood?.name ?? "Selecciona un bien"}</span>
            </div>
            <div className="p2p-order-book">
              <div className="p2p-order-book__column">
                <span className="p2p-order-book__label">Compras</span>
                {buyOrders.length ? buyOrders.map((order) => (
                  <div className="p2p-order-row p2p-order-row--buy" key={order.id}>
                    <span>{order.limit_price_credits.toLocaleString("es-ES")} cr. / {goodUnit(market, order.good_code)}</span>
                    <strong>{order.quantity_remaining.toLocaleString("es-ES")} {goodUnit(market, order.good_code)}</strong>
                    <small>Valor pendiente: {(order.limit_price_credits * order.quantity_remaining).toLocaleString("es-ES")} cr.{order.is_own ? " · Tu orden" : ""}</small>
                  </div>
                )) : <p className="p2p-order-book__empty">Sin órdenes</p>}
              </div>
              <div className="p2p-order-book__column">
                <span className="p2p-order-book__label">Ventas</span>
                {sellOrders.length ? sellOrders.map((order) => (
                  <div className="p2p-order-row p2p-order-row--sell" key={order.id}>
                    <span>{order.limit_price_credits.toLocaleString("es-ES")} cr. / {goodUnit(market, order.good_code)}</span>
                    <strong>{order.quantity_remaining.toLocaleString("es-ES")} {goodUnit(market, order.good_code)}</strong>
                    <small>Valor pendiente: {(order.limit_price_credits * order.quantity_remaining).toLocaleString("es-ES")} cr.{order.is_own ? " · Tu orden" : ""}</small>
                  </div>
                )) : <p className="p2p-order-book__empty">Sin órdenes</p>}
              </div>
            </div>
            <p className="p2p-market-card__note">Prioridad precio-tiempo. Los cruces se ejecutan al precio de la orden que ya estaba publicada.</p>
          </section>
        </div>

        <div className="p2p-market-panel__aside">
          <section className="p2p-market-card" hidden={p2pView !== "publications"}>
            <div className="p2p-market-card__heading">
              <strong>Mis publicaciones</strong>
              <span>{openOwnOrders.length} activas</span>
            </div>
            <div className="p2p-own-orders">
              {openOwnOrders.length ? openOwnOrders.map((order) => (
                <article className="p2p-own-order" key={order.id}>
                  <div>
                    <strong>{order.good_name}</strong>
                    <span>{order.side === "buy" ? "Compra" : "Venta"} · {order.limit_price_credits.toLocaleString("es-ES")} cr. / {goodUnit(market, order.good_code)}</span>
                    <small>{order.quantity_remaining.toLocaleString("es-ES")} / {order.quantity_total.toLocaleString("es-ES")} {goodUnit(market, order.good_code)} pendientes · valor: {(order.quantity_remaining * order.limit_price_credits).toLocaleString("es-ES")} cr. · {formatTime(order.created_at)}</small>
                    {order.escrow_credits > 0 ? <small>En custodia: <CreditAmount value={order.escrow_credits} /></small> : null}
                  </div>
                  <button type="button" aria-label={"Cancelar orden de " + order.good_name} title={order.can_cancel ? "Cancelar y recuperar" : "Debes volver al planeta-puerto de esta orden"} disabled={busy !== null || !order.can_cancel} onClick={() => void cancelOrder(order)}>
                    {busy === order.id ? "…" : <X size={14} />}
                  </button>
                </article>
              )) : <p className="p2p-order-book__empty">No tienes órdenes activas.</p>}
            </div>
            {historicalOrders.length ? (
              <details className="p2p-market-history">
                <summary>Publicaciones cerradas</summary>
                {historicalOrders.map((order) => (
                  <div className="p2p-market-history__row" key={order.id}>
                    <span>{order.good_name} · {order.side === "buy" ? "Compra" : "Venta"}</span>
                    <strong>{order.status === "filled" ? "Ejecutada" : "Cancelada"}</strong>
                  </div>
                ))}
              </details>
            ) : null}
          </section>

          <section className="p2p-market-card" hidden={p2pView !== "history"}>
            <div className="p2p-market-card__heading">
              <strong>Historial de operaciones</strong>
              <span>{market.recent_fills.length}</span>
            </div>
            <div className="p2p-own-orders">
              {market.recent_fills.length ? market.recent_fills.map((fill) => (
                <article className="p2p-fill-row" key={fill.id}>
                  <div>
                    <strong>{fill.good_name}</strong>
                    <span>{fill.side === "buy" ? "Compra" : "Venta"} · {fill.quantity.toLocaleString("es-ES")} {goodUnit(market, fill.good_code)} · {fill.unit_price_credits.toLocaleString("es-ES")} cr. / {goodUnit(market, fill.good_code)} · {formatTime(fill.created_at)}</span>
                    <small>Bruto: {fill.gross_credits.toLocaleString("es-ES")} cr. · Comisión: {fill.commission_credits.toLocaleString("es-ES")} cr. · Neto vendedor: {fill.seller_net_credits.toLocaleString("es-ES")} cr.</small>
                  </div>
                  <strong>{(fill.side === "sell" ? fill.seller_net_credits : fill.gross_credits).toLocaleString("es-ES")} cr. {fill.side === "sell" ? "netos" : "pagados"}</strong>
                </article>
              )) : <p className="p2p-order-book__empty">Aún no hay ejecuciones.</p>}
            </div>
          </section>
        </div>
      </div>
    </section>
  );
}
