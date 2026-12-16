import { useCallback, useEffect, useState } from "react";
import { BookOpen, Clock3, LockKeyhole, CheckCircle2, Coins } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { useAuth } from "../../hooks/useAuth";
import { CreditAmount } from "../CreditAmount";
type N={rank:number;node_index:number;node_code:string;display_name:string;summary:string;status:string;learning_seconds:number;work_units_required:number;work_units_completed:number;learning_finishes_at:string|null;content_configured:boolean;task_requirements_configured:boolean;goods_requirements_configured:boolean;work_products:{good_code:string;work_units_per_item:number}[];goods_requirements:{good_code:string;quantity:number}[];reward_definition:{blueprints?:string[]}};
type R={rank:number;node_count:number;status:string;qualifying_work_units_completed:number;qualification_work_units_required:number|null};
type M={id:string;class_code:string;professional_title:string;personal_name:string;level:number;experience_points:number;personal_credits:number;promotion_cost_credits:number|null;is_active:boolean;ranks:R[];nodes:N[]};
type D={server_now:string;crew_members:M[]};
export function ResearchPanel({now}:{now:number}){
 const {user}=useAuth();const [data,setData]=useState<D|null>(null);const [selected,setSelected]=useState<string|null>(null);const [rank,setRank]=useState(1);const [error,setError]=useState<string|null>(null);
 const reload=useCallback(async()=>{if(!user?.id)return;const {data:d,error:e}=await supabase.rpc("get_crew_research");if(e){setError(e.message);return;}const v=d as unknown as D;setData(v);setSelected(x=>x&&v.crew_members.some(m=>m.id===x)?x:v.crew_members.find(m=>m.is_active)?.id??v.crew_members[0]?.id??null);},[user?.id]);
 useEffect(()=>{void reload();},[reload]);
 const member=data?.crew_members.find(m=>m.id===selected)??null;const nodes=member?.nodes.filter(n=>n.rank===rank)??[];
 const current=member?.ranks.find(r=>r.rank===member.level);const canPromote=Boolean(member?.is_active&&member.level<6&&current?.status==="mastered"&&member.personal_credits>=(member.promotion_cost_credits??Number.MAX_SAFE_INTEGER));
 async function learn(n:N){if(!member?.is_active)return;const {error:e}=await supabase.rpc("start_crew_research_node",{p_crew_member_id:member.id,p_rank:n.rank,p_node_index:n.node_index});if(e)setError(e.message);else await reload();}
 async function promote(){if(!member)return;const {error:e}=await supabase.rpc("promote_crew_member",{p_crew_member_id:member.id});if(e)setError(e.message);else{setRank(Math.min(6,member.level+1));await reload();}}
 return <section className="crew-research">
  <header><p className="port-eyebrow">Desarrollo profesional</p><h1>Investigación</h1><p>El conocimiento y los desbloqueos pertenecen a cada tripulante.</p></header>
  {error?<p role="alert">{error}</p>:null}{!data?<p>Sincronizando investigación…</p>:null}
  {data?.crew_members.map(m=><button key={m.id} type="button" onClick={()=>{setSelected(m.id);setRank(m.level);}}>{m.personal_name} · {m.class_code} · Nivel {m.level} · {m.is_active?"A bordo":"Reserva"}</button>)}
  {member?<div className="crew-research__body">
   <div className="crew-research__profile"><div><small>{member.professional_title}</small><h2>{member.personal_name}</h2><p>Nivel {member.level}/6 · Experiencia {member.experience_points}</p><p>Saldo <CreditAmount value={member.personal_credits} iconSize={9}/></p></div><span>{member.is_active?"A BORDO":"EN RESERVA"}</span></div>
   {!member.is_active?<p>Sus conocimientos se conservan, pero están inactivos mientras permanece en reserva.</p>:null}
   <div className="crew-research__ranks">{member.ranks.map(r=><button key={r.rank} type="button" className={rank===r.rank?"selected":""} onClick={()=>setRank(r.rank)}>{["I","II","III","IV","V","VI"][r.rank-1]} · {r.node_count}</button>)}</div>
   <div className="crew-research__nodes">{nodes.map(n=><article key={n.node_code}>
    <header><b>Nodo {n.node_index}</b><span>{n.status==="unlocked"?<CheckCircle2 size={12}/>:n.status==="learning"?<Clock3 size={12}/>:<LockKeyhole size={12}/>} {n.status}</span></header>
    <h3>{n.display_name}</h3><p>{n.summary}</p><small>Aprendizaje: {n.learning_seconds>=3600?Math.floor(n.learning_seconds/3600)+" h":Math.ceil(n.learning_seconds/60)+" min"}</small>
    {n.work_units_required>0?<p>Trabajo acreditado: {n.work_units_completed}/{n.work_units_required} UT</p>:null}
    {n.work_products.map(p=><small key={p.good_code}>{p.good_code}: {p.work_units_per_item} UT por pieza</small>)}
    {n.goods_requirements.map(g=><small key={g.good_code}>{g.good_code} × {g.quantity}</small>)}
    {(n.reward_definition.blueprints??[]).map(x=><small key={x}>Plano: {x}</small>)}
    {n.learning_finishes_at&&n.status==="learning"?<p>Finaliza: {new Date(n.learning_finishes_at).toLocaleTimeString("es-ES")}</p>:null}
    {!n.content_configured||!n.task_requirements_configured||!n.goods_requirements_configured?<small className="pending">Contenido, tareas y materiales pendientes de definir.</small>:null}
    {member.is_active&&n.status==="available"&&n.content_configured&&n.task_requirements_configured&&n.goods_requirements_configured&&n.work_units_completed>=n.work_units_required?<button type="button" onClick={()=>{void learn(n);}}>Iniciar aprendizaje</button>:null}
   </article>)}</div>
   <footer><div><h3>Ascenso profesional</h3><p>Dominar todos los nodos y pagar con créditos personales.</p></div>{member.level<6?<button type="button" disabled={!canPromote} onClick={()=>{void promote();}}><Coins size={12}/> Ascender · <CreditAmount value={member.promotion_cost_credits??0} iconSize={9}/></button>:null}</footer>
  </div>:null}
 </section>;
}
