import { useCallback, useEffect, useState, type FormEvent } from "react";
import { ArrowDownToLine, ArrowUpFromLine, Landmark, Wallet } from "lucide-react";
import { supabase } from "../../lib/supabase";

type Deposit = {
  id: string; system_name: string; principal_credits: number;
  interest_earned_credits: number; total_credits: number; next_interest_at: string;
};
type Loan = {
  id: string; system_name: string; original_principal_credits: number;
  principal_outstanding_credits: number; interest_outstanding_credits: number;
  total_outstanding_credits: number; next_interest_at: string;
};
type BankOverview = {
  ship_credits: number;
  current_bank: {
    system_name: string; is_transit_destination: boolean; treasury_credits: number;
    deposit_interest_rate_percent: number; loan_interest_rate_percent: number;
    weekly_comparison_ready: boolean; last_weekly_ratio: number | null;
    last_weekly_direction: "initial" | "growth" | "decline" | "stable";
    max_loan_credits: number; current_debt_credits: number; available_loan_credits: number;
  };
  total_deposits_credits: number; total_debt_credits: number;
  deposits: Deposit[]; loans: Loan[];
};

const money = new Intl.NumberFormat("es-ES", { maximumFractionDigits: 0 });
const credits = (value: number) => money.format(value);
const dateTime = (value: string) => new Date(value).toLocaleString("es-ES", {
  day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit",
});
function errorMessage(message: string): string {
  if (message.includes("INSUFFICIENT_CREDITS")) return "La nave no dispone de suficientes créditos.";
  if (message.includes("INVALID_AMOUNT")) return "Introduce una cantidad válida.";
  if (message.includes("INSUFFICIENT_TREASURY_LIQUIDITY")) return "La tesorería del depósito no tiene liquidez suficiente.";
  if (message.includes("WITHDRAWAL_EXCEEDS_DEPOSIT_BALANCE")) return "La cantidad supera el saldo del depósito.";
  if (message.includes("BANK_LOAN_LIMIT_EXCEEDED")) return "La cantidad supera el límite de crédito disponible en este sistema.";
  if (message.includes("ACTIVE_CARRIER_BOOKING_PREVENTS_LOAN")) return "No puedes solicitar un préstamo mientras tengas una reserva o cola de embarque activa.";
  if (message.includes("BANK_CONTEXT_CHANGED_RETRY")) return "La ubicación de la nave cambió durante la operación. Actualiza e inténtalo de nuevo.";
  if (message.includes("BANK_LOAN_NOT_FOUND")) return "No se encontró ese préstamo activo.";
  if (message.includes("BANK_DEPOSIT_NOT_FOUND")) return "No se encontró ese depósito.";
  if (message.includes("REPAYMENT_EXCEEDS_DEBT")) return "La cantidad supera la deuda pendiente.";
  return "No se pudo completar la operación bancaria.";
}

export function BankPanel({ onBankChanged }: { onBankChanged: () => void }) {
  const [overview, setOverview] = useState<BankOverview | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [depositAmount, setDepositAmount] = useState("1000");
  const [loanAmount, setLoanAmount] = useState("1000");
  const [depositId, setDepositId] = useState("");
  const [withdrawAmount, setWithdrawAmount] = useState("");
  const [loanId, setLoanId] = useState("");
  const [repaymentAmount, setRepaymentAmount] = useState("");

  const loadOverview = useCallback(async () => {
    setLoading(true);
    const { data, error: requestError } = await supabase.rpc("get_bank_overview");
    if (requestError) {
      setOverview(null);
      setError(errorMessage(requestError.message));
    } else {
      const result = data as unknown as BankOverview;
      setOverview(result);
      setError(null);
      setDepositId((current) => result.deposits.some((d) => d.id === current) ? current : result.deposits[0]?.id ?? "");
      setLoanId((current) => result.loans.some((l) => l.id === current) ? current : result.loans[0]?.id ?? "");
    }
    setLoading(false);
  }, []);
  useEffect(() => { void loadOverview(); }, [loadOverview]);

  const selectedDeposit = overview?.deposits.find((d) => d.id === depositId);
  const selectedLoan = overview?.loans.find((l) => l.id === loanId);

  async function runOperation(
    event: Pick<FormEvent, "preventDefault">,
    operation: "deposit" | "loan" | "withdraw" | "repay",
  ) {
    event.preventDefault();
    if (!overview || busy) return;
    setError(null);
    setNotice(null);
    const raw = operation === "deposit" ? depositAmount
      : operation === "loan" ? loanAmount
        : operation === "withdraw" ? (withdrawAmount || String(selectedDeposit?.total_credits ?? ""))
          : (repaymentAmount || String(selectedLoan?.total_outstanding_credits ?? ""));
    const amount = Number(raw);
    if (!Number.isSafeInteger(amount) || amount <= 0) {
      setError("Introduce una cantidad entera y positiva.");
      return;
    }
    if (operation === "withdraw" && !depositId) return;
    if (operation === "repay" && !loanId) return;

    setBusy(operation);
    const result = operation === "deposit"
      ? await supabase.rpc("deposit_bank_credits", { p_amount: amount })
      : operation === "loan"
        ? await supabase.rpc("request_bank_loan", { p_amount: amount })
        : operation === "withdraw"
          ? await supabase.rpc("withdraw_bank_deposit", { p_deposit_id: depositId, p_amount: amount })
          : await supabase.rpc("repay_bank_loan", { p_loan_id: loanId, p_amount: amount });

    if (result.error) {
      setError(errorMessage(result.error.message));
      setBusy(null);
      return;
    }
    const descriptions = {
      deposit: "Depósito registrado.", loan: "Préstamo concedido.",
      withdraw: "Retirada realizada.", repay: "Pago de deuda registrado.",
    };
    setNotice(descriptions[operation]);
    if (operation === "deposit") setDepositAmount("");
    if (operation === "loan") setLoanAmount("");
    if (operation === "withdraw") setWithdrawAmount("");
    if (operation === "repay") setRepaymentAmount("");
    await loadOverview();
    onBankChanged();
    setBusy(null);
  }

  if (loading && !overview) {
    return <section className="bank-panel bank-panel--loading"><span>Consultando la tesorería…</span></section>;
  }
  if (!overview) {
    return (
      <section className="bank-panel bank-panel--loading">
        <Landmark size={23} /><h1>Banco del sistema</h1>
        <p className="bank-panel__error" role="alert">{error ?? "No se pudo cargar el banco."}</p>
        <button type="button" onClick={() => void loadOverview()}>Reintentar</button>
      </section>
    );
  }
  const bank = overview.current_bank;
  return (
    <section className="bank-panel">
      <header className="bank-panel__header">
        <div>
          <p className="port-eyebrow">Tesorería independiente</p>
          <h1><Landmark size={20} /> Banco · {bank.system_name}</h1>
          {bank.is_transit_destination ? <span className="bank-panel__transit">Cuenta del sistema de destino</span> : null}
        </div>
        <button className="bank-panel__refresh" type="button" title="Actualizar" aria-label="Actualizar banco" onClick={() => void loadOverview()}>
          <Wallet size={18} />
        </button>
      </header>

      <div className="bank-panel__balances">
        <div><span>Créditos de la nave</span><strong>{credits(overview.ship_credits)} cr.</strong></div>
        <div><span>Tesorería del sistema</span><strong>{credits(bank.treasury_credits)} cr.</strong></div>
        <div><span>Depósitos activos</span><strong>{credits(overview.total_deposits_credits)} cr.</strong></div>
        <div><span>Deuda total</span><strong>{credits(overview.total_debt_credits)} cr.</strong></div>
      </div>
      <div className="bank-panel__rates">
        <div><span>Interés de depósitos / 18 h</span><strong>{bank.deposit_interest_rate_percent.toFixed(2)} %</strong></div>
        <div><span>Interés de préstamos / 18 h</span><strong>{bank.loan_interest_rate_percent.toFixed(2)} %</strong></div>
        <div><span>Límite de préstamo</span><strong>{credits(bank.max_loan_credits)} cr.</strong></div>
        <div><span>Disponible para préstamo</span><strong>{credits(bank.available_loan_credits)} cr.</strong></div>
      </div>
      {!bank.weekly_comparison_ready ? (
        <p className="bank-panel__hint">Indicadores iniciales: depósitos al 2 % y préstamos al 20 % por periodo.</p>
      ) : (
        <p className="bank-panel__hint">
          Indicador semanal: {bank.last_weekly_direction === "growth" ? "tesorería en crecimiento"
            : bank.last_weekly_direction === "decline" ? "tesorería en descenso" : "tesorería estable"}.
          {bank.last_weekly_ratio !== null ? " Razón " + bank.last_weekly_ratio.toFixed(2) + "." : ""}
        </p>
      )}
      {error ? <p className="bank-panel__error" role="alert">{error}</p> : null}
      {notice ? <p className="bank-panel__notice" role="status">{notice}</p> : null}

      <div className="bank-panel__actions">
        <form onSubmit={(event) => void runOperation(event, "deposit")}>
          <h2><ArrowDownToLine size={16} /> Depositar</h2>
          <label>Créditos a depositar
            <input type="number" min="1" max={overview.ship_credits} step="1" inputMode="numeric" value={depositAmount}
              onChange={(event) => setDepositAmount(event.target.value)} />
          </label>
          <button type="submit" disabled={busy !== null || overview.ship_credits < 1}>
            {busy === "deposit" ? "Procesando…" : "Depositar créditos"}
          </button>
        </form>
        <form onSubmit={(event) => void runOperation(event, "loan")}>
          <h2><ArrowUpFromLine size={16} /> Solicitar préstamo</h2>
          <label>Créditos solicitados
            <input type="number" min="1" max={Math.min(bank.available_loan_credits, bank.treasury_credits)} step="1" inputMode="numeric"
              value={loanAmount} onChange={(event) => setLoanAmount(event.target.value)} />
          </label>
          <button type="submit" disabled={busy !== null || bank.available_loan_credits < 1 || bank.treasury_credits < 1}>
            {busy === "loan" ? "Procesando…" : "Solicitar créditos"}
          </button>
        </form>
      </div>

      <div className="bank-panel__accounts">
        <section>
          <h2>Depósitos</h2>
          {overview.deposits.length ? (
            <>
              <label>Cuenta
                <select value={depositId} onChange={(event) => { setDepositId(event.target.value); setWithdrawAmount(""); }}>
                  {overview.deposits.map((d) => <option key={d.id} value={d.id}>{d.system_name} · {credits(d.total_credits)} cr.</option>)}
                </select>
              </label>
              {selectedDeposit ? (
                <>
                  <p className="bank-panel__account-detail">
                    Principal {credits(selectedDeposit.principal_credits)} cr. · Interés {credits(selectedDeposit.interest_earned_credits)} cr.
                  </p>
                  <label>Créditos a retirar
                    <input type="number" min="1" max={selectedDeposit.total_credits} step="1" inputMode="numeric"
                      value={withdrawAmount} placeholder={String(selectedDeposit.total_credits)}
                      onChange={(event) => setWithdrawAmount(event.target.value)} />
                  </label>
                  <p className="bank-panel__next">Próximo interés: {dateTime(selectedDeposit.next_interest_at)}</p>
                  <button type="button" disabled={busy !== null}
                    onClick={() => void runOperation({ preventDefault: () => undefined }, "withdraw")}>
                    {busy === "withdraw" ? "Procesando…" : "Retirar"}
                  </button>
                </>
              ) : null}
            </>
          ) : <p className="bank-panel__empty">No hay depósitos activos.</p>}
        </section>

        <section>
          <h2>Préstamos activos</h2>
          {overview.loans.length ? (
            <>
              <label>Préstamo
                <select value={loanId} onChange={(event) => { setLoanId(event.target.value); setRepaymentAmount(""); }}>
                  {overview.loans.map((l) => <option key={l.id} value={l.id}>{l.system_name} · {credits(l.total_outstanding_credits)} cr.</option>)}
                </select>
              </label>
              {selectedLoan ? (
                <>
                  <p className="bank-panel__account-detail">
                    Principal {credits(selectedLoan.principal_outstanding_credits)} cr. · Interés {credits(selectedLoan.interest_outstanding_credits)} cr.
                  </p>
                  <label>Créditos a pagar
                    <input type="number" min="1" max={selectedLoan.total_outstanding_credits} step="1" inputMode="numeric"
                      value={repaymentAmount} placeholder={String(selectedLoan.total_outstanding_credits)}
                      onChange={(event) => setRepaymentAmount(event.target.value)} />
                  </label>
                  <p className="bank-panel__next">Próximo interés: {dateTime(selectedLoan.next_interest_at)}</p>
                  <button type="button" disabled={busy !== null || overview.ship_credits < 1}
                    onClick={() => void runOperation({ preventDefault: () => undefined }, "repay")}>
                    {busy === "repay" ? "Procesando…" : "Pagar deuda"}
                  </button>
                </>
              ) : null}
            </>
          ) : <p className="bank-panel__empty">No hay préstamos activos.</p>}
        </section>
      </div>
    </section>
  );
}
