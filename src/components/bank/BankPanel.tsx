import { useCallback, useEffect, useState, type FormEvent } from "react";
import { ChartLine, CreditCard, History, Landmark, Receipt, Ship, Wallet, X } from "lucide-react";
import { supabase } from "../../lib/supabase";

type Deposit = { id:string; system_name:string; system_x:number; system_y:number; system_z:number; principal_credits:number; interest_earned_credits:number; total_credits:number; next_interest_at:string };
type Loan = { id:string; system_name:string; original_principal_credits:number; principal_outstanding_credits:number; interest_outstanding_credits:number; total_outstanding_credits:number; next_interest_at:string };
type BankOverview = {
 ship_credits:number;
 current_bank:{
  system_name:string;system_x:number;system_y:number;system_z:number;is_transit_destination:boolean;
  treasury_credits:number;deposit_interest_rate_percent:number;loan_interest_rate_percent:number;
  weekly_comparison_ready:boolean;last_weekly_ratio:number|null;last_weekly_direction:"initial"|"growth"|"decline"|"stable";
  max_loan_credits:number;current_debt_credits:number;available_loan_credits:number
 };
 total_deposits_credits:number;total_debt_credits:number;deposits:Deposit[];loans:Loan[]
};
type DailyPoint={day:string;income_credits:number;expense_credits:number;liquidity_credits:number};
type Transaction={occurred_at:string;event_type:string;description:string;flow_type:"income"|"expense"|"transfer";amount_credits:number;cash_delta_credits:number};
type FinancialOverview={
 period_days:number;period_start:string;ship_credits:number;deposits_credits:number;assets_credits:number;
 liabilities_credits:number;equity_credits:number;ship_value_credits:number|null;
 income_credits:number;expenses_credits:number;history:DailyPoint[];transactions:Transaction[]
};
type Section="balances"|"loans"|"ship-value"|"equity"|"expenses";
const money=new Intl.NumberFormat("es-ES",{maximumFractionDigits:0});
const cr=(v:number)=>money.format(v)+" CR";
const fmtDate=(v:string)=>new Date(v).toLocaleString("es-ES",{day:"2-digit",month:"short",hour:"2-digit",minute:"2-digit"});
const coord=(x:number,y:number,z:number)=>"["+x+", "+y+", "+z+"]";
const nav:{id:Section;label:string;icon:typeof Wallet}[]=[
 {id:"balances",label:"SALDOS",icon:Wallet},{id:"loans",label:"PRÉSTAMOS",icon:CreditCard},
 {id:"ship-value",label:"VALOR NAVE",icon:Ship},{id:"equity",label:"PATRIMONIO",icon:ChartLine},
 {id:"expenses",label:"GASTOS",icon:Receipt}
];
function messageFor(error:string){
 if(error.includes("INSUFFICIENT_CREDITS"))return "La nave no dispone de suficientes créditos.";
 if(error.includes("INSUFFICIENT_TREASURY_LIQUIDITY"))return "La tesorería no tiene liquidez suficiente.";
 if(error.includes("BANK_LOAN_LIMIT_EXCEEDED"))return "Se supera el límite de préstamo de este sistema.";
 if(error.includes("ACTIVE_CARRIER_BOOKING_PREVENTS_LOAN"))return "No puedes solicitar crédito con reserva o cola de embarque activa.";
 if(error.includes("BANK_CONTEXT_CHANGED_RETRY"))return "La ubicación de la nave cambió. Actualiza e inténtalo de nuevo.";
 if(error.includes("INVALID_AMOUNT"))return "Introduce una cantidad válida.";
 return "No se pudo completar la operación financiera.";
}
function Chart({items}:{items:DailyPoint[]}){
 const w=600,h=210,p=10,max=Math.max(1,...items.flatMap(x=>[x.income_credits,x.expense_credits]));
 const minCash=Math.min(...items.map(x=>x.liquidity_credits),0),maxCash=Math.max(...items.map(x=>x.liquidity_credits),minCash+1);
 const area=(values:number[])=>{
  if(!values.length)return "";
  const line=values.map((v,i)=>((i===0?"M ":"L ")+(p+i/Math.max(1,values.length-1)*(w-2*p)).toFixed(1)+" "+(h-p-v/max*(h-2*p)).toFixed(1))).join(" ");
  return line+" L "+(w-p)+" "+(h-p)+" L "+p+" "+(h-p)+" Z";
 };
 const cash=items.map((v,i)=>((i===0?"M ":"L ")+(p+i/Math.max(1,items.length-1)*(w-2*p)).toFixed(1)+" "+(h-p-(v.liquidity_credits-minCash)/Math.max(1,maxCash-minCash)*(h-2*p)).toFixed(1))).join(" ");
 return <div className="finance-chart">
  <div className="finance-chart__legend"><span><i className="finance-chart__key finance-chart__key--income"/> INGRESOS</span><span><i className="finance-chart__key finance-chart__key--expense"/> GASTOS</span><span><i className="finance-chart__key finance-chart__key--liquidity"/> LIQUIDEZ</span></div>
  <svg viewBox={"0 0 "+w+" "+h} preserveAspectRatio="none" role="img" aria-label="Ingresos, gastos y liquidez">
   {[0,1,2,3].map(i=><line key={i} x1={p} x2={w-p} y1={p+i*(h-2*p)/3} y2={p+i*(h-2*p)/3} className="finance-chart__grid"/>)}
   <path d={area(items.map(x=>x.expense_credits))} className="finance-chart__area finance-chart__area--expense"/>
   <path d={area(items.map(x=>x.income_credits))} className="finance-chart__area finance-chart__area--income"/>
   <path d={cash} className="finance-chart__liquidity"/>
  </svg>
  <div className="finance-chart__axis"><span>{items[0]?.day.slice(5)??"—"}</span><span>30D</span><span>15D</span><span>HOY</span></div>
 </div>;
}
function TransactionList({items}:{items:Transaction[]}){
 if(!items.length)return <p className="finance-empty">NO HAY MOVIMIENTOS REGISTRADOS EN ESTE PERÍODO.</p>;
 return <div className="finance-transactions">{items.map((t,i)=><div className="finance-transaction" key={t.event_type+"-"+t.occurred_at+"-"+i}>
  <i className={"finance-transaction__marker finance-transaction__marker--"+t.flow_type}/>
  <div className="finance-transaction__details"><strong>{t.description}</strong><span>{fmtDate(t.occurred_at)}</span></div>
  <strong className={"finance-transaction__amount finance-transaction__amount--"+t.flow_type}>{t.flow_type==="income"?"+":t.flow_type==="expense"?"−":""}{cr(t.amount_credits)}</strong>
 </div>)}</div>;
}

export function BankPanel({onBankChanged}:{onBankChanged:()=>void}){
 const [bank,setBank]=useState<BankOverview|null>(null);
 const [finance,setFinance]=useState<FinancialOverview|null>(null);
 const [section,setSection]=useState<Section>("balances");
 const [loading,setLoading]=useState(true);
 const [busy,setBusy]=useState<string|null>(null);
 const [error,setError]=useState<string|null>(null);
 const [notice,setNotice]=useState<string|null>(null);
 const [historyOpen,setHistoryOpen]=useState(false);
 const [depositId,setDepositId]=useState("");
 const [loanId,setLoanId]=useState("");
 const [depositAmount,setDepositAmount]=useState("1000");
 const [withdrawAmount,setWithdrawAmount]=useState("");
 const [loanAmount,setLoanAmount]=useState("1000");
 const [repaymentAmount,setRepaymentAmount]=useState("");
 const load=useCallback(async()=>{
  setLoading(true);
  const [b,f]=await Promise.all([supabase.rpc("get_bank_overview"),supabase.rpc("get_bank_financial_overview",{p_days:30})]);
  if(b.error||f.error){setBank(null);setFinance(null);setError(messageFor(b.error?.message??f.error?.message??""));setLoading(false);return;}
  const bd=b.data as unknown as BankOverview,fd=f.data as unknown as FinancialOverview;
  setBank(bd);setFinance(fd);setError(null);
  setDepositId(old=>bd.deposits.some(d=>d.id===old)?old:bd.deposits[0]?.id??"");
  setLoanId(old=>bd.loans.some(l=>l.id===old)?old:bd.loans[0]?.id??"");
  setLoading(false);
 },[]);
 useEffect(()=>{void load();},[load]);
 const deposit=bank?.deposits.find(x=>x.id===depositId),loan=bank?.loans.find(x=>x.id===loanId);
 const expenses=finance?.transactions.filter(x=>x.flow_type==="expense")??[];
 const assets=finance?.assets_credits??bank?.ship_credits??0,liabilities=finance?.liabilities_credits??bank?.total_debt_credits??0;

 async function execute(event:Pick<FormEvent,"preventDefault">,op:"deposit"|"withdraw"|"loan"|"repay"){
  event.preventDefault();if(!bank||busy)return;
  const raw=op==="deposit"?depositAmount:op==="withdraw"?(withdrawAmount||String(deposit?.total_credits??"")):op==="loan"?loanAmount:(repaymentAmount||String(loan?.total_outstanding_credits??""));
  const amount=Number(raw);if(!Number.isSafeInteger(amount)||amount<=0){setError("Introduce una cantidad entera y positiva.");return;}
  if(op==="withdraw"&&!depositId)return;if(op==="repay"&&!loanId)return;
  setBusy(op);setError(null);setNotice(null);
  const result=op==="deposit"?await supabase.rpc("deposit_bank_credits",{p_amount:amount})
   :op==="withdraw"?await supabase.rpc("withdraw_bank_deposit",{p_deposit_id:depositId,p_amount:amount})
   :op==="loan"?await supabase.rpc("request_bank_loan",{p_amount:amount})
   :await supabase.rpc("repay_bank_loan",{p_loan_id:loanId,p_amount:amount});
  if(result.error){setError(messageFor(result.error.message));setBusy(null);return;}
  setNotice(op==="deposit"?"DEPOSIT BOOKED":op==="withdraw"?"WITHDRAWAL COMPLETED":op==="loan"?"LOAN APPROVED":"REPAYMENT BOOKED");
  if(op==="deposit")setDepositAmount("");if(op==="withdraw")setWithdrawAmount("");if(op==="loan")setLoanAmount("");if(op==="repay")setRepaymentAmount("");
  await load();onBankChanged();setBusy(null);
 }

 if(loading&&!bank)return <section className="finance-loading"><Landmark/><span>CARGANDO DATOS FINANCIEROS…</span></section>;
 if(!bank||!finance)return <section className="finance-loading"><Landmark/><span>{error??"DATOS FINANCIEROS NO DISPONIBLES"}</span><button onClick={()=>void load()}>REINTENTAR</button></section>;

 const b=bank.current_bank,location=b.system_name+" "+coord(b.system_x,b.system_y,b.system_z);
 const title=nav.find(n=>n.id===section)?.label??"SALDOS";
 return <section className="finance-panel">
  <header className="finance-heading">
   <div className="finance-heading__title"><Landmark size={20}/><div><span>GESTIÓN FINANCIERA</span><h1>FINANZAS</h1></div></div>
   <div className="finance-heading__context"><span>{location}</span>{b.is_transit_destination?<em>CUENTA DE DESTINO</em>:null}</div>
   <button className="finance-refresh" title="Actualizar" aria-label="Actualizar finanzas" onClick={()=>void load()}><ChartLine size={17}/></button>
  </header>
  <div className="finance-layout">
   <nav className="finance-nav" aria-label="Secciones financieras">{nav.map(n=>{const Icon=n.icon;return <button key={n.id} className={"finance-nav__item"+(section===n.id?" is-active":"")} aria-current={section===n.id?"page":undefined} onClick={()=>setSection(n.id)}><Icon size={15}/><span>{n.label}</span></button>;})}</nav>
   <aside className="finance-summary">
    <div className="finance-summary__head"><span>RESUMEN FINANCIERO</span><small>30D</small></div>
    <div className="finance-summary__metric finance-summary__metric--income"><span>INGRESOS [30 D]</span><strong>{cr(finance.income_credits)}</strong></div>
    <div className="finance-summary__metric finance-summary__metric--expense"><span>GASTOS [30 D]</span><strong>{cr(finance.expenses_credits)}</strong></div>
    <div className="finance-summary__metric"><span>ACTIVOS TOTALES</span><strong>{cr(assets)}</strong></div>
    <div className="finance-summary__metric finance-summary__metric--liability"><span>PASIVOS</span><strong>{cr(liabilities)}</strong></div>
    <div className="finance-summary__equity"><span>PATRIMONIO</span><strong>{cr(finance.equity_credits)}</strong></div>
    <button className="finance-history-button" onClick={()=>setHistoryOpen(true)}><History size={15}/> HISTORIAL</button>
   </aside>

   <main className="finance-main">
    <div className="finance-main__title"><div><span>FINANZAS / {title}</span><h2>{title}</h2></div>{section==="balances"||section==="expenses"?<span className="finance-period">ÚLTIMOS 30 DÍAS</span>:null}</div>

    {section==="balances"?<>
     <Chart items={finance.history}/>
     <div className="finance-balance-grid">
      <div><span>CRÉDITOS DE LA NAVE</span><strong>{cr(bank.ship_credits)}</strong></div>
      <div><span>TESORERÍA LOCAL</span><strong>{cr(b.treasury_credits)}</strong></div>
      <div><span>INTERÉS DE DEPÓSITO</span><strong>{b.deposit_interest_rate_percent.toFixed(2)}%</strong></div>
      <div><span>INTERÉS DEL PRÉSTAMO</span><strong>{b.loan_interest_rate_percent.toFixed(2)}%</strong></div>
     </div>
     <section className="finance-subpanel">
      <div className="finance-subpanel__heading"><h3>DEPÓSITOS</h3><span>{bank.deposits.length} ACTIVOS</span></div>
      <form className="finance-inline-form" onSubmit={e=>void execute(e,"deposit")}>
       <input aria-label="Cantidad a depositar" type="number" min="1" max={bank.ship_credits} value={depositAmount} onChange={e=>setDepositAmount(e.target.value)}/>
       <button disabled={busy!==null||bank.ship_credits<1}>{busy==="deposit"?"…":"DEPOSITAR"}</button>
      </form>
      {bank.deposits.length?bank.deposits.map(d=><div className="finance-account-row" key={d.id}>
       <div><strong>{d.system_name}</strong><span>{coord(d.system_x,d.system_y,d.system_z)}</span></div>
       <div><strong>{cr(d.total_credits)}</strong><span>CAPITAL {cr(d.principal_credits)} · INTERÉS {cr(d.interest_earned_credits)}</span></div>
       <button onClick={()=>{setDepositId(d.id);setWithdrawAmount(String(d.total_credits));}}>SELECT</button>
      </div>):<p className="finance-empty">NO HAY DEPÓSITOS ACTIVOS.</p>}
      {deposit?<form className="finance-inline-form" onSubmit={e=>void execute(e,"withdraw")}>
       <input aria-label="Cantidad a retirar" type="number" min="1" max={deposit.total_credits} placeholder={String(deposit.total_credits)} value={withdrawAmount} onChange={e=>setWithdrawAmount(e.target.value)}/>
       <button disabled={busy!==null}>RETIRAR</button>
      </form>:null}
     </section>
     <p className="finance-footnote">{b.weekly_comparison_ready?"INDICADOR SEMANAL DE TESORERÍA · "+b.last_weekly_direction.toUpperCase():"TASAS INICIALES"} · DEPOSIT {b.deposit_interest_rate_percent.toFixed(2)}% · LOAN {b.loan_interest_rate_percent.toFixed(2)}%</p>
    </>:null}

    {section==="loans"?<>
     <section className="finance-subpanel">
      <div className="finance-subpanel__heading"><h3>SOLICITAR PRÉSTAMO</h3><span>LÍMITE {cr(b.max_loan_credits)}</span></div>
      <div className="finance-loan-metrics"><div><span>DISPONIBLE</span><strong>{cr(Math.min(b.available_loan_credits,b.treasury_credits))}</strong></div><div><span>INTERÉS / 18H</span><strong>{b.loan_interest_rate_percent.toFixed(2)}%</strong></div></div>
      <form className="finance-inline-form" onSubmit={e=>void execute(e,"loan")}>
       <input aria-label="Cantidad del préstamo" type="number" min="1" max={Math.min(b.available_loan_credits,b.treasury_credits)} value={loanAmount} onChange={e=>setLoanAmount(e.target.value)}/>
       <button disabled={busy!==null||b.available_loan_credits<1||b.treasury_credits<1}>{busy==="loan"?"…":"SOLICITAR"}</button>
      </form>
     </section>
     <section className="finance-subpanel">
      <div className="finance-subpanel__heading"><h3>PRÉSTAMOS ACTIVOS</h3><span>{bank.loans.length} ABIERTOS</span></div>
      {bank.loans.length?bank.loans.map(l=><div className="finance-account-row" key={l.id}>
       <div><strong>{l.system_name}</strong><span>ORIGINAL {cr(l.original_principal_credits)}</span></div>
       <div><strong>{cr(l.total_outstanding_credits)}</strong><span>CAPITAL {cr(l.principal_outstanding_credits)} · INTERÉS {cr(l.interest_outstanding_credits)}</span></div>
       <button onClick={()=>{setLoanId(l.id);setRepaymentAmount(String(l.total_outstanding_credits));}}>SELECT</button>
      </div>):<p className="finance-empty">NO PRÉSTAMOS ACTIVOS.</p>}
      {loan?<form className="finance-inline-form" onSubmit={e=>void execute(e,"repay")}>
       <input aria-label="Cantidad a amortizar" type="number" min="1" max={loan.total_outstanding_credits} placeholder={String(loan.total_outstanding_credits)} value={repaymentAmount} onChange={e=>setRepaymentAmount(e.target.value)}/>
       <button disabled={busy!==null||bank.ship_credits<1}>AMORTIZAR</button>
      </form>:null}
     </section>
     <p className="finance-footnote">LA DEUDA ACTIVA EN ESTE SISTEMA IMPIDE EL SALTO INTERESTELAR.</p>
    </>:null}

    {section==="ship-value"?<section className="finance-placeholder"><Ship size={30}/><span>VALORACIÓN DEL ACTIVO</span><h3>VALOR DE LA NAVE NO DISPONIBLE</h3><p>El catálogo de módulos aún no define precios de adquisición y reventa. La nave no se incluye en el cálculo de activos hasta establecer esa regla.</p></section>:null}
    {section==="equity"?<>
     <section className="finance-equity-card"><span>PATRIMONIO NETO</span><strong>{cr(finance.equity_credits)}</strong><div className="finance-equity-bar"><i style={{width:String(Math.max(0,Math.min(100,assets/(assets+liabilities||1)*100)))+"%"}}/></div></section>
     <div className="finance-equity-breakdown">
      <div><span>EFECTIVO · NAVE</span><strong>{cr(bank.ship_credits)}</strong></div>
      <div><span>DEPÓSITOS · TODOS LOS SISTEMAS</span><strong>{cr(finance.deposits_credits)}</strong></div>
      <div><span>ACTIVOS TOTALES</span><strong>{cr(assets)}</strong></div>
      <div><span>PASIVOS</span><strong>{cr(liabilities)}</strong></div>
     </div>
     <p className="finance-footnote">PATRIMONIO = EFECTIVO + DEPÓSITOS − PRÉSTAMOS PENDIENTES. VALOR DE NAVE EXCLUIDO.</p>
    </>:null}
    {section==="expenses"?<>
     <div className="finance-expense-total"><span>GASTOS REGISTRADOS · 30 DÍAS</span><strong>{cr(finance.expenses_credits)}</strong></div>
     <section className="finance-subpanel"><div className="finance-subpanel__heading"><h3>DETALLE DE GASTOS</h3><span>ÚLTIMOS 30 DÍAS</span></div><TransactionList items={expenses}/></section>
    </>:null}
    {error?<p className="finance-error" role="alert">{error}</p>:null}
    {notice?<p className="finance-notice" role="status">{notice}</p>:null}
   </main>
  <div className="finance-layout">
   <nav className="finance-nav" aria-label="Secciones financieras">{nav.map(n=>{const Icon=n.icon;return <button key={n.id} className={"finance-nav__item"+(section===n.id?" is-active":"")} aria-current={section===n.id?"page":undefined} onClick={()=>setSection(n.id)}><Icon size={15}/><span>{n.label}</span></button>;})}</nav>
   <main className="finance-main">
    <div className="finance-main__title"><div><span>FINANZAS / {title}</span><h2>{title}</h2></div>{section==="balances"||section==="expenses"?<span className="finance-period">ÚLTIMOS 30 DÍAS</span>:null}</div>

    {section==="balances"?<>
     <Chart items={finance.history}/>
     <div className="finance-balance-grid">
      <div><span>CRÉDITOS DE LA NAVE</span><strong>{cr(bank.ship_credits)}</strong></div>
      <div><span>TESORERÍA LOCAL</span><strong>{cr(b.treasury_credits)}</strong></div>
      <div><span>INTERÉS DE DEPÓSITO</span><strong>{b.deposit_interest_rate_percent.toFixed(2)}%</strong></div>
      <div><span>INTERÉS DEL PRÉSTAMO</span><strong>{b.loan_interest_rate_percent.toFixed(2)}%</strong></div>
     </div>
     <section className="finance-subpanel">
      <div className="finance-subpanel__heading"><h3>DEPÓSITOS</h3><span>{bank.deposits.length} ACTIVOS</span></div>
      <form className="finance-inline-form" onSubmit={e=>void execute(e,"deposit")}>
       <input aria-label="Cantidad a depositar" type="number" min="1" max={bank.ship_credits} value={depositAmount} onChange={e=>setDepositAmount(e.target.value)}/>
       <button disabled={busy!==null||bank.ship_credits<1}>{busy==="deposit"?"…":"DEPOSITAR"}</button>
      </form>
      {bank.deposits.length?bank.deposits.map(d=><div className="finance-account-row" key={d.id}>
       <div><strong>{d.system_name}</strong><span>{coord(d.system_x,d.system_y,d.system_z)}</span></div>
       <div><strong>{cr(d.total_credits)}</strong><span>CAPITAL {cr(d.principal_credits)} · INTERÉS {cr(d.interest_earned_credits)}</span></div>
       <button onClick={()=>{setDepositId(d.id);setWithdrawAmount(String(d.total_credits));}}>SELECT</button>
      </div>):<p className="finance-empty">NO HAY DEPÓSITOS ACTIVOS.</p>}
      {deposit?<form className="finance-inline-form" onSubmit={e=>void execute(e,"withdraw")}>
       <input aria-label="Cantidad a retirar" type="number" min="1" max={deposit.total_credits} placeholder={String(deposit.total_credits)} value={withdrawAmount} onChange={e=>setWithdrawAmount(e.target.value)}/>
       <button disabled={busy!==null}>WITHDRAW</button>
      </form>:null}
     </section>
     <p className="finance-footnote">{b.weekly_comparison_ready?"INDICADOR SEMANAL DE TESORERÍA · "+b.last_weekly_direction.toUpperCase():"TASAS INICIALES"} · DEPOSIT {b.deposit_interest_rate_percent.toFixed(2)}% · LOAN {b.loan_interest_rate_percent.toFixed(2)}%</p>
    </>:null}

    {section==="loans"?<>
     <section className="finance-subpanel">
      <div className="finance-subpanel__heading"><h3>SOLICITAR PRÉSTAMO</h3><span>LÍMITE {cr(b.max_loan_credits)}</span></div>
      <div className="finance-loan-metrics"><div><span>DISPONIBLE</span><strong>{cr(Math.min(b.available_loan_credits,b.treasury_credits))}</strong></div><div><span>INTERÉS / 18H</span><strong>{b.loan_interest_rate_percent.toFixed(2)}%</strong></div></div>
      <form className="finance-inline-form" onSubmit={e=>void execute(e,"loan")}>
       <input aria-label="Cantidad del préstamo" type="number" min="1" max={Math.min(b.available_loan_credits,b.treasury_credits)} value={loanAmount} onChange={e=>setLoanAmount(e.target.value)}/>
       <button disabled={busy!==null||b.available_loan_credits<1||b.treasury_credits<1}>{busy==="loan"?"…":"SOLICITAR"}</button>
      </form>
     </section>
     <section className="finance-subpanel">
      <div className="finance-subpanel__heading"><h3>PRÉSTAMOS ACTIVOS</h3><span>{bank.loans.length} ABIERTOS</span></div>
      {bank.loans.length?bank.loans.map(l=><div className="finance-account-row" key={l.id}>
       <div><strong>{l.system_name}</strong><span>ORIGINAL {cr(l.original_principal_credits)}</span></div>
       <div><strong>{cr(l.total_outstanding_credits)}</strong><span>CAPITAL {cr(l.principal_outstanding_credits)} · INTERÉS {cr(l.interest_outstanding_credits)}</span></div>
       <button onClick={()=>{setLoanId(l.id);setRepaymentAmount(String(l.total_outstanding_credits));}}>SELECT</button>
      </div>):<p className="finance-empty">NO PRÉSTAMOS ACTIVOS.</p>}
      {loan?<form className="finance-inline-form" onSubmit={e=>void execute(e,"repay")}>
       <input aria-label="Cantidad a amortizar" type="number" min="1" max={loan.total_outstanding_credits} placeholder={String(loan.total_outstanding_credits)} value={repaymentAmount} onChange={e=>setRepaymentAmount(e.target.value)}/>
       <button disabled={busy!==null||bank.ship_credits<1}>REPAY</button>
      </form>:null}
     </section>
     <p className="finance-footnote">LA DEUDA ACTIVA EN ESTE SISTEMA IMPIDE EL SALTO INTERESTELAR.</p>
    </>:null}

    {section==="ship-value"?<section className="finance-placeholder"><Ship size={30}/><span>VALORACIÓN DEL ACTIVO</span><h3>VALOR DE LA NAVE NO DISPONIBLE</h3><p>El catálogo de módulos aún no define precios de adquisición y reventa. La nave no se incluye en el cálculo de activos hasta establecer esa regla.</p></section>:null}
    {section==="equity"?<>
     <section className="finance-equity-card"><span>PATRIMONIO NETO</span><strong>{cr(finance.equity_credits)}</strong><div className="finance-equity-bar"><i style={{width:String(Math.max(0,Math.min(100,assets/(assets+liabilities||1)*100)))+"%"}}/></div></section>
     <div className="finance-equity-breakdown">
      <div><span>EFECTIVO · NAVE</span><strong>{cr(bank.ship_credits)}</strong></div>
      <div><span>DEPÓSITOS · TODOS LOS SISTEMAS</span><strong>{cr(finance.deposits_credits)}</strong></div>
      <div><span>ACTIVOS TOTALES</span><strong>{cr(assets)}</strong></div>
      <div><span>PASIVOS</span><strong>{cr(liabilities)}</strong></div>
     </div>
     <p className="finance-footnote">PATRIMONIO = EFECTIVO + DEPÓSITOS − PRÉSTAMOS PENDIENTES. VALOR DE NAVE EXCLUIDO.</p>
    </>:null}
    {section==="expenses"?<>
     <div className="finance-expense-total"><span>GASTOS REGISTRADOS · 30 DÍAS</span><strong>{cr(finance.expenses_credits)}</strong></div>
     <section className="finance-subpanel"><div className="finance-subpanel__heading"><h3>DETALLE DE GASTOS</h3><span>ÚLTIMOS 30 DÍAS</span></div><TransactionList items={expenses}/></section>
    </>:null}
    {error?<p className="finance-error" role="alert">{error}</p>:null}
    {notice?<p className="finance-notice" role="status">{notice}</p>:null}
   </main>
  {historyOpen?<div className="finance-history-overlay" role="dialog" aria-modal="true" aria-label="Historial de movimientos">
   <div className="finance-history-dialog"><header><div><span>REGISTRO FINANCIERO</span><h2>HISTORIAL</h2></div><button aria-label="Cerrar historial" onClick={()=>setHistoryOpen(false)}><X size={18}/></button></header>
    <TransactionList items={finance.transactions}/><p className="finance-footnote">RECORDED ACCOUNT AND MARKET MOVEMENTS · ÚLTIMOS 30 DÍAS</p>
   </div>
  </div>:null}
  <footer className="finance-footer"><span>TESORERÍA · {location}</span><span>TASA DE DEPÓSITO {b.deposit_interest_rate_percent.toFixed(2)}% / 18H</span></footer>
 </section>;
}
