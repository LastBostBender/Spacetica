import { useCallback, useEffect, useMemo, useState } from "react";
import {
  Anvil,
  Asterisk,
  BookOpen,
  ChevronDown,
  Clock3,
  Crosshair,
  FlaskConical,
  Leaf,
  Plus,
  Shield,
  Cog,
  ScanSearch,
  Satellite,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { supabase } from "../../lib/supabase";
import { useAuth } from "../../hooks/useAuth";
import { ModuleHeader } from "../ModuleHeader";
import { ModuleLoadingState } from "../ModuleLoadingState";
import { generationRoman } from "../../lib/generation";
import { formatDisplayNumber } from "../../lib/numberFormat";

type CrewClass = "agriculture" | "engineering" | "science" | "warfare" | "defense";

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
  reward_definition: Record<string, unknown>;
};

type R = {
  rank: number;
  node_count: number;
  status: string;
};

type M = {
  id: string;
  class_code: CrewClass;
  professional_title: string;
  personal_name: string;
  level: number;
  personal_credits: number;
  promotion_cost_credits: number | null;
  is_active: boolean;
  ranks: R[];
  nodes: N[];
};

type D = { server_now: string; crew_members: M[] };

const classOrder: CrewClass[] = ["agriculture", "engineering", "science", "warfare", "defense"];

const branchPresentation: Record<CrewClass, { label: string; icon: LucideIcon }> = {
  agriculture: { label: "Agricultura", icon: Leaf },
  engineering: { label: "Ingeniería", icon: Cog },
  science: { label: "Ciencia", icon: FlaskConical },
  warfare: { label: "Guerra", icon: Crosshair },
  defense: { label: "Defensa", icon: Shield },
};

function remainingLearning(now: number, finishesAt: string): string {
  const remainingMinutes = Math.max(0, Math.ceil((Date.parse(finishesAt) - now) / 60_000));
  if (remainingMinutes >= 60) {
    return Math.floor(remainingMinutes / 60) + " h " + (remainingMinutes % 60) + " min";
  }
  return remainingMinutes + " min";
}

function formatResearchQuantity(value: number): string {
  return formatDisplayNumber(value);
}

function hasRewardEntries(value: unknown): boolean {
  if (Array.isArray(value)) return value.length > 0;
  return value !== null && value !== undefined && value !== false && value !== "";
}

function nodeAddsKnowledge(reward: Record<string, unknown>): boolean {
  return ["functions", "blueprints", "recipes", "submodule_families"].some((key) => (
    hasRewardEntries(reward[key])
  )) || hasRewardEntries(reward.passive) || hasRewardEntries(reward.resource_discovery);
}

function nodeUpdatesKnowledge(reward: Record<string, unknown>): boolean {
  return ["updates", "upgrades"].some((key) => hasRewardEntries(reward[key]));
}

const researchRewardLabels: Record<string, string> = {
  freeze_dried_protein: "Proteína liofilizada",
  synthetic_pizza: "Pizza sintética",
  cobrelite_ammunition: "Munición de cobrelita",
  cobrelite_patch: "Placa de cobrelita",
  cobrelite_bar: "Barra de cobrelita",
  cobrelite_pipe: "Tuberías de cobrelita",
  cobrelite_screw: "Tornillos de cobrelita",
  cobrelite_plate: "Placa de cobrelita",
  engine_drip_retrofeeder: "Retroalimentador de goteras",
  engine_leak_patch: "Retroalimentador de goteras",
  copper_ore: "mineral de cobrelita",
  petreoro: "Petrolongo",
  spatial_viscosity: "viscosidad espacial",
  chatarix: "Chatarix",
  norbio: "Ñorbio",
  tragoluz: "Tragoluz",
  fulgorcio: "Fulgorcio",
  escarchon: "Escarchón",
  sombrerio: "Sombrerio",
  pedorio: "Pedorio",
  zumbalita: "Zumbalita",
  chisporon: "Chisporón",
  solomio: "Solomio",
  mordeluz: "Mordeluz",
  revoltio: "Revoltio",
  tardalio: "Tardalio",
  pompurio: "Pompurio",
  raroxido: "Raróxido",
  estropicio: "Estropicio",
  mugrelula: "Mugrélula",
  nambrio: "Ñambrio",
  ferrumbio: "Ferrumbio",
  nicotril: "Nicotril",
  cobaltron: "Cobaltrón",
  plomurio: "Plomurio",
  vanadisco: "Vanadisco",
  titanurio: "Titanurio",
  osmelita: "Osmelita",
  iridon: "Iridón",
  xenocristal: "Xenocristal",
  brumario: "Brumario",
  grafenio: "Grafenio",
  siliconix: "Silicónix",
  ferraluz: "Ferraluz",
  paladrito: "Paladrito",
  rodonio: "Rodonio",
  luminita: "Luminita",
  vortelita: "Vortelita",
  cronocuarzo: "Cronocuarzo",
  heliodron: "Heliodrón",
  plasmurio: "Plasmurio",
  carbonio: "Carbonio",
  cuarzon: "Cuarzón",
  neodimio: "Neodimio",
  vantrax: "Vantrax",
  prismalio: "Prismalio",
  densitio: "Densitio",
  taquionita: "Taquionita",
  volframio: "Volframio",
  cinetita: "Cinetita",
  obsidron: "Obsidrón",
  gravital: "Gravital",
  arcanita: "Arcanita",
  umbrelio: "Umbrelio",
  singularita: "Singularita",
  ferrolux: "Ferrolux",
  silvetrio: "Silvetrio",
  quasarita: "Quasarita",
  nucleon: "Nucleón",
  isotoprax: "Isotoprax",
  magnetrilo: "Magnetrilo",
  estelario: "Estelario",
  hiperon: "Hiperón",
  vacuolita: "Vacuolita",
  exoterrio: "Exoterrio",
  planckita: "Planckita",
  graviton: "Gravitón",
  omniferrita: "Omniferrita",
};

function formatResourceDiscoveryName(label: string): string {
  return /^mineral de /i.test(label)
    ? "Mineral" + label.slice("mineral".length).toLowerCase()
    : label;
}

function rewardCodes(value: unknown): string[] {
  return Array.isArray(value)
    ? value.filter((code): code is string => typeof code === "string" && code.length > 0)
    : [];
}

function nodeAnvilRewards(reward: Record<string, unknown>): { code: string; label: string }[] {
  const codes = [
    ...rewardCodes(reward.recipes),
    ...rewardCodes(reward.blueprints),
    ...rewardCodes(reward.upgrades),
  ];

  return codes.map((code) => ({
    code,
    label: researchRewardLabels[code] ?? code.replaceAll("_", " "),
  }));
}

export function ResearchPanel({ now }: { now: number }) {
  const { user } = useAuth();
  const [data, setData] = useState<D | null>(null);
  const [selectedBranch, setSelectedBranch] = useState<CrewClass | null>(null);
  const [selectedMemberId, setSelectedMemberId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busyNode, setBusyNode] = useState<string | null>(null);
  const [expandedNodeCode, setExpandedNodeCode] = useState<string | null>(null);
  const [resourceNamesByCode, setResourceNamesByCode] = useState<Record<string, string>>({});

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

  const resourceDiscoveryCodes = useMemo(() => Array.from(new Set(
    (data?.crew_members ?? []).flatMap((crewMember) => crewMember.nodes.flatMap((node) => (
      rewardCodes(node.reward_definition.resource_discovery)
    ))),
  )).sort(), [data]);

  useEffect(() => {
    let active = true;
    if (resourceDiscoveryCodes.length === 0) {
      setResourceNamesByCode({});
      return () => { active = false; };
    }
    void supabase.from("goods").select("code,name").in("code", resourceDiscoveryCodes).then(({ data: goods, error: goodsError }) => {
      if (!active) return;
      if (goodsError || !goods) {
        setResourceNamesByCode({});
        return;
      }
      setResourceNamesByCode(Object.fromEntries(goods.map((good) => [good.code, good.name])));
    });
    return () => { active = false; };
  }, [resourceDiscoveryCodes]);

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
  const nextRank = member?.ranks.find((rankItem) => (
    rankItem.status !== "active" && rankItem.status !== "mastered"
  ))?.rank ?? null;
  const visibleRanks = member?.ranks.filter((rankItem) => (
    rankItem.status === "active"
    || rankItem.status === "mastered"
    || rankItem.rank === nextRank
  )) ?? [];

  useEffect(() => {
    if (member && selectedMemberId !== member.id) {
      setSelectedMemberId(member.id);
      setExpandedNodeCode(
        member.nodes.find((node) => node.status === "unlocked")?.node_code ?? null,
      );
    }
  }, [member, selectedMemberId]);

  const hasExpiredLearning = onboardCrew.some((crewMember) => crewMember.nodes.some((node) => (
    node.status === "learning"
    && Boolean(node.learning_finishes_at)
    && Date.parse(node.learning_finishes_at as string) <= now
  )));

  useEffect(() => {
    if (hasExpiredLearning) void reload();
  }, [hasExpiredLearning, reload]);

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
    <section className={"crew-research" + (!data && !error ? " is-loading" : "")}>
      <div className="crew-research__sticky-controls">
        <ModuleHeader
          title="Investigación"
          titleIcon={BookOpen}
          showContext={false}
        />

        {error ? <p className="crew-research__error" role="alert">{error}</p> : null}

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
                        setExpandedNodeCode(
                          first?.nodes.find((node) => node.status === "unlocked")?.node_code ?? null,
                        );
                      }}
                    >
                      <Icon size={17} strokeWidth={1.7} />
                    </button>
                  );
                })}
              </nav>
            ) : null}

            {branchMembers.length > 1 ? (
              <nav className="crew-hologram crew-research__members" aria-label={"Especialistas de " + branchPresentation[activeBranch].label}>
                {branchMembers.map((item) => (
                  <button
                    key={item.id}
                    type="button"
                    className={member?.id === item.id ? "is-selected" : ""}
                    aria-pressed={member?.id === item.id}
                    onClick={() => {
                      setSelectedMemberId(item.id);
                      setExpandedNodeCode(
                        item.nodes.find((node) => node.status === "unlocked")?.node_code ?? null,
                      );
                    }}
                  >
                    <span>{item.personal_name}</span>
                  </button>
                ))}
              </nav>
            ) : null}
          </>
        ) : null}
      </div>

      {!data && !error ? <ModuleLoadingState message="Sincronizando investigación…" /> : null}

      {data && onboardCrew.length === 0 ? (
        <div className="crew-research__empty">
          No hay especialistas a bordo para desarrollar investigación.
        </div>
      ) : null}

      {data && onboardCrew.length > 0 && activeBranch ? (
        <>
          {member ? (
            <div className="crew-research__layout">
              {visibleRanks.map((rankItem) => {
                const rankNodes = member.nodes.filter((node) => node.rank === rankItem.rank);
                const rankIsUnlocked = rankItem.status === "active" || rankItem.status === "mastered";
                const showRankGate = !rankIsUnlocked;
                return (
                  <section
                    className={"crew-research__rank-group crew-research__nodes--rank-" + rankItem.rank}
                    key={rankItem.rank}
                    aria-label={"Generación " + generationRoman(rankItem.rank)}
                  >
                    <div className={"crew-research__rank crew-research__rank--" + rankItem.rank}>
                      <span>GENERACIÓN</span>
                      <strong>{generationRoman(rankItem.rank)}</strong>
                    </div>
                    <div className="crew-research__rank-content">
                      {rankIsUnlocked ? (
                        <div className={"crew-research__nodes crew-research__nodes--rank-" + rankItem.rank}>
                        {rankNodes.map((node) => {
                          const isUnlocked = node.status === "unlocked";
                          const isLearning = node.status === "learning";
                          const expanded = expandedNodeCode === node.node_code;
                          const reward = node.reward_definition ?? {};
                          const BranchIcon = branchPresentation[member.class_code].icon;
                          const anvilRewards = nodeAnvilRewards(reward);
                          const addsKnowledge = anvilRewards.length === 0 && nodeAddsKnowledge(reward);
                          const updatesKnowledge = anvilRewards.length === 0 && nodeUpdatesKnowledge(reward);
                          const workProduct = node.work_products[0] ?? null;
                          const workUnitsPerItem = Math.max(1, workProduct?.work_units_per_item ?? 1);
                          const quantityRequired = workProduct
                            ? Math.ceil(node.work_units_required / workUnitsPerItem)
                            : 0;
                          const quantityCompleted = workProduct
                            ? Math.min(quantityRequired, Math.floor(node.work_units_completed / workUnitsPerItem))
                            : 0;
                          const progress = node.work_units_required > 0
                            ? Math.max(0, Math.min(100, (node.work_units_completed / node.work_units_required) * 100))
                            : 0;
                          const taskConfigured = Boolean(
                            node.content_configured
                            && node.task_requirements_configured
                            && node.goods_requirements_configured
                            && workProduct
                            && node.work_units_required > 0
                          );
                          const canUnlock = member.is_active
                            && node.status === "available"
                            && taskConfigured
                            && node.work_units_completed >= node.work_units_required;
                          const productName = workProduct?.good_code === "cobrelite_bar"
                            ? "Barra de cobrelita"
                            : (workProduct?.good_code ?? "").replaceAll("_", " ");

                          return (
                            <article
                              className={
                                "crew-research__node crew-research__node--" + node.status
                                + (isUnlocked ? " is-unlocked" : " is-task-locked")
                                + " crew-research__node--" + member.class_code
                                + (expanded ? " is-expanded" : "")
                              }
                              key={node.node_code}
                            >
                              {isUnlocked ? (
                                <>
                                  <button
                                    type="button"
                                    className="crew-research__node-trigger"
                                    onClick={() => setExpandedNodeCode((current) => (
                                      current === node.node_code ? null : node.node_code
                                    ))}
                                    aria-expanded={expanded}
                                    aria-controls={"research-node-detail-" + node.node_code}
                                  >
                                    <span className={"crew-research__node-icon crew-research__node-icon--" + member.class_code}>
                                      <BranchIcon size={19} strokeWidth={1.6} aria-hidden="true" />
                                    </span>
                                    <span className="crew-research__node-identity">
                                      <strong>{node.display_name}</strong>
                                    </span>
                                    <ChevronDown
                                      className={"crew-research__node-chevron" + (expanded ? " is-expanded" : "")}
                                      size={16}
                                      aria-hidden="true"
                                    />
                                  </button>
                                  {expanded ? (
                                    <div id={"research-node-detail-" + node.node_code} className="crew-hologram crew-research__node-expanded">
                                      <p>{node.summary}</p>
                                      <div className="crew-research__node-rule" aria-hidden="true" />
                                      <div className="crew-research__reward-icons">
                                        {anvilRewards.map((item) => (
                                          <div className="crew-research__reward-line" key={item.code}>
                                            <Plus className="crew-research__reward-plus" size={13} strokeWidth={2.2} aria-hidden="true" />
                                            <Anvil className="crew-research__reward-anvil" size={14} strokeWidth={1.8} aria-hidden="true" />
                                            <span>{item.label}</span>
                                          </div>
                                        ))}
                                        {rewardCodes(reward.resource_discovery).map((code) => (
                                          <div className="crew-research__reward-line" key={"discovery-" + code}>
                                            <Plus className="crew-research__reward-plus" size={13} strokeWidth={2.2} aria-hidden="true" />
                                            <Satellite className="crew-research__reward-satellite" size={14} strokeWidth={1.8} aria-hidden="true" />
                                            <span>{formatResourceDiscoveryName(resourceNamesByCode[code] ?? researchRewardLabels[code] ?? code.replaceAll("_", " "))}</span>
                                          </div>
                                        ))}
                                        {addsKnowledge ? (
                                          <span title="Añade conocimiento" aria-label="Añade conocimiento">
                                            <Plus size={13} strokeWidth={2.2} />
                                          </span>
                                        ) : null}
                                        {updatesKnowledge ? (
                                          <span title="Actualiza conocimiento" aria-label="Actualiza conocimiento">
                                            <Asterisk size={14} strokeWidth={2} />
                                          </span>
                                        ) : null}
                                      </div>
                                    </div>
                                  ) : null}
                                </>
                              ) : (
                                <>
                                  <div className="crew-research__locked-veil" aria-hidden="true">
                                    <span className="crew-research__node-icon">
                                      <BranchIcon size={19} strokeWidth={1.6} />
                                    </span>
                                    <span className="crew-research__node-identity">
                                      <strong>{node.display_name}</strong>
                                    </span>
                                    <ChevronDown size={16} />
                                  </div>
                                  <div className="crew-research__task-overlay">
                                    {rewardCodes(reward.resource_discovery).map((code) => (
                                      <div className="crew-research__reward-line" key={"discovery-preview-" + code}>
                                        <Plus className="crew-research__reward-plus" size={13} strokeWidth={2.2} aria-hidden="true" />
                                            <Satellite className="crew-research__reward-satellite" size={14} strokeWidth={1.8} aria-hidden="true" />
                                        <span>{formatResourceDiscoveryName(resourceNamesByCode[code] ?? researchRewardLabels[code] ?? code.replaceAll("_", " "))}</span>
                                      </div>
                                    ))}
                                    {node.status === "locked" ? (
                                      <div className="crew-research__prerequisite">
                                        Desbloquear nodo anterior
                                      </div>
                                    ) : null}
                                    {isLearning && node.learning_finishes_at ? (
                                      <div className="crew-research__learning-time">
                                        <Clock3 size={13} aria-hidden="true" />
                                        <span>Aprendizaje en curso</span>
                                        <strong>{remainingLearning(now, node.learning_finishes_at)}</strong>
                                      </div>
                                    ) : taskConfigured && workProduct ? (
                                      <>
                                        <div className="crew-research__task-row">
                                          <span>{productName}</span>
                                          <strong>
                                            {formatResearchQuantity(quantityRequired)}
                                            {" / "}
                                            {formatResearchQuantity(quantityCompleted)}
                                          </strong>
                                        </div>
                                        <div
                                          className="crew-research__progress"
                                          role="progressbar"
                                          aria-label={"Progreso de la tarea de investigación"}
                                          aria-valuemin={0}
                                          aria-valuemax={100}
                                          aria-valuenow={Math.round(progress)}
                                        >
                                          <span style={{ width: progress + "%" }} />
                                        </div>
                                        {canUnlock ? (
                                          <button
                                            type="button"
                                            className="crew-research__unlock"
                                            onClick={() => { void learn(node); }}
                                            disabled={busyNode !== null}
                                          >
                                            {busyNode === node.node_code ? "Iniciando…" : "Iniciar aprendizaje"}
                                          </button>
                                        ) : null}
                                      </>
                                    ) : (
                                      <span className="crew-research__task-pending">
                                        Tarea de investigación pendiente de configurar.
                                      </span>
                                    )}
                                  </div>
                                </>
                              )}
                            </article>
                          );
                        })}
                        {rankNodes.length === 0 ? (
                          <p className="crew-research__empty">No hay nodos registrados en esta generación.</p>
                        ) : null}
                        </div>
                      ) : showRankGate ? (
                        <div className="crew-research__rank-task">
                          <div className="crew-research__rank-task-heading">
                            <strong>Generación bloqueada</strong>
                            <span>{rankItem.rank > member.level ? "Nivel requerido" : "En espera"}</span>
                          </div>
                          <p>
                            {rankItem.rank > member.level
                              ? "Alcanza la generación " + generationRoman(rankItem.rank) + " para acceder."
                              : "Desbloquea todos los nodos de la generación anterior para acceder."}
                          </p>
                        </div>
                      ) : null}
                    </div>
                  </section>
                );
              })}
            </div>
          ) : null}
        </>
      ) : null}
    </section>
  );
}
