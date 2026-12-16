import { useCallback, useEffect, useState } from "react";
import { BookOpen, Clock3, LockKeyhole, CheckCircle2, Coins } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { useAuth } from "../../hooks/useAuth";
import { CreditAmount } from "../CreditAmount";

type K = {
  knowledge_type: string;
  knowledge_code: string;
  knowledge_definition: Record<string, unknown>;
  source_rank: number;
  source_node_index: number;
  learned_at: string;
};
type N = {
  rank: number;
  node_index: number;
  node_code: string;
  display_name: string;
  summary: string;
  status: string;
  learning_seconds: number;
  work_units_required: number;
  work_units_completed: number;
  learning_finishes_at: string | null;
  content_configured: boolean;
  task_requirements_configured: boolean;
  goods_requirements_configured: boolean;
  work_products: { good_code: string; work_units_per_item: number }[];
  goods_requirements: { good_code: string; quantity: number }[];
};
type R = {
  rank: number;
  node_count: number;
  status: string;
  qualifying_work_units_completed: number;
  qualification_work_units_required: number | null;
};
type M = {
  id: string;
  class_code: string;
  professional_title: string;
  personal_name: string;
  level: number;
  experience_points: number;
  personal_credits: number;
  promotion_cost_credits: number | null;
  is_active: boolean;
  knowledge: K[];
  ranks: R[];
  nodes: N[];
};
type D = { server_now: string; crew_members: M[] };

const rankRoman = ["I", "II", "III", "IV", "V", "VI"];

function knowledgeLabel(item: K): string {
  const definition = item.knowledge_definition ?? {};
  if (item.knowledge_type === "blueprint") {
    return "Plano · " + item.knowledge_code;
  }
  if (item.knowledge_type === "submodule_family") {
    return "Familia de submódulos · " + item.knowledge_code.replaceAll("_", " ");
  }
  if (item.knowledge_type === "passive") {
    const effect = String(definition.effect ?? item.knowledge_code.split(":")[0] ?? "efecto");
    const target = String(definition.target ?? item.knowledge_code.split(":")[1] ?? "");
    const effectLabels: Record<string, string> = {
      resource_discovery: "Descubrimiento de recursos",
      damage_bonus: "Bonificación de daño",
      hull_integrity_bonus: "Integridad del casco",
    };
    return (effectLabels[effect] ?? effect.replaceAll("_", " ")) + (target ? " · " + target.replaceAll("_", " ") : "");
  }
  return item.knowledge_type.replaceAll("_", " ") + " · " + item.knowledge_code.replaceAll("_", " ");
}

export function ResearchPanel({ now }: { now: number }) {
  const { user } = useAuth();
  const [data, setData] = useState<D | null>(null);
  const [selected, setSelected] = useState<string | null>(null);
  const [rank, setRank] = useState(1);
  const [error, setError] = useState<string | null>(null);

  const reload = useCallback(async () => {
    if (!user?.id) return;
    const { data: response, error: requestError } = await supabase.rpc("get_crew_research");
    if (requestError) {
      setError(requestError.message);
      return;
    }
    const result = response as unknown as D;
    setData(result);
    setSelected((current) => (
      current && result.crew_members.some((member) => member.id === current)
        ? current
        : result.crew_members.find((member) => member.is_active)?.id
          ?? result.crew_members[0]?.id
          ?? null
    ));
    setError(null);
  }, [user?.id]);

  useEffect(() => {
    void reload();
  }, [reload]);

  const member = data?.crew_members.find((item) => item.id === selected) ?? null;
  const nodes = member?.nodes.filter((node) => node.rank === rank) ?? [];
  const currentRank = member?.ranks.find((item) => item.rank === member.level);
  const canPromote = Boolean(
    member?.is_active
      && member.level < 6
      && currentRank?.status === "mastered"
      && member.personal_credits >= (member.promotion_cost_credits ?? Number.MAX_SAFE_INTEGER),
  );

  async function learn(node: N) {
    if (!member?.is_active) return;
    const { error: requestError } = await supabase.rpc("start_crew_research_node", {
      p_crew_member_id: member.id,
      p_rank: node.rank,
      p_node_index: node.node_index,
    });
    if (requestError) setError(requestError.message);
    else await reload();
  }

  async function promote() {
    if (!member) return;
    const { error: requestError } = await supabase.rpc("promote_crew_member", {
      p_crew_member_id: member.id,
    });
    if (requestError) setError(requestError.message);
    else {
      setRank(Math.min(6, member.level + 1));
      await reload();
    }
  }

  return (
    <section className="crew-research">
      <header>
        <p className="port-eyebrow">Desarrollo profesional</p>
        <h1>Investigación</h1>
        <p>La investigación, los planos y las pasivas pertenecen a cada tripulante.</p>
      </header>

      {error ? <p role="alert">{error}</p> : null}
      {!data ? <p>Sincronizando investigación…</p> : null}

      {data?.crew_members.map((item) => (
        <button
          key={item.id}
          type="button"
          aria-pressed={selected === item.id}
          onClick={() => {
            setSelected(item.id);
            setRank(item.level);
          }}
        >
          {item.personal_name} · {item.class_code} · Nivel {item.level} · {item.is_active ? "A bordo" : "Reserva"}
        </button>
      ))}

      {member ? (
        <div className="crew-research__body">
          <div className="crew-research__profile">
            <div>
              <small>{member.professional_title}</small>
              <h2>{member.personal_name}</h2>
              <p>Nivel {member.level}/6 · Experiencia {member.experience_points}</p>
              <p>Saldo <CreditAmount value={member.personal_credits} iconSize={9} /></p>
            </div>
            <span>{member.is_active ? "A BORDO" : "EN RESERVA"}</span>
          </div>

          <section className="crew-research__knowledge" aria-label="Conocimiento personal">
            <header>
              <BookOpen size={13} />
              <strong>Conocimiento personal</strong>
              <span>{member.knowledge.length}</span>
            </header>
            {member.knowledge.length > 0 ? (
              <div className="crew-research__knowledge-list">
                {member.knowledge.map((item) => (
                  <span key={[
                    item.source_rank,
                    item.source_node_index,
                    item.knowledge_type,
                    item.knowledge_code,
                  ].join(":")}>
                    {knowledgeLabel(item)}
                  </span>
                ))}
              </div>
            ) : (
              <small>Este tripulante aún no tiene capacidades registradas.</small>
            )}
            <small>
              {member.is_active
                ? "Conocimiento propio y disponible para esta nave mientras siga embarcado."
                : "El conocimiento permanece con el tripulante; esta nave no puede utilizarlo mientras esté en reserva."}
            </small>
          </section>

          <div className="crew-research__ranks">
            {member.ranks.map((item) => (
              <button
                key={item.rank}
                type="button"
                className={rank === item.rank ? "selected" : ""}
                onClick={() => setRank(item.rank)}
              >
                {rankRoman[item.rank - 1]} · {item.node_count}
              </button>
            ))}
          </div>

          <div className="crew-research__nodes">
            {nodes.map((node) => {
              const nodeKnowledge = member.knowledge.filter((item) => (
                item.source_rank === node.rank && item.source_node_index === node.node_index
              ));
              return (
                <article key={node.node_code}>
                  <header>
                    <b>Nodo {node.node_index}</b>
                    <span>
                      {node.status === "unlocked"
                        ? <CheckCircle2 size={12} />
                        : node.status === "learning"
                          ? <Clock3 size={12} />
                          : <LockKeyhole size={12} />}
                      {" "}{node.status}
                    </span>
                  </header>
                  <h3>{node.display_name}</h3>
                  <p>{node.summary}</p>
                  <small>
                    Aprendizaje: {node.learning_seconds >= 3600
                      ? Math.floor(node.learning_seconds / 3600) + " h"
                      : Math.ceil(node.learning_seconds / 60) + " min"}
                  </small>
                  {node.work_units_required > 0 ? (
                    <p>Trabajo acreditado: {node.work_units_completed}/{node.work_units_required} UT</p>
                  ) : null}
                  {node.work_products.map((product) => (
                    <small key={product.good_code}>
                      {product.good_code}: {product.work_units_per_item} UT por pieza
                    </small>
                  ))}
                  {node.goods_requirements.map((good) => (
                    <small key={good.good_code}>{good.good_code} × {good.quantity}</small>
                  ))}
                  {nodeKnowledge.length > 0 ? (
                    <div className="crew-research__node-rewards">
                      <small>Conocimiento adquirido por este nodo</small>
                      {nodeKnowledge.map((item) => (
                        <small key={item.knowledge_type + ":" + item.knowledge_code}>
                          {knowledgeLabel(item)}
                        </small>
                      ))}
                    </div>
                  ) : null}
                  {node.learning_finishes_at && node.status === "learning" ? (
                    <p>Finaliza: {new Date(node.learning_finishes_at).toLocaleTimeString("es-ES")}</p>
                  ) : null}
                  {!node.content_configured
                    || !node.task_requirements_configured
                    || !node.goods_requirements_configured ? (
                    <small className="pending">Contenido, tareas y materiales pendientes de definir.</small>
                  ) : null}
                  {member.is_active
                    && node.status === "available"
                    && node.content_configured
                    && node.task_requirements_configured
                    && node.goods_requirements_configured
                    && node.work_units_completed >= node.work_units_required ? (
                    <button type="button" onClick={() => { void learn(node); }}>
                      Iniciar aprendizaje
                    </button>
                  ) : null}
                </article>
              );
            })}
          </div>

          <footer>
            <div>
              <h3>Ascenso profesional</h3>
              <p>Dominar todos los nodos y pagar con créditos personales.</p>
            </div>
            {member.level < 6 ? (
              <button type="button" disabled={!canPromote} onClick={() => { void promote(); }}>
                <Coins size={12} /> Ascender · <CreditAmount value={member.promotion_cost_credits ?? 0} iconSize={9} />
              </button>
            ) : null}
          </footer>
        </div>
      ) : null}
    </section>
  );
}
