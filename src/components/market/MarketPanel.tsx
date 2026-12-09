import { useCallback, useEffect, useState } from "react";
import {
  ArrowDownToLine,
  ArrowUpFromLine,
  Coins,
  Package,
  RefreshCw,
  Store,
} from "lucide-react";
import { supabase } from "../../lib/supabase";

type TradeSide = "buy" | "sell";

type MarketGood = {
  code: string;
  name: string;
  branch: string;
  cargo_volume_m3: number;
  reference_price_credits: number;
  vocation_modifier: number;
  buy_price_credits: number;
  sell_price_credits: number;
  inventory_quantity: number;
  inventory_volume_m3: number;
};

type MarketTransaction = {
  id: string;
  side: TradeSide;
  good_name: string;
  quantity: number;
  unit_price_credits: number;
  total_credits: number;
  cargo_volume_m3: number;
  created_at: string;
};

type MarketState = {
  credits: number;
  cargo_capacity_m3: number;
  used_cargo_m3: number;
  free_cargo_m3: number;
  planet: {
    name: string;
    system_x: number;
    system_y: number;
    system_z: number;
    planet_number: number;
    vocation: string;
    secondary_vocations: string[];
  };
  goods: MarketGood[];
  transactions: MarketTransaction[];
};

type TradeResult = {
  side: TradeSide;
  good_code: string;
  good_name: string;
  quantity: number;
  unit_price_credits: number;
  total_credits: number;
  credits: number;
  used_cargo_m3: number;
  cargo_capacity_m3: number;
  free_cargo_m3: number;
};

const numberFormat = new Intl.NumberFormat("es-ES");
const volumeFormat = new Intl.NumberFormat("es-ES", {
  minimumFractionDigits: 0,
  maximumFractionDigits: 2,
});

const branchLabels: Record<string, string> = {
  agriculture: "Agricultura",
  mining: "Minería",
  warfare: "Armamento",
  science: "Ciencia",
  engineering: "Ingeniería",
};

function credits(value: number): string {
  return numberFormat.format(value);
}

function volume(value: number): string {
  return volumeFormat.format(value);
}

function marketErrorMessage(message: string): string {
  if (message.includes("SHIP_NOT_DOCKED_AT_PLANET")) {
    return "La nave debe estar acoplada a un planeta para comerciar.";
  }
  if (message.includes("INSUFFICIENT_CREDITS")) return "No tienes créditos suficientes.";
  if (message.includes("INSUFFICIENT_CARGO_CAPACITY")) return "La bodega no dispone de espacio suficiente.";
  if (message.includes("INSUFFICIENT_GOOD_INVENTORY")) return "No tienes esa cantidad disponible en la bodega.";
  if (message.includes("INVALID_QUANTITY")) return "Introduce una cantidad válida.";
  if (message.includes("SHIP_NOT_FOUND")) return "No se encontró una nave asociada a esta cuenta.";
  return "No se pudo completar la operación. Vuelve a intentarlo.";
}

export function MarketPanel({
  canTrade,
  onTransactionComplete,
}: {
  canTrade: boolean;
  onTransactionComplete: () => void;
}) {
  const [market, setMarket] = useState<MarketState | null>(null);
  const [loading, setLoading] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [quantities, setQuantities] = useState<Record<string, string>>({});
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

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
      setError(marketErrorMessage(loadError.message));
    } else {
      setMarket(data as unknown as MarketState);
    }
    setLoading(false);
  }, [canTrade]);

  useEffect(() => {
    void loadMarket();
  }, [loadMarket]);

  async function handleTrade(good: MarketGood, side: TradeSide) {
    const quantity = Number(quantities[good.code] ?? "1");
    if (!Number.isSafeInteger(quantity) || quantity <= 0) {
      setError("Introduce una cantidad válida.");
      return;
    }

    setBusy(\`\${good.code}:\${side}\`);
    setError(null);
    setNotice(null);

    const request = side === "buy"
      ? supabase.rpc("buy_market_good", { p_good_code: good.code, p_quantity: quantity })
      : supabase.rpc("sell_market_good", { p_good_code: good.code, p_quantity: quantity });

    const { data, error: tradeError } = await request;
    if (tradeError) {
      setError(marketErrorMessage(tradeError.message));
      setBusy(null);
      return;
    }

    const result = data as unknown as TradeResult;
    setNotice(
      \`\${side === "buy" ? "Compra" : "Venta"} registrada: \${quantity} · \${good.name} · \${credits(result.total_credits)} cr.\`,
    );
    await loadMarket();
    onTransactionComplete();
    setBusy(null);
  }

  if (!canTrade) {
    return (
      <section className="market-panel market-panel--locked">
        <div className="market-panel__locked-mark"><Store size={21} /></div>
        <p className="port-eyebrow">Comercio planetario</p>
        <h1>Mercado</h1>
        <p>El mercado solo está disponible cuando la nave está acoplada a un planeta y no tiene un embarque activo.</p>
      </section>
    );
  }

  if (loading && !market) {
    return (
      <section className="market-panel market-panel--loading">
        <span className="loading-label">Consultando mercado…</span>
      </section>
    );
  }

  if (!market) {
    return (
      <section className="market-panel market-panel--locked">
        <Store size={22} />
        <p className="port-eyebrow">Comercio planetario</p>
        <h1>Mercado</h1>
        <p className="market-panel__error" role="alert">{error ?? "No se pudo cargar el mercado."}</p>
        <button type="button" className="market-panel__secondary-button" onClick={() => void loadMarket()}>
          <RefreshCw size={13} /> Reintentar
        </button>
      </section>
    );
  }

  const cargoProgress = market.cargo_capacity_m3 > 0
    ? Math.min(100, (market.used_cargo_m3 / market.cargo_capacity_m3) * 100)
    : 0;

  return (
    <section className="market-panel">
      <header className="market-panel__header">
        <div>
          <p className="port-eyebrow">Comercio planetario</p>
          <h1>Mercado</h1>
          <p className="market-panel__planet">{market.planet.name}</p>
        </div>
        <button
          type="button"
          className="market-panel__refresh"
          aria-label="Actualizar mercado"
          title="Actualizar mercado"
          disabled={loading || busy !== null}
          onClick={() => void loadMarket()}
        >
          <RefreshCw size={15} />
        </button>
      </header>

      <div className="market-panel__summary">
        <div className="market-panel__metric market-panel__metric--credits">
          <span><Coins size={12} /> Créditos</span>
          <strong>{credits(market.credits)} cr.</strong>
        </div>
        <div className="market-panel__metric">
          <span><Package size={12} /> Bodega utilizada</span>
          <strong>{volume(market.used_cargo_m3)} / {volume(market.cargo_capacity_m3)} m³</strong>
        </div>
        <div className="market-panel__metric">
          <span>Disponible</span>
          <strong>{volume(market.free_cargo_m3)} m³</strong>
        </div>
      </div>

      <div className="market-panel__cargo-track" aria-label="Ocupación de la bodega">
        <span style={{ width: \`\${cargoProgress}%\` }} />
      </div>

      {error ? <p className="market-panel__error" role="alert">{error}</p> : null}
      {notice ? <p className="market-panel__notice" role="status">{notice}</p> : null}

      <div className="market-panel__goods">
        {market.goods.map((good) => {
          const quantity = Number(quantities[good.code] ?? "1");
          const validQuantity = Number.isSafeInteger(quantity) && quantity > 0;
          const canBuy = validQuantity
            && market.credits >= good.buy_price_credits * quantity
            && market.free_cargo_m3 + 0.000001 >= good.cargo_volume_m3 * quantity;
          const canSell = validQuantity && good.inventory_quantity >= quantity;

          return (
            <article className="market-good" key={good.code}>
              <div className="market-good__heading">
                <div>
                  <h2>{good.name}</h2>
                  <span className="market-good__branch">{branchLabels[good.branch] ?? good.branch}</span>
                </div>
                <div className="market-good__stock">
                  <span>En bodega</span>
                  <strong>{good.inventory_quantity}</strong>
                </div>
              </div>

              <div className="market-good__prices">
                <div>
                  <span>Compra / unidad</span>
                  <strong>{credits(good.buy_price_credits)} cr.</strong>
                </div>
                <div>
                  <span>Venta / unidad</span>
                  <strong>{credits(good.sell_price_credits)} cr.</strong>
                </div>
                <div>
                  <span>Volumen</span>
                  <strong>{volume(good.cargo_volume_m3)} m³</strong>
                </div>
              </div>

              <div className="market-good__actions">
                <label>
                  <span>Unidades</span>
                  <input
                    aria-label={\`Cantidad de \${good.name}\`}
                    type="number"
                    min="1"
                    max="10000000"
                    step="1"
                    inputMode="numeric"
                    value={quantities[good.code] ?? "1"}
                    disabled={busy !== null}
                    onChange={(event) => setQuantities((current) => ({
                      ...current,
                      [good.code]: event.target.value,
                    }))}
                  />
                </label>
                <button
                  type="button"
                  className="market-good__button market-good__button--buy"
                  disabled={busy !== null || !canBuy}
                  onClick={() => void handleTrade(good, "buy")}
                >
                  <ArrowDownToLine size={13} />
                  {busy === \`\${good.code}:buy\` ? "Comprando…" : "Comprar"}
                </button>
                <button
                  type="button"
                  className="market-good__button market-good__button--sell"
                  disabled={busy !== null || !canSell}
                  onClick={() => void handleTrade(good, "sell")}
                >
                  <ArrowUpFromLine size={13} />
                  {busy === \`\${good.code}:sell\` ? "Vendiendo…" : "Vender"}
                </button>
              </div>
            </article>
          );
        })}
      </div>

      <section className="market-panel__history">
        <div className="market-panel__history-heading">
          <h2>Últimos movimientos</h2>
          <span>{market.transactions.length}</span>
        </div>
        {market.transactions.length === 0 ? (
          <p className="market-panel__empty">Todavía no hay operaciones.</p>
        ) : (
          <div className="market-panel__history-list">
            {market.transactions.map((transaction) => (
              <div className="market-panel__history-row" key={transaction.id}>
                <span className={transaction.side === "buy" ? "is-buy" : "is-sell"}>
                  {transaction.side === "buy" ? "Compra" : "Venta"}
                </span>
                <strong>{transaction.quantity} · {transaction.good_name}</strong>
                <span>{credits(transaction.total_credits)} cr.</span>
                <time dateTime={transaction.created_at}>
                  {new Date(transaction.created_at).toLocaleString("es-ES", {
                    day: "2-digit",
                    month: "2-digit",
                    hour: "2-digit",
                    minute: "2-digit",
                  })}
                </time>
              </div>
            ))}
          </div>
        )}
      </section>
    </section>
  );
}