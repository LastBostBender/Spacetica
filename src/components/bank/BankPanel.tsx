import { useCallback, useEffect, useMemo, useState, type CSSProperties } from "react";
import {
  ArrowDownToLine,
  BanknoteArrowDown,
  Clock3,
  History,
  LoaderCircle,
  Minus,
  PiggyBank,
  Triangle,
  Wallet,
  WalletCards,
} from "lucide-react";
import { supabase } from "../../lib/supabase";
import { backendErrorMessage } from "../../lib/backendErrors";
import { ModuleHeader } from "../ModuleHeader";
import { ModuleLoadingState } from "../ModuleLoadingState";
import { CreditAmount } from "../CreditAmount";
import { formatCredits } from "../../lib/credits";
import { useAuth } from "../../hooks/useAuth";

type Deposit = {
  id: string;
  system_name: string;
  system_x: number;
  system_y: number;
  system_z: number;
  principal_credits: number;
  interest_earned_credits: number;
  total_credits: number;
  deposit_interest_rate_percent: number;
  deposit_rate_direction: "up" | "down" | "stable";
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
  server_time: string;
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
type SalaryDebt = {
  crew_member_id: string;
  personal_name: string;
  salary_arrears_credits: number;
};
type SalaryDebtOverview = {
  debts: SalaryDebt[];
};
type View = "bank" | "history";
type Operation = "deposit" | "withdraw" | "loan" | "repay";

const interestRateNumberFormat = new Intl.NumberFormat("es-ES", {
  minimumSignificantDigits: 4,
  maximumSignificantDigits: 4,
});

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

const systemCoordinates = (system: {
  system_x: number;
  system_y: number;
  system_z: number;
}) => {
  const axis = (coordinate: number) =>
    (coordinate < 0 ? "-" : "") + String.fromCharCode(65 + Math.abs(coordinate));
  return "[" + axis(system.system_x) + ", " + axis(system.system_y) + ", " +
    axis(system.system_z) + "]";
};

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
  favorableDirection,
}: {
  label: string;
  value: number;
  direction: "up" | "down" | "stable";
  favorableDirection: "up" | "down";
}) {
  const TrendIcon = direction === "stable" ? Minus : Triangle;
  const colorTrend = direction === "stable"
    ? "stable"
    : direction === favorableDirection ? "favorable" : "unfavorable";
  return (
    <div className={"finance-rate finance-rate--" + direction + " finance-rate--" + colorTrend}>
      <strong className="finance-rate__value">
        <TrendIcon
          className={direction === "down" ? "finance-rate__triangle-down" : undefined}
          size={12}
          strokeWidth={2.5}
        />
        {interestRateNumberFormat.format(value)}%
      </strong>
      <span className="finance-rate__label">{label}</span>
    </div>
  );
}

function TransactionList({ items }: { items: Transaction[] }) {
  if (!items.length) {
    return <p className="finance-empty">Todavía no hay movimientos financieros registrados.</p>;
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


function OutstandingLoanTicket({
  loan,
  shipCredits,
  now,
  busy,
  expanded,
  onToggle,
  onRepay,
}: {
  loan: Loan;
  shipCredits: number;
  now: number;
  busy: boolean;
  expanded: boolean;
  onToggle: () => void;
  onRepay: () => void;
}) {
  const inGracePeriod = now < new Date(loan.grace_period_ends_at).getTime();
  return (
    <article className={"finance-deposit-ticket finance-loan-ticket" + (expanded ? " is-expanded" : "")}>
      <button
        type="button"
        className="finance-deposit-ticket__summary"
        aria-expanded={expanded}
        aria-controls={"bank-loan-details-" + loan.id}
        onClick={onToggle}
      >
        <span className="finance-deposit-ticket__system">
          <BanknoteArrowDown size={18} strokeWidth={1.8} />
          <strong>Préstamo en {systemCoordinates(loan)}</strong>
        </span>
        <span className="finance-deposit-ticket__summary-values">
          <span>
            <small>Capital</small>
            <strong><CreditAmount value={loan.principal_outstanding_credits} iconSize={8} /></strong>
          </span>
          <span>
            <small>Interés pendiente</small>
            <strong><CreditAmount value={loan.interest_outstanding_credits} iconSize={8} /></strong>
          </span>
        </span>
      </button>
      {expanded ? (
        <div className="finance-deposit-ticket__details finance-loan-ticket__details" id={"bank-loan-details-" + loan.id}>
          <div className="finance-countdown">
            <Clock3 size={13} />
            <div>
              <span>{inGracePeriod ? "Período sin intereses" : "Próximo cobro de intereses"}</span>
              <strong>{timeRemaining(inGracePeriod ? loan.grace_period_ends_at : loan.next_interest_at, now)}</strong>
            </div>
          </div>
          <div className="finance-loan-ticket__balance">
            <span>Saldo pendiente</span>
            <strong><CreditAmount value={loan.total_outstanding_credits} iconSize={9} /></strong>
          </div>
          <button
            type="button"
            className="finance-deposit-ticket__withdraw finance-loan-ticket__repay"
            disabled={busy || shipCredits < loan.total_outstanding_credits}
            onClick={onRepay}
          >
            {busy ? "Procesando…" : <>Amortizar <CreditAmount value={loan.total_outstanding_credits} iconSize={8} /></>}
          </button>
          {shipCredits < loan.total_outstanding_credits ? (
            <small className="finance-insufficient">
              Créditos disponibles: <CreditAmount value={shipCredits} />
            </small>
          ) : null}
        </div>
      ) : null}
    </article>
  );
}

export function BankPanel({
  onBankChanged,
  now,
  planetName,
  systemCoordinate,
}: {
  onBankChanged: () => void;
  now: number;
  planetName: string;
  systemCoordinate: string;
}) {
  const { user } = useAuth();
  const userId = user?.id ?? null;
  const [bank, setBank] = useState<BankOverview | null>(null);
  const [salaryDebtOverview, setSalaryDebtOverview] = useState<SalaryDebtOverview>({
    debts: [],
  });
  const [payingSalaryMemberId, setPayingSalaryMemberId] = useState<string | null>(null);
  const [finance, setFinance] = useState<FinancialOverview | null>(null);
  const [view, setView] = useState<View>("bank");
  const [expandedLoan, setExpandedLoan] = useState(false);
  const [expandedRemoteLoanId, setExpandedRemoteLoanId] = useState("");
  const [expandedDepositId, setExpandedDepositId] = useState("");
  const [depositAmount, setDepositAmount] = useState(1_000);
  const [interestWithdrawAmount, setInterestWithdrawAmount] = useState(0);
  const [loanAmount, setLoanAmount] = useState(1_000);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<Operation | "withdraw-all" | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    const [bankResult, financeResult, salaryDebtResult] = await Promise.all([
      supabase.rpc("get_bank_overview"),
      supabase.rpc("get_bank_financial_overview"),
      supabase.rpc("get_crew_salary_debts"),
    ]);

    if (bankResult.error || financeResult.error || salaryDebtResult.error) {
      setBank(null);
      setFinance(null);
      setError(errorMessage(bankResult.error ?? financeResult.error));
      setLoading(false);
      return;
    }

    const nextBank = bankResult.data as unknown as BankOverview;
    const nextFinance = financeResult.data as unknown as FinancialOverview;
    const nextSalaryDebt = salaryDebtResult.data as unknown as SalaryDebtOverview;
    setBank(nextBank);
    setFinance(nextFinance);
    setSalaryDebtOverview(nextSalaryDebt);
    setExpandedDepositId((current) =>
      nextBank.deposits.some((deposit) => deposit.id === current) ? current : "",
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
    if (!userId) return;

    const channel = supabase
      .channel("finance-crew-debts:" + userId)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "crew_members",
          filter: "owner_player_id=eq." + userId,
        },
        () => {
          void load();
        },
      )
      .subscribe();

    return () => {
      void supabase.removeChannel(channel);
    };
  }, [load, userId]);

  const allDeposits = useMemo(() => bank?.deposits ?? [], [bank]);
  const currentLoan = useMemo(
    () => bank?.loans.find((loan) => bank && sameSystem(loan, bank.current_bank)) ?? null,
    [bank],
  );
  const remoteLoans = useMemo(
    () => bank?.loans.filter((loan) => bank && !sameSystem(loan, bank.current_bank)) ?? [],
    [bank],
  );
  const nextDepositInterest = allDeposits.reduce<string | null>((next, deposit) => {
    if (!next || new Date(deposit.next_interest_at).getTime() < new Date(next).getTime()) {
      return deposit.next_interest_at;
    }
    return next;
  }, null);
  const isLoanInterestDue = currentLoan !== null &&
    now >= new Date(currentLoan.next_interest_at).getTime();
  const isDepositInterestDue = nextDepositInterest !== null &&
    now >= new Date(nextDepositInterest).getTime();

  useEffect(() => {
    if (!isLoanInterestDue && !isDepositInterestDue) return;
    void load();
    const timer = window.setInterval(() => void load(), 60_000);
    return () => window.clearInterval(timer);
  }, [
    isLoanInterestDue,
    isDepositInterestDue,
    currentLoan?.id,
    currentLoan?.next_interest_at,
    nextDepositInterest,
    load,
  ]);

  async function runOperation(
    operation: Operation | "withdraw-all",
    amount: number,
    depositId?: string,
    loanId?: string,
  ) {
    if (!bank || busy || payingSalaryMemberId) return;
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
    if (operation === "repay" && !loanId) return;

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
                p_loan_id: loanId!,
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
    const withdrawnDeposit = operation === "withdraw" || operation === "withdraw-all";
    setNotice(
      withdrawnDeposit && salaryDebtOverview.debts.length > 0
        ? messages[operation] + " Ya puedes abonar las deudas salariales desde sus tarjetas."
        : messages[operation],
    );
    if (operation === "loan") setExpandedLoan(true);
    if (operation === "repay") {
      setExpandedLoan(false);
      setExpandedRemoteLoanId("");
    }
    if (operation === "deposit") setDepositAmount(0);
    if (operation === "withdraw" || operation === "withdraw-all") {
      setInterestWithdrawAmount(0);
    }
    await load();
    onBankChanged();
    setBusy(null);
  }

  async function paySalaryDebt(debt: SalaryDebt) {
    if (!bank || busy || payingSalaryMemberId) return;

    setPayingSalaryMemberId(debt.crew_member_id);
    setError(null);
    setNotice(null);

    try {
      const { data, error: paymentError } = await supabase.rpc(
        "settle_crew_member_salary",
        { p_crew_member_id: debt.crew_member_id },
      );

      if (paymentError) {
        setError(errorMessage(paymentError));
        return;
      }

      const result = data as {
        paid_credits: number;
        salary_arrears_credits: number;
      };
      await load();
      onBankChanged();

      if (result.paid_credits > 0) {
        const partial = result.salary_arrears_credits > 0
          ? " Resta una deuda de " + formatCredits(result.salary_arrears_credits) + " créditos."
          : "";
        setNotice(
          "Pago a " + debt.personal_name + ": "
          + formatCredits(result.paid_credits) + " créditos." + partial,
        );
      } else {
        setError("La nave no dispone de créditos para pagar esta deuda.");
      }
    } catch (paymentError) {
      await load();
      setError(errorMessage(paymentError));
    } finally {
      setPayingSalaryMemberId(null);
    }
  }

  if (loading && !bank) {
    return (
      <section className="finance-panel">
        <ModuleHeader
          title="Finanzas"
          titleIcon={PiggyBank}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <ModuleLoadingState message="Consultando finanzas…" />
      </section>
    );
  }

  if (!bank || !finance) {
    return (
      <section className="finance-panel">
        <ModuleHeader
          title="Finanzas"
          titleIcon={PiggyBank}
          planetName={planetName}
          systemCoordinate={systemCoordinate}
        />
        <div className="finance-loading">
          <PiggyBank size={18} />
          <span className="finance-loading__message">{error ?? "Datos bancarios no disponibles."}</span>
          <button type="button" className="finance-retry" onClick={() => void load()}>Reintentar</button>
        </div>
      </section>
    );
  }

  const current = bank.current_bank;
  const coordinateLabel = systemCoordinates(current);
  const bankCoordinate = coordinateLabel.slice(1, -1);
  const HeaderIcon = view === "bank" ? PiggyBank : History;
  const ActionIcon = view === "bank" ? History : PiggyBank;
  const maximumLoan = Math.max(
    0,
    Math.min(current.available_loan_credits, current.treasury_credits),
  );
  const displayedLoanAmount = Math.min(loanAmount, maximumLoan);
  const displayedDepositAmount = Math.min(depositAmount, bank.ship_credits);
  const depositProgress = bank.ship_credits > 0
    ? displayedDepositAmount / bank.ship_credits * 100
    : 0;
  const loanProgress = maximumLoan > 0 ? displayedLoanAmount / maximumLoan * 100 : 0;
  const history = finance.transactions.slice(0, 50);

  return (
    <section className="finance-panel">
      <ModuleHeader
        title={view === "bank" ? "Finanzas" : "Historial"}
        titleIcon={HeaderIcon}
        planetName={planetName}
        systemCoordinate={bankCoordinate}
        actionIcon={ActionIcon}
        actionLabel={view === "bank" ? "Abrir historial" : "Volver a finanzas"}
        actionTitle={view === "bank" ? "Historial" : "Finanzas"}
        actionDisabled={busy !== null}
        actionPressed={view === "history"}
        onAction={() => {
          setView((currentView) => currentView === "bank" ? "history" : "bank");
          setError(null);
          setNotice(null);
        }}
      />

      {view === "history" ? (
        <main className="finance-main finance-main--history">
          <div className="finance-section-heading">
            <div>
              <span>Últimos 50 movimientos</span>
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
                  <strong><CreditAmount value={current.treasury_credits} iconSize={19} /></strong>
                </div>
              </section>

              <div className="finance-rates">
                <RateCard
                  label="Interés de depósito"
                  value={current.deposit_interest_rate_percent}
                  direction={current.deposit_rate_direction}
                  favorableDirection="up"
                />
                <RateCard
                  label="Interés de préstamo"
                  value={current.loan_interest_rate_percent}
                  direction={current.loan_rate_direction}
                  favorableDirection="down"
                />
              </div>


            </div>

          </div>

          <main className="finance-main">
            {error ? <p className="finance-error" role="alert">{error}</p> : null}
            {notice ? <p className="finance-notice" role="status">{notice}</p> : null}

            {remoteLoans.map((loan) => (
              <OutstandingLoanTicket
                key={loan.id}
                loan={loan}
                shipCredits={bank.ship_credits}
                now={now}
                busy={busy !== null}
                expanded={expandedRemoteLoanId === loan.id}
                onToggle={() => {
                  setExpandedRemoteLoanId((current) => current === loan.id ? "" : loan.id);
                  setError(null);
                  setNotice(null);
                }}
                onRepay={() => void runOperation("repay", loan.total_outstanding_credits, undefined, loan.id)}
              />
            ))}

            <article className={"finance-deposit-ticket finance-loan-ticket" + (expandedLoan ? " is-expanded" : "")}>
              <button
                type="button"
                className="finance-deposit-ticket__summary"
                aria-expanded={expandedLoan}
                aria-controls="bank-loan-details"
                onClick={() => {
                  setExpandedLoan((current) => !current);
                  setError(null);
                  setNotice(null);
                }}
              >
                <span className="finance-deposit-ticket__system">
                  <BanknoteArrowDown size={18} strokeWidth={1.8} />
                  <strong>
                    {currentLoan ? "Préstamo en " + coordinateLabel : "Solicitar préstamo en " + coordinateLabel}
                  </strong>
                </span>
                <span className="finance-deposit-ticket__summary-values">
                  {currentLoan ? (
                    <>
                      <span>
                        <small>Capital</small>
                        <strong><CreditAmount value={currentLoan.principal_outstanding_credits} iconSize={8} /></strong>
                      </span>
                      <span>
                        <small>Interés pendiente</small>
                        <strong><CreditAmount value={currentLoan.interest_outstanding_credits} iconSize={8} /></strong>
                      </span>
                    </>
                  ) : (
                    <>
                      <span>
                        <small>Límite</small>
                        <strong><CreditAmount value={maximumLoan} iconSize={8} /></strong>
                      </span>
                      <span>
                        <small>Sin intereses</small>
                        <strong>48 h</strong>
                      </span>
                    </>
                  )}
                </span>
              </button>

              {expandedLoan ? (
                <div className="finance-deposit-ticket__details finance-loan-ticket__details" id="bank-loan-details">
                  {currentLoan ? (
                    <>
                      <div className="finance-countdown">
                        <Clock3 size={13} />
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
                      <div className="finance-loan-ticket__balance">
                        <span>Saldo pendiente</span>
                        <strong><CreditAmount value={currentLoan.total_outstanding_credits} iconSize={9} /></strong>
                      </div>
                      <button
                        type="button"
                        className="finance-deposit-ticket__withdraw finance-loan-ticket__repay"
                        disabled={busy !== null || bank.ship_credits < currentLoan.total_outstanding_credits}
                        onClick={() => void runOperation("repay", currentLoan.total_outstanding_credits, undefined, currentLoan.id)}
                      >
                        {busy === "repay"
                          ? "Procesando…"
                          : <>Amortizar <CreditAmount value={currentLoan.total_outstanding_credits} iconSize={8} /></>}
                      </button>
                      {bank.ship_credits < currentLoan.total_outstanding_credits ? (
                        <small className="finance-insufficient">
                          Créditos disponibles: <CreditAmount value={bank.ship_credits} />
                        </small>
                      ) : null}
                    </>
                  ) : (
                    <>
                      <div className="finance-deposit-ticket__actions finance-loan-ticket__actions">
                        <label className="finance-range finance-loan-ticket__slider">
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
                          className="finance-deposit-ticket__withdraw"
                          disabled={busy !== null || maximumLoan <= 0 || displayedLoanAmount <= 0}
                          onClick={() => void runOperation("loan", displayedLoanAmount)}
                        >
                          {busy === "loan"
                            ? "Procesando…"
                            : <>Solicitar <CreditAmount value={displayedLoanAmount} iconSize={8} /></>}
                        </button>
                      </div>
                      <p className="finance-note">48 h sin intereses · después, interés cada 18 h.</p>
                    </>
                  )}
                </div>
              ) : null}
            </article>

            {salaryDebtOverview.debts.map((debt) => (
              <article className="finance-deposit-ticket finance-salary-ticket" key={debt.crew_member_id}>
                <div className="finance-salary-ticket__summary">
                  <strong>Deuda salarial de {debt.personal_name}</strong>
                  <strong><CreditAmount value={debt.salary_arrears_credits} iconSize={9} /></strong>
                </div>
                <div className="finance-deposit-ticket__details finance-loan-ticket__details finance-salary-ticket__details">
                  <button
                    type="button"
                    className="finance-deposit-ticket__withdraw finance-loan-ticket__repay finance-salary-ticket__button"
                    disabled={
                      busy !== null
                      || payingSalaryMemberId !== null
                      || bank.ship_credits <= 0
                    }
                    onClick={() => void paySalaryDebt(debt)}
                  >
                    {payingSalaryMemberId === debt.crew_member_id ? "Pagando…" : "Pagar"}
                  </button>
                  {bank.ship_credits <= 0 ? (
                    <small className="finance-insufficient">La nave no tiene créditos disponibles.</small>
                  ) : null}
                </div>
              </article>
            ))}

            <article className="finance-product-body">
              <div className="finance-watermark" aria-hidden="true">
                <Wallet size={54} strokeWidth={1.4} />
              </div>
              <div className="finance-product-heading">
                <strong>Depositar en {coordinateLabel}</strong>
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

            <div className="finance-deposit-list" aria-label="Depósitos del jugador">
                  {allDeposits.length ? allDeposits.map((deposit) => {
                    const expanded = expandedDepositId === deposit.id;
                    const withdrawAmount = Math.min(
                      interestWithdrawAmount,
                      deposit.interest_earned_credits,
                    );
                    const direction = deposit.deposit_rate_direction ?? "stable";
                    const DirectionIcon = direction === "stable" ? Minus : Triangle;

                    return (
                      <article
                        className={"finance-deposit-ticket" + (expanded ? " is-expanded" : "")}
                        key={deposit.id}
                      >
                        <button
                          type="button"
                          className="finance-deposit-ticket__summary"
                          aria-expanded={expanded}
                          aria-controls={"bank-deposit-details-" + deposit.id}
                          onClick={() => {
                            setExpandedDepositId((current) => current === deposit.id ? "" : deposit.id);
                            setInterestWithdrawAmount(0);
                            setError(null);
                            setNotice(null);
                          }}
                        >
                          <span className="finance-deposit-ticket__system">
                            <WalletCards size={18} strokeWidth={1.8} />
                            <strong>Depósito en {systemCoordinates(deposit)}</strong>
                          </span>
                          <span className="finance-deposit-ticket__summary-values">
                            <span>
                              <small>Depósito</small>
                              <strong><CreditAmount value={deposit.principal_credits} iconSize={8} /></strong>
                            </span>
                            <span>
                              <small>Interés acumulado</small>
                              <strong><CreditAmount value={deposit.interest_earned_credits} iconSize={8} /></strong>
                            </span>
                          </span>
                        </button>

                        {expanded ? (
                          <div
                            className="finance-deposit-ticket__details"
                            id={"bank-deposit-details-" + deposit.id}
                          >
                            <div className="finance-deposit-ticket__totals">
                              <strong
                                className={"finance-deposit-ticket__rate finance-deposit-ticket__rate--" + direction}
                                aria-label={"Interés de depósito " + deposit.deposit_interest_rate_percent.toFixed(2) + " por ciento"}
                                title="Interés de depósito del sistema"
                              >
                                <DirectionIcon
                                  className={direction === "down" ? "finance-deposit-ticket__triangle-down" : undefined}
                                  size={11}
                                  strokeWidth={2.5}
                                />
                                {deposit.deposit_interest_rate_percent.toFixed(2)}%
                              </strong>
                              <strong className="finance-deposit-ticket__total">
                                <CreditAmount value={deposit.total_credits} iconSize={11} />
                              </strong>
                            </div>

                            <div className="finance-deposit-ticket__actions">
                              <label className="finance-range finance-deposit-ticket__slider">
                                <input
                                  aria-label={"Cantidad de intereses a retirar del depósito en " + systemCoordinates(deposit)}
                                  type="range"
                                  min="0"
                                  max={Math.max(1, deposit.interest_earned_credits)}
                                  step="1"
                                  value={withdrawAmount}
                                  disabled={deposit.interest_earned_credits <= 0 || busy !== null}
                                  style={{
                                    "--finance-range-progress": deposit.interest_earned_credits > 0
                                      ? withdrawAmount / deposit.interest_earned_credits * 100 + "%"
                                      : "0%",
                                  } as CSSProperties}
                                  onChange={(event) => setInterestWithdrawAmount(Number(event.target.value))}
                                />
                              </label>
                              <button
                                type="button"
                                className="finance-deposit-ticket__withdraw"
                                disabled={busy !== null || withdrawAmount <= 0}
                                onClick={() => void runOperation("withdraw", withdrawAmount, deposit.id)}
                              >
                                {busy === "withdraw"
                                  ? "Procesando…"
                                  : <>Retirar <CreditAmount value={withdrawAmount} iconSize={8} /></>}
                              </button>
                            </div>

                            <button
                              type="button"
                              className="finance-withdraw-all"
                              disabled={busy !== null || deposit.total_credits <= 0}
                              onClick={() => void runOperation("withdraw-all", deposit.total_credits, deposit.id)}
                            >
                              <span><ArrowDownToLine size={13} /> Retirar todo</span>
                              <strong><CreditAmount value={deposit.total_credits} iconSize={9} /></strong>
                            </button>
                          </div>
                        ) : null}
                      </article>
                    );
                  }) : (
                    <p className="finance-empty">No tienes depósitos activos.</p>
                  )}
                </div>
          </main>
        </>
      )}
    </section>
  );
}
