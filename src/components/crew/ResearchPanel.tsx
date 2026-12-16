import { useCallback, useEffect, useMemo, useState } from "react";
import {
  CheckCircle2,
  Circle,
  Clock3,
  Crosshair,
  FlaskConical,
  Leaf,
  LockKeyhole,
  Shield,
  Wrench,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { useAuth } from "../../hooks/useAuth";

type CrewClass = "agriculture" | "engineering" | "science" | "warfare" | "defense";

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
  class_code: CrewClass;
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
const classOrder: CrewClass[] = ["agriculture", "engineering", "science", "warfare", "defense"];

const branchPresentation: Record<CrewClass, { label: string; icon: LucideIcon }> = {
  agriculture: { label: "Agricultura", icon: Leaf },
  engineering: { label: "Ingeniería", icon: Wrench },
  science: { label: "Ciencia", icon: FlaskConical },
  warfare: { label: "Guerra", icon: Crosshair },
  defense: { label: "Defensa", icon: Shield },
};

const statusLabel: Record<string, string> = {
  unlocked: "Aprendido",
  learning: "Investigando",
  available: "Disponible",
  locked: "Bloqueado",
};

function knowledgeLabel(item: K): string {
  const definition = item.knowledge_definition ?? {};
  if (item.knowledge_type === "blueprint") {
    return "Plano · " + item.knowledge_code.replaceAll("_", " ");
  }
  if (item.knowledge_type === "submodule_family") {
    return "Submódulos · " + item.knowledge_code.replaceAll("_", " ");
  }
  if (item.knowledge_type === "passive") {
    const effect = String(definition.effect ?? item.knowledge_code.split(":")[0] ?? "efecto");
    const target = String(definition.target ?? item.knowledge_code.split(":")[1] ?? "");
    const effectLabels: Record<string, string> = {
      resource_discovery: "Descubrimiento",
      damage_bonus: "Daño",
      hull_integrity_bonus: "Integridad del casco",
    };
    return (effectLabels[effect] ?? effect.replaceAll("_", " "))
      + (target ? " · " + target.replaceAll("_", " ") : "");
  }
  return item.knowledge_type.replaceAll("_", " ") + " · " + item.knowledge_code.replaceAll("_", " ");
}

function remainingLearning(now: number, finishesAt: string): string {
  const remainingMinutes = Math.max(0, Math.ceil((Date.parse(finishesAt) - now) / 60_000));
  if (remainingMinutes >= 60) {
    return Math.floor(remainingMinutes / 60) + " h " + (remainingMinutes % 60) + " min";
  }
  return remainingMinutes + " min";
}

export function ResearchPanel({ now }: { now: number }) {
  const { user } = useAuth();
  const [data, setData] = useState<D | null>(null);
  const [selectedBranch, setSelectedBranch] = useState<CrewClass | null>(null);
  const [selectedMemberId, setSelectedMemberId] = useState<string | null>(null);
  const [rank, setRank] = useState(1);
  const [error, setError] = useState<string | null>(null);
  const [busyNode, setBusyNode] = useState<string | null>(null);

  const reload = useCallback(async () => {
    if (!user?.id) {
      setData(null);
      return;
    }
    const { data: response, error: requestError } = await supabase.rpc("get_crew_research");
    if (requestError) {
      setError(requestError.message);
      return;
    }
    setData(response as unknown as D);
    setError(null);
  }, [user?.id]);

  useEffect(() => {
    void reload();
  }, [reload]);

  const onboardCrew = useMemo(
    () => (data?.crew_members ?? []).filter((member) => member.is_active),
    [data],
  );

  const branches = useMemo(
    () => classOrder.filter((classCode) => onboardCrew.some((member) => member.class_code === classCode)),
    [onboardCrew],
  );

  const activeBranch = selectedBranch && branches.includes(selectedBranch)
    ? selectedBranch
    : branches[0] ?? null;

  const branchMembers = useMemo(
    () => onboardCrew.filter((member) => member.class_code === activeBranch),
    [onboardCrew, activeBranch],
  );

  const member = branchMembers.find((item) => item.id === selectedMemberId)
    ?? branchMembers[0]
    ?? null;

  const nodes = member?.nodes.filter((node) => node.rank === rank) ?? [];
  const selectedRank = member?.ranks.find((item) => item.rank === rank);

  useEffect(() => {
    if (member && selectedMemberId !== member.id) {
      setSelectedMemberId(member.id);
      setRank(member.level);
    }
  }, [member, selectedMemberId]);

  async function learn(node: N) {
    if (!member?.is_active || busyNode) return;
    setBusyNode(node.node_code);
    setError(null);
    try {
      const { error: requestError } = await supabase.rpc("start_crew_research_node", {
        p_crew_member_id: member.id,
        p_rank: node.rank,
        p_node_index: node.node_index,
      });
      if (requestError) setError(requestError.message);
      else await reload();
    } catch (requestError) {
      setError(requestError instanceof Error ? requestError.message : "No se pudo iniciar el aprendizaje.");
    } finally {
      setBusyNode(null);
    }
  }

  return (
    <section className="crew-research">
      <header className="crew-research__heading">
        <h1>Investigación</h1>
      </header>
      <div className="crew-research__divider" aria-hidden="true" />

      {error ? <p className="crew-research__error" role="alert">{error}</p> : null}
      {!data ? <p className="crew-research__loading">Sincronizando investigación…</p> : null}

      {data && onboardCrew.length === 0 ? (
        <div className="crew-research__empty">
          No hay especialistas a bordo para desarrollar investigación.
        </div>
      ) : null}

      {data && onboardCrew.length > 0 && activeBranch ? (
        <>
          {branches.length > 1 ? (
            <nav className="crew-research__branches" aria-label="Ramas de investigación">
              {branches.map((classCode) => {
                const presentation = branchPresentation[classCode];
                const Icon = presentation.icon;
                return (
                  <button
                    key={classCode}
                    type="button"
                    className={activeBranch === classCode ? "is-selected" : ""}
                    aria-label={presentation.label}
                    aria-pressed={activeBranch === classCode}
                    title={presentation.label}
                    onClick={() => {
                      const first = onboardCrew.find((item) => item.class_code === classCode);
                      setSelectedBranch(classCode);
                      setSelectedMemberId(first?.id ?? null);
                      setRank(first?.level ?? 1);
                    }}
                  >
                    <Icon size={17} strokeWidth={1.7} />
                  </button>
                );
              })}
            </nav>
          ) : null}

          {branchMembers.length > 1 ? (
            <nav className="crew-research__members" aria-label={"Especialistas de " + branchPresentation[activeBranch].label}>
              {branchMembers.map((item) => (
                <button
                  key={item.id}
                  type="button"
                  className={member?.id === item.id ? "is-selected" : ""}
                  aria-pressed={member?.id === item.id}
                  onClick={() => {
                    setSelectedMemberId(item.id);
                    setRank(item.level);
                  }}
                >
                  <span>{item.personal_name}</span>
                  <small>N{item.level}</small>
                </button>
              ))}
            </nav>
          ) : null}

          {member ? (
            <>
              <div className="crew-research__member-heading">
                <div>
                  <strong>{member.personal_name}</strong>
                  <span>{member.professional_title} · Nivel {member.level}/6</span>
                </div>
              </div>

              <div className="crew-research__layout">
                <nav className="crew-research__ranks" aria-label="Rangos de investigación">
                  {member.ranks.map((item) => {
                    const unlockedCount = member.nodes.filter((node) => (
                      node.rank === item.rank && node.status === "unlocked"
                    )).length;
                    return (
                      <button
                        key={item.rank}
                        type="button"
                        className={"crew-research__rank crew-research__rank--" + item.rank
                          + (rank === item.rank ? " is-selected" : "")}
                        aria-pressed={rank === item.rank}
                        onClick={() => setRank(item.rank)}
                      >
                        <strong>{rankRoman[item.rank - 1]}</strong>
                        <small>{unlockedCount}/{item.node_count}</small>
                      </button>
                    );
                  })}
                </nav>

                <section
                  className={"crew-research__nodes crew-research__nodes--rank-" + rank}
                  aria-label={"Nodos del rango " + rankRoman[rank - 1]}
                >
                  <header className="crew-research__nodes-heading">
                    <strong>Rango {rankRoman[rank - 1]}</strong>
                    <span>{nodes.length} nodos</span>
                    {selectedRank?.status === "mastered" ? <small>DOMINADO</small> : null}
                  </header>

                  {nodes.map((node) => {
                    const nodeKnowledge = member.knowledge.filter((item) => (
                      item.source_rank === node.rank && item.source_node_index === node.node_index
                    ));
                    const isLearning = node.status === "learning";
                    const canLearn = member.is_active
                      && node.status === "available"
                      && node.content_configured
                      && node.task_requirements_configured
                      && node.goods_requirements_configured
                      && node.work_units_completed >= node.work_units_required;
                    const StatusIcon = node.status === "unlocked"
                      ? CheckCircle2
                      : isLearning
                        ? Clock3
                        : node.status === "available"
                          ? Circle
                          : LockKeyhole;

                    return (
                      <article
                        className={"crew-research__node crew-research__node--" + node.status}
                        key={node.node_code}
                      >
                        <div className="crew-research__node-main">
                          <span className="crew-research__node-number">{node.node_index}</span>
                          <div className="crew-research__node-copy">
                            <strong>{node.display_name}</strong>
                            <p>{node.summary}</p>
                          </div>
                          <span className={"crew-research__node-status crew-research__node-status--" + node.status}>
                            <StatusIcon size={12} />
                            <small>{statusLabel[node.status] ?? node.status}</small>
                          </span>
                        </div>

                        <div className="crew-research__node-details">
                          <span>Aprendizaje · {node.learning_seconds >= 3600
                            ? Math.floor(node.learning_seconds / 3600) + " h"
                            : Math.ceil(node.learning_seconds / 60) + " min"}</span>
                          {node.work_units_required > 0 ? (
                            <span>Trabajo · {node.work_units_completed}/{node.work_units_required} UT</span>
                          ) : null}
                          {node.work_products.map((product) => (
                            <span key={product.good_code}>
                              {product.good_code} · {product.work_units_per_item} UT/pieza
                            </span>
                          ))}
                          {node.goods_requirements.map((good) => (
                            <span key={good.good_code}>{good.good_code} × {good.quantity}</span>
                          ))}
                          {nodeKnowledge.map((item) => (
                            <span className="is-earned" key={item.knowledge_type + ":" + item.knowledge_code}>
                              {knowledgeLabel(item)}
                            </span>
                          ))}
                          {isLearning && node.learning_finishes_at ? (
                            <span>Termina en {remainingLearning(now, node.learning_finishes_at)}</span>
                          ) : null}
                        </div>

                        {canLearn ? (
                          <button
                            type="button"
                            className="crew-research__learn"
                            onClick={() => { void learn(node); }}
                            disabled={busyNode !== null}
                          >
                            {busyNode === node.node_code ? "Iniciando…" : "Iniciar aprendizaje"}
                          </button>
                        ) : null}

                        {!node.content_configured
                          || !node.task_requirements_configured
                          || !node.goods_requirements_configured ? (
                          <small className="crew-research__pending">
                            Requisitos de este nodo pendientes de configurar.
                          </small>
                        ) : null}
                      </article>
                    );
                  })}

                  {nodes.length === 0 ? (
                    <p className="crew-research__empty">No hay nodos registrados en este rango.</p>
                  ) : null}
                </section>
              </div>
            </>
          ) : null}
        </>
      ) : null}
    </section>
  );
}
