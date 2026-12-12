import { useCallback, useEffect, useMemo, useRef, useState, type CSSProperties } from "react";
import {
  ArrowDownToLine,
  Banknote,
  BanknoteArrowDown,
  BanknoteArrowUp,
  CircleStar,
  Clock3,
  CreditCard,
  HandCoins,
  Minus,
  PiggyBank,
  RotateCwFadingClock,
  Triangle,
  Wallet,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";

type Deposit = {
  id: string;
  system_name: string;
  system_x: number;
  system_y: number;
  system_z: number;
  principal_credits: number;
  interest_earned_credits: number;
  total_credits: number;
  next_interest_at: string;
  created_at: string;
};

type Loan = {
  id: string;
  system_name: string;
  system_x: number;
  system_y: number;
  system_z: number;
  original_principal_credits: number;
  principal_outstanding_credits: number;
  interest_outstanding_credits: number;
  interest_charged_credits: number;
  total_outstanding_credits: number;
  next_interest_at: string;
  grace_period_ends_at: string;
  created_at: string;
};

type BankOverview = {
  ship_credits: number;
  current_bank: {
    system_x: number;
    system_y: number;
    system_z: number;
    system_name: string;
    is_transit_destination: boolean;
    treasury_credits: number;
    deposit_interest_rate_percent: number;
    loan_interest_rate_percent: number;
    deposit_rate_direction: "up" | "down" | "stable";
    loan_rate_direction: "up" | "down" | "stable";
    weekly_comparison_ready: boolean;
    max_loan_credits: number;
    current_debt_credits: number;
    available_loan_credits: number;
    loan_grace_period_hours: number;
  };
  total_deposits_credits: number;
  total_debt_credits: number;
  deposits: Deposit[];
  loans: Loan[];
};

type Transaction = {
  occurred_at: string;
  event_type: string;
  description: string;
  flow_type: "income" | "expense" | "transfer";
  amount_credits: number;
  cash_delta_credits: number;
};

type FinancialOverview = { transactions: Transaction[] };
type Product = "loans" | "deposits";
type View = "bank" | "history";
type Operation = "deposit" | "withdraw" | "loan" | "repay";

const money = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 0 });
const formatCredits = (value: number) => money.format(value).split(".").join(" ");

function CreditAmount({ value, iconSize = 10 }: { value: number; iconSize?: number }) {
  const formatted = formatCredits(value);
  return (
    <span className="finance-credit-amount" role="img" aria-label={formatted + " créditos"}>
      {formatted}
      <CircleStar size={iconSize} strokeWidth={1.8} aria-hidden="true" />
    </span>
  );
}
const fmtDate = (value: string) =>
  new Date(value).toLocaleString("es-ES", {
    day: "2-digit",
    month: "short",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });

const sameSystem = (
  item: { system_x: number; system_y: number; system_z: number },
  bank: BankOverview["current_bank"],
) =>
  item.system_x === bank.system_x &&
  item.system_y === bank.system_y &&
  item.system_z === bank.system_z;

function timeRemaining(target: string, now: number) {
  const ms = Math.max(0, new Date(target).getTime() - now);
  const hours = Math.floor(ms / 3_600_000);
  const minutes = Math.floor((ms % 3_600_000) / 60_000);
  const seconds = Math.floor((ms % 60_000) / 1_000);
  return (
    String(hours).padStart(2, "0") + ":" +
    String(minutes).padStart(2, "0") + ":" +
    String(seconds).padStart(2, "0")
  );
}

function RateCard({
  label,
  value,
  direction,
}: {
  label: string;
  value: number;
  direction: "up" | "down" | "stable";
}) {
  const TrendIcon = direction === "stable" ? Minus : Triangle;
  return (
    <div className={"finance-rate finance-rate--" + direction}>
      <strong className="finance-rate__value">
        <TrendIcon
          className={direction === "down" ? "finance-rate__triangle-down" : undefined}
          size={12}
          strokeWidth={2.5}
        />
        {value.toFixed(2)}%
      </strong>
      <span className="finance-rate__label">{label}</span>
    </div>
  );
}

function TransactionList({ items }: { items: Transaction[] }) {
  if (!items.length) {
    return <p className="finance-empty">Todavía no hay movimientos bancarios registrados.</p>;
  }

  return (
    <div className="finance-history-list">
      {items.map((item, index) => (
        <article
          className="finance-history-row"
          key={item.event_type + "-" + item.occurred_at + "-" + index}
        >
          <span className={"finance-history-row__marker finance-history-row__marker--" + item.flow_type} />
          <div className="finance-history-row__details">
            <strong>{item.description}</strong>
            <span>{fmtDate(item.occurred_at)}</span>
          </div>
          <strong className={"finance-history-row__amount finance-history-row__amount--" + item.flow_type}>
            {item.flow_type === "income" ? "+" : item.flow_type === "expense" ? "−" : ""}
            <CreditAmount value={item.amount_credits} />
          </strong>
        </article>
      ))}
    </div>
  );
}

function errorMessage(error: unknown) {
  const message = error && typeof error === "object" && "message" in error
    ? String((error as { message?: unknown }).message ?? "")
    : typeof error === "string" ? error : "";

  if (message.includes("INSUFFICIENT_CREDITS")) return "La nave no dispone de créditos suficientes.";
  if (message.includes("INSUFFICIENT_TREASURY_LIQUIDITY")) return "La tesorería del sistema no tiene liquidez suficiente.";
  if (message.includes("BANK_LOAN_LIMIT_EXCEEDED")) return "La cantidad supera el límite de préstamo disponible.";
  if (message.includes("BANK_ACTIVE_LOAN_EXISTS")) return "Ya existe una deuda activa en este sistema.";
  if (message.includes("ACTIVE_CARRIER_BOOKING_PREVENTS_LOAN")) return "No puedes solicitar un préstamo con un embarque activo.";
  if (message.includes("BANK_CONTEXT_CHANGED_RETRY")) return "La ubicación de la nave cambió. Actualiza e inténtalo de nuevo.";
  if (message.includes("WITHDRAWAL_EXCEEDS_DEPOSIT_BALANCE")) return "La retirada supera el saldo de este depósito.";
  if (message.includes("BANK_DEPOSIT_NOT_FOUND")) return "No se encontró el depósito seleccionado.";
  if (message.includes("BANK_LOAN_NOT_FOUND")) return "No se encontró la deuda activa.";
  if (message.includes("INVALID_AMOUNT")) return "Introduce una cantidad válida.";
  return backendErrorMessage(error, "No se pudo completar la operación financiera.");
}

export function BankPanel({ onBankChanged }: { onBankChanged: () => void }) {
  const [bank, setBank] = useState<BankOverview | null>(null);
  const [finance, setFinance] = useState<FinancialOverview | null>(null);
  const [view, setView] = useState<View>("bank");
  const [product, setProduct] = useState<Product>("deposits");
  const [selectedDepositId, setSelectedDepositId] = useState("");
  const [depositAmount, setDepositAmount] = useState(1_000);
  const [interestWithdrawAmount, setInterestWithdrawAmount] = useState(0);
  const [loanAmount, setLoanAmount] = useState(1_000);
  const [now, setNow] = useState(Date.now());
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<Operation | "withdraw-all" | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const productViewportRef = useRef<HTMLDivElement>(null);

  const load = useCallback(async () => {
    setLoading(true);
    const [bankResult, financeResult] = await Promise.all([
      supabase.rpc("get_bank_overview"),
      supabase.rpc("get_bank_financial_overview", { p_days: 30 }),
    ]);

    if (bankResult.error || financeResult.error) {
      setBank(null);
      setFinance(null);
      setError(errorMessage(bankResult.error ?? financeResult.error));
      setLoading(false);
      return;
    }

    const nextBank = bankResult.data as unknown as BankOverview;
    const nextFinance = financeResult.data as unknown as FinancialOverview;
    const localDeposits = nextBank.deposits.filter((deposit) =>
      sameSystem(deposit, nextBank.current_bank),
    );
    setBank(nextBank);
    setFinance(nextFinance);
    setSelectedDepositId((current) =>
      localDeposits.some((deposit) => deposit.id === current)
        ? current
        : localDeposits[0]?.id ?? "",
    );
    setDepositAmount((current) => Math.max(0, Math.min(current, nextBank.ship_credits)));
    setLoanAmount((current) =>
      Math.max(0, Math.min(current, nextBank.current_bank.available_loan_credits)),
    );
    setError(null);
    setLoading(false);
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 1_000);
    return () => window.clearInterval(timer);
  }, []);

  useEffect(() => {
    const viewport = productViewportRef.current;
    const selected = viewport?.querySelector<HTMLElement>(
      '[data-finance-product="deposits"]',
    );
    if (viewport && selected) {
      viewport.scrollTo({
        left: selected.offsetLeft + selected.offsetWidth / 2 - viewport.clientWidth / 2,
        behavior: "auto",
      });
    }
  }, []);

  const currentDeposits = useMemo(
    () => bank?.deposits.filter((deposit) => bank && sameSystem(deposit, bank.current_bank)) ?? [],
    [bank],
  );
  const currentLoan = useMemo(
    () => bank?.loans.find((loan) => bank && sameSystem(loan, bank.current_bank)) ?? null,
    [bank],
  );
  const isLoanInterestDue = currentLoan !== null &&
    now >= new Date(currentLoan.next_interest_at).getTime();

  useEffect(() => {
    if (!isLoanInterestDue) return;
    void load();
    const timer = window.setInterval(() => void load(), 60_000);
    return () => window.clearInterval(timer);
  }, [isLoanInterestDue, currentLoan?.id, currentLoan?.next_interest_at, load]);
  const selectedDeposit =
    currentDeposits.find((deposit) => deposit.id === selectedDepositId) ??
    currentDeposits[0] ??
    null;
  const selectedDepositNumber = selectedDeposit
    ? currentDeposits.findIndex((deposit) => deposit.id === selectedDeposit.id) + 1
    : 0;
  const nextDepositInterest = currentDeposits.reduce<string | null>((next, deposit) => {
    if (!next || new Date(deposit.next_interest_at).getTime() < new Date(next).getTime()) {
      return deposit.next_interest_at;
    }
    return next;
  }, null);

  async function runOperation(
    operation: Operation | "withdraw-all",
    amount: number,
    depositId?: string,
  ) {
    if (!bank || busy) return;
    if (!Number.isSafeInteger(amount) || amount <= 0) {
      setError("Introduce una cantidad entera y positiva.");
      return;
    }
    if ((operation === "withdraw" || operation === "withdraw-all") && !depositId) {
      setError("Selecciona un depósito.");
      return;
    }
    if (operation === "loan" && currentLoan) {
      setError("Ya existe una deuda activa en este sistema.");
      return;
    }
    if (operation === "repay" && !currentLoan) return;

    setBusy(operation);
    setError(null);
    setNotice(null);

    const result =
      operation === "deposit"
        ? await supabase.rpc("deposit_bank_credits", { p_amount: amount })
        : operation === "withdraw" || operation === "withdraw-all"
          ? await supabase.rpc("withdraw_bank_deposit", {
              p_deposit_id: depositId!,
              p_amount: amount,
            })
          : operation === "loan"
            ? await supabase.rpc("request_bank_loan", { p_amount: amount })
            : await supabase.rpc("repay_bank_loan", {
                p_loan_id: currentLoan!.id,
                p_amount: amount,
              });

    if (result.error) {
      setError(errorMessage(result.error));
      setBusy(null);
      return;
    }

    const messages: Record<Operation | "withdraw-all", string> = {
      deposit: "Depósito realizado.",
      withdraw: "Interés retirado.",
      "withdraw-all": "Depósito retirado por completo.",
      loan: "Préstamo concedido. Dispones de 48 horas sin intereses.",
      repay: "Amortización realizada.",
    };
    setNotice(messages[operation]);
    if (operation === "deposit") setDepositAmount(0);
    if (operation === "withdraw" || operation === "withdraw-all") {
      setInterestWithdrawAmount(0);
    }
    await load();
    onBankChanged();
    setBusy(null);
  }

  if (loading && !bank) {
    return (
      <section className="finance-loading">
        <PiggyBank size={18} />
        <span className="loading-label">Consultando banco del sistema…</span>
      </section>
    );
  }

  if (!bank || !finance) {
    return (
      <section className="finance-loading">
        <PiggyBank size={18} />
        <span className="finance-loading__message">{error ?? "Datos bancarios no disponibles."}</span>
        <button type="button" className="finance-retry" onClick={() => void load()}>Reintentar</button>
      </section>
    );
  }

  const current = bank.current_bank;
  const axis = (coordinate: number) =>
    (coordinate < 0 ? "-" : "") + String.fromCharCode(65 + Math.abs(coordinate));
  const coordinateLabel =
    "[" + axis(current.system_x) + ", " + axis(current.system_y) + ", " + axis(current.system_z) + "]";
  const maximumLoan = Math.max(
    0,
    Math.min(current.available_loan_credits, current.treasury_credits),
  );
  const displayedLoanAmount = Math.min(loanAmount, maximumLoan);
  const displayedDepositAmount = Math.min(depositAmount, bank.ship_credits);
  const displayedInterestAmount = selectedDeposit
    ? Math.min(interestWithdrawAmount, selectedDeposit.interest_earned_credits)
    : 0;
  const depositProgress = bank.ship_credits > 0
    ? displayedDepositAmount / bank.ship_credits * 100
    : 0;
  const loanProgress = maximumLoan > 0 ? displayedLoanAmount / maximumLoan * 100 : 0;
  const interestProgress =
    selectedDeposit && selectedDeposit.interest_earned_credits > 0
      ? displayedInterestAmount / selectedDeposit.interest_earned_credits * 100
      : 0;
  const history = finance.transactions.filter(
    (transaction) => !transaction.event_type.startsWith("market_"),
  );

  function selectProduct(nextProduct: Product) {
    setProduct(nextProduct);
    setError(null);
    setNotice(null);
    const viewport = productViewportRef.current;
    const selected = viewport?.querySelector<HTMLElement>(
      '[data-finance-product="' + nextProduct + '"]',
    );
    if (viewport && selected) {
      viewport.scrollTo({
        left: selected.offsetLeft + selected.offsetWidth / 2 - viewport.clientWidth / 2,
        behavior: "smooth",
      });
    }
  }

  return (
    <section className="finance-panel">
      <header className="finance-heading">
        <div className="finance-heading__title">
          <PiggyBank size={16} />
          <strong>Finanzas</strong>
        </div>
        <button
          type="button"
          className="finance-view-toggle"
          aria-label={view === "bank" ? "Abrir historial bancario" : "Volver al banco del sistema"}
          title={view === "bank" ? "Historial" : "Banco del sistema"}
          aria-pressed={view === "history"}
          onClick={() => {
            setView((currentView) => currentView === "bank" ? "history" : "bank");
            setError(null);
            setNotice(null);
          }}
        >
          {view === "bank" ? <RotateCwFadingClock size={19} /> : <HandCoins size={19} />}
        </button>
      </header>

      {view === "history" ? (
        <main className="finance-main finance-main--history">
          <div className="finance-section-heading">
            <div>
              <span>Registro bancario · últimos 30 días</span>
              <h2>Historial</h2>
            </div>
            <span className="finance-history-count">{history.length} mov.</span>
          </div>
          <TransactionList items={history} />
        </main>
      ) : (
        <>
          <div className="finance-bank-fixed">
            <div className="finance-treasury-summary">
              <section className="finance-treasury">
                <span className="finance-treasury__label">Tesorería de {coordinateLabel}</span>
                <div className="finance-treasury__amount">
                  <strong>{formatCredits(current.treasury_credits)}</strong>
                  <CircleStar size={19} strokeWidth={1.8} aria-hidden="true" />
                </div>
              </section>

              <div className="finance-rates">
                <RateCard
                  label="Interés de depósito"
                  value={current.deposit_interest_rate_percent}
                  direction={current.deposit_rate_direction}
                />
                <RateCard
                  label="Interés de préstamo"
                  value={current.loan_interest_rate_percent}
                  direction={current.loan_rate_direction}
                />
              </div>
            </div>

            <div
              ref={productViewportRef}
              className="finance-products"
              role="group"
              aria-label="Productos bancarios. Desliza para cambiar."
              onScroll={(event) => {
                const viewport = event.currentTarget;
                const center = viewport.getBoundingClientRect().left + viewport.clientWidth / 2;
                const items = Array.from(
                  viewport.querySelectorAll<HTMLElement>("[data-finance-product]"),
                );
                let nearest: Product = product;
                let nearestDistance = Number.POSITIVE_INFINITY;
                for (const item of items) {
                  const itemBounds = item.getBoundingClientRect();
                  const itemCenter = itemBounds.left + itemBounds.width / 2;
                  const distance = Math.abs(itemCenter - center);
                  if (distance < nearestDistance) {
                    nearestDistance = distance;
                    nearest = item.dataset.financeProduct === "loans" ? "loans" : "deposits";
                  }
                }
                setProduct((currentProduct) =>
                  currentProduct === nearest ? currentProduct : nearest,
                );
              }}
            >
              <button
                type="button"
                data-finance-product="loans"
                className={"finance-product" + (product === "loans" ? " is-active" : "")}
                aria-label="Préstamos"
                title="Préstamos"
                aria-pressed={product === "loans"}
                onClick={() => selectProduct("loans")}
              >
                <BanknoteArrowDown size={19} strokeWidth={1.8} />
              </button>
              <button
                type="button"
                data-finance-product="deposits"
                className={"finance-product" + (product === "deposits" ? " is-active" : "")}
                aria-label="Depósitos"
                title="Depósitos"
                aria-pressed={product === "deposits"}
                onClick={() => selectProduct("deposits")}
              >
                <BanknoteArrowUp size={19} strokeWidth={1.8} />
              </button>
            </div>
          </div>

          <main className="finance-main">
            {error ? <p className="finance-error" role="alert">{error}</p> : null}
            {notice ? <p className="finance-notice" role="status">{notice}</p> : null}

            {product === "loans" ? (
              currentLoan ? (
                <article className="finance-product-body">
                  <div className="finance-watermark" aria-hidden="true">
                    <CreditCard size={54} strokeWidth={1.4} />
                  </div>
                  <div className="finance-countdown">
                    <Clock3 size={14} />
                    <div>
                      <span>
                        {now < new Date(currentLoan.grace_period_ends_at).getTime()
                          ? "Período sin intereses"
                          : "Próximo cobro de intereses"}
                      </span>
                      <strong>
                        {timeRemaining(
                          now < new Date(currentLoan.grace_period_ends_at).getTime()
                            ? currentLoan.grace_period_ends_at
                            : currentLoan.next_interest_at,
                          now,
                        )}
                      </strong>
                    </div>
                  </div>
                  <div className="finance-debt-card">
                    <span>Deuda activa en este sistema</span>
                    <strong className="finance-debt-card__total">
                      <CreditAmount value={currentLoan.total_outstanding_credits} iconSize={13} />
                    </strong>
                    <div className="finance-debt-card__details">
                      <span>Capital <CreditAmount value={currentLoan.principal_outstanding_credits} /></span>
                      <span>Intereses <CreditAmount value={currentLoan.interest_charged_credits} /></span>
                    </div>
                  </div>
                  <button
                    type="button"
                    className="finance-primary-button finance-primary-button--center"
                    disabled={
                      busy !== null ||
                      bank.ship_credits < currentLoan.total_outstanding_credits
                    }
                    onClick={() =>
                      void runOperation("repay", currentLoan.total_outstanding_credits)
                    }
                  >
                    {busy === "repay" ? "Procesando…" : "Amortizar"}
                  </button>
                  {bank.ship_credits < currentLoan.total_outstanding_credits ? (
                    <small className="finance-insufficient">
                      Créditos disponibles en la nave: <CreditAmount value={bank.ship_credits} />
                    </small>
                  ) : null}
                </article>
              ) : (
                <article className="finance-product-body">
                  <div className="finance-watermark" aria-hidden="true">
                    <CreditCard size={54} strokeWidth={1.4} />
                  </div>
                  <div className="finance-product-heading">
                    <strong>Solicitud de préstamo</strong>
                    <span>Límite: <CreditAmount value={maximumLoan} /></span>
                  </div>
                  <div className="finance-range-card">
                    <label className="finance-range">
                      <span className="finance-range__amount">
                        <strong><CreditAmount value={displayedLoanAmount} /></strong>
                      </span>
                      <input
                        type="range"
                        min={maximumLoan > 0 ? 1 : 0}
                        max={Math.max(1, maximumLoan)}
                        step="1"
                        value={displayedLoanAmount}
                        disabled={maximumLoan <= 0 || busy !== null}
                        style={{ "--finance-range-progress": loanProgress + "%" } as CSSProperties}
                        onChange={(event) => setLoanAmount(Number(event.target.value))}
                      />
                    </label>
                    <button
                      type="button"
                      className="finance-primary-button"
                      disabled={busy !== null || maximumLoan <= 0 || displayedLoanAmount <= 0}
                      onClick={() => void runOperation("loan", displayedLoanAmount)}
                    >
                      {busy === "loan" ? "…" : "Solicitar"}
                    </button>
                  </div>
                  <p className="finance-note">48 h sin intereses · después, interés cada 18 h.</p>
                </article>
              )
            ) : (
              <>
                <article className="finance-product-body">
                  <div className="finance-watermark" aria-hidden="true">
                    <Wallet size={54} strokeWidth={1.4} />
                  </div>
                  <div className="finance-product-heading">
                    <strong>Nuevo depósito</strong>
                    <span>Disponible: <CreditAmount value={bank.ship_credits} /></span>
                  </div>
                  <div className="finance-range-card">
                    <label className="finance-range">
                      <span className="finance-range__amount">
                        <strong><CreditAmount value={displayedDepositAmount} /></strong>
                      </span>
                      <input
                        type="range"
                        min={bank.ship_credits > 0 ? 1 : 0}
                        max={Math.max(1, bank.ship_credits)}
                        step="1"
                        value={displayedDepositAmount}
                        disabled={bank.ship_credits <= 0 || busy !== null}
                        style={{ "--finance-range-progress": depositProgress + "%" } as CSSProperties}
                        onChange={(event) => setDepositAmount(Number(event.target.value))}
                      />
                    </label>
                    <button
                      type="button"
                      className="finance-primary-button"
                      disabled={busy !== null || bank.ship_credits <= 0 || displayedDepositAmount <= 0}
                      onClick={() => void runOperation("deposit", displayedDepositAmount)}
                    >
                      {busy === "deposit" ? "…" : "Depositar"}
                    </button>
                  </div>
                </article>

                <div className="finance-countdown-inline">
                  <Clock3 size={13} />
                  <span>Próximo interés</span>
                  <strong>
                    {nextDepositInterest ? timeRemaining(nextDepositInterest, now) : "—"}
                  </strong>
                </div>

                <div className="finance-deposit-list" aria-label="Depósitos activos del sistema">
                  {currentDeposits.length ? currentDeposits.map((deposit, index) => (
                    <button
                      type="button"
                      className={
                        "finance-deposit-option" +
                        (deposit.id === selectedDeposit?.id ? " is-active" : "")
                      }
                      key={deposit.id}
                      aria-pressed={deposit.id === selectedDeposit?.id}
                      onClick={() => {
                        setSelectedDepositId(deposit.id);
                        setInterestWithdrawAmount(0);
                        setError(null);
                        setNotice(null);
                      }}
                    >
                      <Banknote size={15} />
                      <span className="finance-deposit-option__text">
                        <strong>Depósito {index + 1}</strong>
                        <small>Capital <CreditAmount value={deposit.principal_credits} /></small>
                      </span>
                      <strong className="finance-deposit-option__amount">
                        <CreditAmount value={deposit.total_credits} />
                      </strong>
                    </button>
                  )) : (
                    <p className="finance-empty">No hay depósitos activos en este sistema.</p>
                  )}
                </div>

                {selectedDeposit ? (
                  <article className="finance-product-body">
                    <div className="finance-watermark" aria-hidden="true">
                      <Banknote size={54} strokeWidth={1.4} />
                    </div>
                    <div className="finance-product-heading">
                      <strong>Depósito {selectedDepositNumber}</strong>
                      <span>Capital: <CreditAmount value={selectedDeposit.principal_credits} /></span>
                    </div>
                    <div className="finance-deposit-balance">
                      <span>Interés acumulado</span>
                      <strong><CreditAmount value={selectedDeposit.interest_earned_credits} /></strong>
                    </div>
                    <div className="finance-withdraw-grid">
                      <input
                        aria-label="Cantidad de intereses a retirar"
                        type="number"
                        min="1"
                        max={selectedDeposit.interest_earned_credits}
                        placeholder="Cantidad a retirar"
                        value={interestWithdrawAmount || ""}
                        onChange={(event) =>
                          setInterestWithdrawAmount(
                            Math.max(
                              0,
                              Math.min(
                                selectedDeposit.interest_earned_credits,
                                Math.floor(Number(event.target.value) || 0),
                              ),
                            ),
                          )
                        }
                      />
                      <button
                        type="button"
                        className="finance-primary-button"
                        disabled={busy !== null || displayedInterestAmount <= 0}
                        onClick={() =>
                          void runOperation(
                            "withdraw",
                            displayedInterestAmount,
                            selectedDeposit.id,
                          )
                        }
                      >
                        {busy === "withdraw" ? "…" : "Retirar"}
                      </button>
                    </div>
                    <div className="finance-range-card finance-range-card--interest">
                      <label className="finance-range">
                        <span className="finance-range__amount">
                          <strong>
                            Acumulado <CreditAmount value={selectedDeposit.interest_earned_credits} /> / Retirar <CreditAmount value={displayedInterestAmount} />
                          </strong>
                        </span>
                        <input
                          type="range"
                          min="0"
                          max={Math.max(1, selectedDeposit.interest_earned_credits)}
                          step="1"
                          value={displayedInterestAmount}
                          disabled={
                            selectedDeposit.interest_earned_credits <= 0 || busy !== null
                          }
                          style={{ "--finance-range-progress": interestProgress + "%" } as CSSProperties}
                          onChange={(event) =>
                            setInterestWithdrawAmount(Number(event.target.value))
                          }
                        />
                      </label>
                      <button
                        type="button"
                        className="finance-withdraw-all"
                        disabled={busy !== null || selectedDeposit.total_credits <= 0}
                        onClick={() =>
                          void runOperation(
                            "withdraw-all",
                            selectedDeposit.total_credits,
                            selectedDeposit.id,
                          )
                        }
                      >
                        <ArrowDownToLine size={13} />
                        {busy === "withdraw-all" ? "Procesando…" : "Retirar todo"}
                        <strong><CreditAmount value={selectedDeposit.total_credits} /></strong>
                      </button>
                    </div>
                  </article>
                ) : null}
              </>
            )}
          </main>
        </>
      )}
    </section>
  );
}
