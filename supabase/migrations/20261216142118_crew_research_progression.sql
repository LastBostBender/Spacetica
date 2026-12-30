
CREATE TABLE IF NOT EXISTS private.crew_research_settings (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  initial_task_count integer NOT NULL DEFAULT 2 CHECK (initial_task_count > 0),
  task_growth_factor numeric(6,4) NOT NULL DEFAULT 1.0800 CHECK (task_growth_factor > 1),
  learning_start_seconds integer NOT NULL DEFAULT 600 CHECK (learning_start_seconds > 0),
  learning_final_seconds integer NOT NULL DEFAULT 10800 CHECK (learning_final_seconds >= learning_start_seconds),
  promotion_salary_hours numeric(5,2) NOT NULL DEFAULT 1.00 CHECK (promotion_salary_hours > 0),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO private.crew_research_settings(singleton) VALUES (true)
ON CONFLICT (singleton) DO NOTHING;

CREATE TABLE IF NOT EXISTS private.crew_research_rank_catalog (
  rank smallint PRIMARY KEY CHECK (rank BETWEEN 1 AND 6),
  node_count smallint NOT NULL CHECK (node_count > 0),
  qualification_tasks_required integer,
  qualification_product_codes text[] NOT NULL DEFAULT ARRAY[]::text[],
  qualification_configured boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK ((rank = 1 AND qualification_tasks_required IS NULL) OR rank > 1)
);
INSERT INTO private.crew_research_rank_catalog(rank,node_count)
VALUES (1,3),(2,5),(3,7),(4,11),(5,13),(6,17)
ON CONFLICT (rank) DO UPDATE SET node_count=EXCLUDED.node_count;

CREATE TABLE IF NOT EXISTS private.crew_research_node_catalog (
  class_code text NOT NULL CHECK (class_code = ANY (
    ARRAY['agriculture','engineering','science','warfare','defense']
  )),
  rank smallint NOT NULL REFERENCES private.crew_research_rank_catalog(rank),
  node_index smallint NOT NULL CHECK (node_index > 0),
  node_code text NOT NULL UNIQUE,
  display_name text NOT NULL,
  summary text NOT NULL DEFAULT '',
  learning_seconds integer NOT NULL DEFAULT 0 CHECK (learning_seconds >= 0),
  tasks_required integer NOT NULL DEFAULT 0 CHECK (tasks_required >= 0),
  task_product_codes text[] NOT NULL DEFAULT ARRAY[]::text[],
  task_requirements_configured boolean NOT NULL DEFAULT false,
  goods_requirements jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(goods_requirements)='array'),
  goods_requirements_configured boolean NOT NULL DEFAULT false,
  content_configured boolean NOT NULL DEFAULT false,
  reward_definition jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(class_code,rank,node_index)
);

WITH profession(class_code,first_node_code,first_node_name,first_summary,reward) AS (
  VALUES
  ('science','science_mineralogy_1','Mineralogía I',
   'Mejora la prospección de mineral de cobre y establece el conocimiento para elaborar barras de cobrelita.',
   '{"passive":{"effect":"resource_discovery","target":"copper_ore","status":"design_only"},"blueprints":["cobrelite_bar"],"combat_status":"not_applicable"}'::jsonb),
  ('agriculture','agriculture_culinary_1','Cocina orbital I',
   'Mejora el hallazgo de Viscosidad espacial y establece el conocimiento para elaborar Pizza sintética.',
   '{"passive":{"effect":"resource_discovery","target":"spatial_viscosity","status":"design_only"},"blueprints":["synthetic_pizza"]}'::jsonb),
  ('warfare','warfare_ballistics_1','Balística I',
   'Conocimiento inicial para mejorar la munición de cobrelita y establecer su elaboración.',
   '{"passive":{"effect":"damage_bonus","target":"cobrelite_ammo","status":"future_combat"},"blueprints":["cobrelite_ammo"]}'::jsonb),
  ('defense','defense_hull_integrity_1','Integridad estructural I',
   'Conocimiento inicial para reforzar la integridad del casco y elaborar parches de cobrelita.',
   '{"passive":{"effect":"hull_integrity_bonus","status":"future_combat"},"blueprints":["cobrelite_patch"]}'::jsonb),
  ('engineering','engineering_auxiliary_systems_1','Sistemas auxiliares I',
   'Habilita el conocimiento para elaborar sondas de análisis y desarrollar submódulos de motor.',
   '{"blueprints":["analysis_probe"],"submodule_families":["engine_horsepower","engine_cargo_capacity"],"status":"design_only"}'::jsonb)
),
all_nodes AS (
  SELECT p.class_code,r.rank,g.node_index,p.first_node_code,p.first_node_name,p.first_summary,p.reward
  FROM profession p
  CROSS JOIN private.crew_research_rank_catalog r
  CROSS JOIN LATERAL generate_series(1,r.node_count) AS g(node_index)
),
ordered AS (
  SELECT *,
    row_number() OVER (PARTITION BY class_code ORDER BY rank,node_index) - 1 AS global_index
  FROM all_nodes
)
INSERT INTO private.crew_research_node_catalog(
  class_code,rank,node_index,node_code,display_name,summary,
  learning_seconds,tasks_required,content_configured,
  task_requirements_configured,goods_requirements_configured,reward_definition
)
SELECT
  class_code,rank,node_index,
  CASE WHEN rank=1 AND node_index=1 THEN first_node_code
       ELSE class_code||'_rank_'||rank||'_node_'||node_index END,
  CASE WHEN rank=1 AND node_index=1 THEN first_node_name
       ELSE 'Investigación pendiente · Rango '||rank||' · Nodo '||node_index END,
  CASE WHEN rank=1 AND node_index=1 THEN first_summary
       ELSE 'Contenido, tareas y materiales por definir.' END,
  CASE WHEN global_index=0 THEN 0
       ELSE round(600::numeric * power(18::numeric,(global_index-1)::numeric/54::numeric))::integer
  END,
  CASE WHEN global_index=0 THEN 0
       ELSE ceil((SELECT initial_task_count::numeric*power(task_growth_factor,global_index-1)
                  FROM private.crew_research_settings WHERE singleton=true))::integer
  END,
  rank=1 AND node_index=1,
  false,false,
  CASE WHEN rank=1 AND node_index=1 THEN reward ELSE '{}'::jsonb END
FROM ordered
ON CONFLICT (class_code,rank,node_index) DO UPDATE
SET learning_seconds=EXCLUDED.learning_seconds,
    tasks_required=EXCLUDED.tasks_required,
    updated_at=clock_timestamp();

CREATE TABLE IF NOT EXISTS private.crew_research_rank_progress (
  crew_member_id uuid NOT NULL REFERENCES public.crew_members(id) ON DELETE CASCADE,
  rank smallint NOT NULL REFERENCES private.crew_research_rank_catalog(rank),
  status text NOT NULL DEFAULT 'locked' CHECK (status IN ('locked','qualifying','active','mastered')),
  qualifying_tasks_completed integer NOT NULL DEFAULT 0 CHECK (qualifying_tasks_completed >= 0),
  activated_at timestamptz,
  mastered_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(crew_member_id,rank)
);

CREATE TABLE IF NOT EXISTS private.crew_research_node_progress (
  crew_member_id uuid NOT NULL REFERENCES public.crew_members(id) ON DELETE CASCADE,
  class_code text NOT NULL,
  rank smallint NOT NULL,
  node_index smallint NOT NULL,
  status text NOT NULL DEFAULT 'locked' CHECK (status IN ('locked','available','learning','unlocked')),
  tasks_completed integer NOT NULL DEFAULT 0 CHECK (tasks_completed >= 0),
  learning_started_at timestamptz,
  learning_finishes_at timestamptz,
  unlocked_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(crew_member_id,rank,node_index),
  FOREIGN KEY(class_code,rank,node_index)
    REFERENCES private.crew_research_node_catalog(class_code,rank,node_index)
    ON DELETE CASCADE,
  CHECK ((status='learning' AND learning_started_at IS NOT NULL AND learning_finishes_at IS NOT NULL) OR status<>'learning')
);

CREATE TABLE IF NOT EXISTS private.crew_research_fabrication_ledger (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  production_event_id uuid NOT NULL,
  crew_member_id uuid NOT NULL REFERENCES public.crew_members(id) ON DELETE CASCADE,
  owner_player_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
  class_code text NOT NULL,
  good_code text NOT NULL,
  quantity integer NOT NULL CHECK (quantity > 0),
  experience_points_awarded bigint NOT NULL DEFAULT 0 CHECK (experience_points_awarded >= 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE(production_event_id,crew_member_id,good_code)
);

ALTER TABLE private.crew_research_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.crew_research_rank_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.crew_research_node_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.crew_research_rank_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.crew_research_node_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.crew_research_fabrication_ledger ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON private.crew_research_settings FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.crew_research_rank_catalog FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.crew_research_node_catalog FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.crew_research_rank_progress FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.crew_research_node_progress FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.crew_research_fabrication_ledger FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.seed_crew_research_member()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
BEGIN
  INSERT INTO private.crew_research_rank_progress(crew_member_id,rank,status,activated_at)
  SELECT NEW.id,r.rank,
    CASE WHEN r.rank=1 THEN 'active'
         WHEN r.rank=2 AND NEW.level>=2 THEN 'qualifying'
         ELSE 'locked' END,
    CASE WHEN r.rank=1 THEN clock_timestamp() ELSE NULL END
  FROM private.crew_research_rank_catalog r
  ON CONFLICT DO NOTHING;

  INSERT INTO private.crew_research_node_progress(
    crew_member_id,class_code,rank,node_index,status,unlocked_at
  )
  SELECT NEW.id,NEW.class_code,n.rank,n.node_index,
    CASE WHEN n.rank=1 AND n.node_index=1 THEN 'unlocked' ELSE 'locked' END,
    CASE WHEN n.rank=1 AND n.node_index=1 THEN clock_timestamp() ELSE NULL END
  FROM private.crew_research_node_catalog n
  WHERE n.class_code=NEW.class_code
  ON CONFLICT DO NOTHING;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS crew_members_seed_research_progress ON public.crew_members;
CREATE TRIGGER crew_members_seed_research_progress
AFTER INSERT ON public.crew_members
FOR EACH ROW EXECUTE FUNCTION private.seed_crew_research_member();

INSERT INTO private.crew_research_rank_progress(crew_member_id,rank,status,activated_at)
SELECT m.id,r.rank,
  CASE WHEN r.rank=1 THEN 'active'
       WHEN r.rank=2 AND m.level>=2 THEN 'qualifying'
       ELSE 'locked' END,
  CASE WHEN r.rank=1 THEN m.hired_at ELSE NULL END
FROM public.crew_members m CROSS JOIN private.crew_research_rank_catalog r
ON CONFLICT DO NOTHING;

INSERT INTO private.crew_research_node_progress(crew_member_id,class_code,rank,node_index,status,unlocked_at)
SELECT m.id,m.class_code,n.rank,n.node_index,
  CASE WHEN n.rank=1 AND n.node_index=1 THEN 'unlocked' ELSE 'locked' END,
  CASE WHEN n.rank=1 AND n.node_index=1 THEN m.hired_at ELSE NULL END
FROM public.crew_members m
JOIN private.crew_research_node_catalog n ON n.class_code=m.class_code
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION private.refresh_crew_research_progress(p_crew_member_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
BEGIN
  UPDATE private.crew_research_node_progress p
  SET status='unlocked',unlocked_at=p.learning_finishes_at,
      learning_started_at=NULL,learning_finishes_at=NULL,updated_at=clock_timestamp()
  WHERE p.crew_member_id=p_crew_member_id
    AND p.status='learning'
    AND p.learning_finishes_at<=clock_timestamp();

  UPDATE private.crew_research_rank_progress rp
  SET status='mastered',mastered_at=clock_timestamp(),updated_at=clock_timestamp()
  WHERE rp.crew_member_id=p_crew_member_id
    AND rp.status='active'
    AND NOT EXISTS (
      SELECT 1
      FROM private.crew_research_node_catalog nc
      LEFT JOIN private.crew_research_node_progress np
        ON np.crew_member_id=rp.crew_member_id
       AND np.rank=nc.rank AND np.node_index=nc.node_index
      WHERE nc.rank=rp.rank
        AND nc.class_code=(SELECT class_code FROM public.crew_members WHERE id=p_crew_member_id)
        AND COALESCE(np.status,'locked')<>'unlocked'
    );

  UPDATE private.crew_research_node_progress np
  SET status='available',updated_at=clock_timestamp()
  FROM private.crew_research_node_catalog nc,
       private.crew_research_rank_progress rp
  WHERE np.crew_member_id=p_crew_member_id
    AND nc.class_code=np.class_code AND nc.rank=np.rank AND nc.node_index=np.node_index
    AND rp.crew_member_id=np.crew_member_id AND rp.rank=np.rank AND rp.status='active'
    AND nc.content_configured AND nc.task_requirements_configured AND nc.goods_requirements_configured
    AND np.status='locked'
    AND (
      np.node_index=1
      OR EXISTS (
        SELECT 1 FROM private.crew_research_node_progress prev
        WHERE prev.crew_member_id=np.crew_member_id
          AND prev.rank=np.rank AND prev.node_index=np.node_index-1
          AND prev.status='unlocked'
      )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_crew_profession_synergy(p_ship_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $function$
  WITH ordered AS (
    SELECT m.class_code,m.level,
      row_number() OVER (PARTITION BY m.class_code ORDER BY m.level DESC,m.hired_at,m.id) AS position,
      max(m.level) OVER (PARTITION BY m.class_code) AS highest_level,
      count(*) OVER (PARTITION BY m.class_code) AS crew_count
    FROM public.crew_members m
    WHERE m.assigned_ship_id=p_ship_id AND m.status='onboard'
  ),
  marginal(position,time_points,resource_points) AS (
    VALUES (2,15.0,10.0),(3,7.5,5.0),(4,3.75,2.5),(5,1.875,1.25)
  ),
  totals AS (
    SELECT o.class_code,o.crew_count,
      round(sum(COALESCE(m.time_points,0) *
        CASE o.highest_level-o.level
          WHEN 0 THEN 1.00 WHEN 1 THEN 0.85 WHEN 2 THEN 0.70
          WHEN 3 THEN 0.55 WHEN 4 THEN 0.40 ELSE 0.25 END
      )::numeric,2) AS time_reduction_percent,
      round(sum(COALESCE(m.resource_points,0) *
        CASE o.highest_level-o.level
          WHEN 0 THEN 1.00 WHEN 1 THEN 0.85 WHEN 2 THEN 0.70
          WHEN 3 THEN 0.55 WHEN 4 THEN 0.40 ELSE 0.25 END
      )::numeric,2) AS resource_reduction_percent
    FROM ordered o
    LEFT JOIN marginal m ON m.position=o.position
    WHERE o.position<=5
    GROUP BY o.class_code,o.crew_count
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'class_code',class_code,
    'crew_count',crew_count,
    'time_reduction_percent',time_reduction_percent,
    'resource_reduction_percent',resource_reduction_percent
  ) ORDER BY class_code),'[]'::jsonb)
  FROM totals;
$function$;

CREATE OR REPLACE FUNCTION private.record_crew_fabrication(
  p_production_event_id uuid,p_crew_member_id uuid,p_ship_id uuid,p_good_code text,p_quantity integer
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_member public.crew_members%ROWTYPE;
  v_inserted bigint;
  v_node_tasks integer:=0;
BEGIN
  IF p_production_event_id IS NULL OR p_crew_member_id IS NULL OR p_ship_id IS NULL
     OR btrim(COALESCE(p_good_code,''))='' OR p_quantity IS NULL OR p_quantity<=0 THEN
    RAISE EXCEPTION 'INVALID_CREW_FABRICATION_EVENT' USING ERRCODE='22023';
  END IF;

  SELECT m.* INTO v_member
  FROM public.crew_members m
  WHERE m.id=p_crew_member_id AND m.assigned_ship_id=p_ship_id AND m.status='onboard'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREW_FABRICATION_SPECIALIST_NOT_ONBOARD' USING ERRCODE='55000';
  END IF;

  INSERT INTO private.crew_research_fabrication_ledger(
    production_event_id,crew_member_id,owner_player_id,ship_id,class_code,good_code,quantity,experience_points_awarded
  )
  VALUES (p_production_event_id,v_member.id,v_member.owner_player_id,p_ship_id,
          v_member.class_code,p_good_code,p_quantity,p_quantity)
  ON CONFLICT(production_event_id,crew_member_id,good_code) DO NOTHING;
  GET DIAGNOSTICS v_inserted=ROW_COUNT;
  IF v_inserted=0 THEN
    RETURN jsonb_build_object('recorded',false,'reason','DUPLICATE_EVENT');
  END IF;

  UPDATE public.crew_members
  SET experience_points=experience_points+p_quantity
  WHERE id=v_member.id;

  UPDATE private.crew_research_node_progress np
  SET tasks_completed=least(nc.tasks_required,np.tasks_completed+p_quantity),
      updated_at=clock_timestamp()
  FROM private.crew_research_node_catalog nc
  WHERE np.crew_member_id=v_member.id AND np.class_code=v_member.class_code
    AND np.rank=nc.rank AND np.node_index=nc.node_index AND nc.class_code=v_member.class_code
    AND np.status='available' AND nc.task_requirements_configured
    AND p_good_code=ANY(nc.task_product_codes)
    AND np.tasks_completed<nc.tasks_required;
  GET DIAGNOSTICS v_node_tasks=ROW_COUNT;

  UPDATE private.crew_research_rank_progress rp
  SET qualifying_tasks_completed=least(rc.qualification_tasks_required,rp.qualifying_tasks_completed+p_quantity),
      updated_at=clock_timestamp()
  FROM private.crew_research_rank_catalog rc
  WHERE rp.crew_member_id=v_member.id AND rp.rank=rc.rank
    AND rp.status='qualifying' AND rc.qualification_configured
    AND p_good_code=ANY(rc.qualification_product_codes)
    AND rp.qualifying_tasks_completed<rc.qualification_tasks_required
    AND rp.rank<=v_member.level;

  UPDATE private.crew_research_rank_progress rp
  SET status='active',activated_at=clock_timestamp(),updated_at=clock_timestamp()
  FROM private.crew_research_rank_catalog rc
  WHERE rp.crew_member_id=v_member.id AND rp.rank=rc.rank
    AND rp.status='qualifying' AND rc.qualification_configured
    AND rp.qualifying_tasks_completed>=rc.qualification_tasks_required
    AND NOT EXISTS (
      SELECT 1 FROM private.crew_research_rank_progress prev
      WHERE prev.crew_member_id=rp.crew_member_id AND prev.rank=rp.rank-1
        AND prev.status NOT IN ('active','mastered')
    );

  UPDATE private.crew_research_rank_progress rp
  SET status='qualifying',updated_at=clock_timestamp()
  WHERE rp.crew_member_id=v_member.id AND rp.status='locked' AND rp.rank<=v_member.level
    AND rp.rank=(
      SELECT min(next_rank.rank) FROM private.crew_research_rank_progress next_rank
      WHERE next_rank.crew_member_id=v_member.id AND next_rank.status='locked'
        AND next_rank.rank<=v_member.level AND next_rank.rank>1
    )
    AND EXISTS (
      SELECT 1 FROM private.crew_research_rank_progress prev
      WHERE prev.crew_member_id=rp.crew_member_id AND prev.rank=rp.rank-1
        AND prev.status IN ('active','mastered')
    );

  RETURN jsonb_build_object('recorded',true,'experience_points_awarded',p_quantity,
                            'node_progress_rows_updated',v_node_tasks);
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_crew_research()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_uid uuid:=auth.uid();
  v_ship_id uuid;
  v_member_id uuid;
  v_crew jsonb;
  v_synergy jsonb;
  v_settings jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT s.id INTO v_ship_id FROM public.ships s
  WHERE s.player_id=v_uid ORDER BY s.created_at DESC LIMIT 1;
  IF v_ship_id IS NULL THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  FOR v_member_id IN
    SELECT m.id FROM public.crew_members m WHERE m.owner_player_id=v_uid
  LOOP
    PERFORM private.refresh_crew_research_progress(v_member_id);
  END LOOP;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id',m.id,'class_code',m.class_code,'professional_title',m.professional_title,
      'personal_name',m.personal_name,'level',m.level,'experience_points',m.experience_points,
      'status',m.status,'personal_credits',m.personal_credits,
      'promotion_cost_credits',CASE WHEN m.level<6
        THEN greatest(1,round(private.crew_salary_per_hour(m.level)*st.promotion_salary_hours)::bigint)
        ELSE NULL END,
      'is_active',m.status='onboard' AND m.assigned_ship_id=v_ship_id,
      'ranks',(
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
          'rank',rp.rank,'node_count',rc.node_count,'status',rp.status,
          'qualifying_tasks_completed',rp.qualifying_tasks_completed,
          'qualification_tasks_required',rc.qualification_tasks_required,
          'qualification_configured',rc.qualification_configured
        ) ORDER BY rp.rank),'[]'::jsonb)
        FROM private.crew_research_rank_progress rp
        JOIN private.crew_research_rank_catalog rc ON rc.rank=rp.rank
        WHERE rp.crew_member_id=m.id
      ),
      'nodes',(
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
          'rank',nc.rank,'node_index',nc.node_index,'node_code',nc.node_code,
          'display_name',nc.display_name,'summary',nc.summary,'status',np.status,
          'learning_seconds',nc.learning_seconds,'tasks_required',nc.tasks_required,
          'tasks_completed',np.tasks_completed,'learning_started_at',np.learning_started_at,
          'learning_finishes_at',np.learning_finishes_at,'unlocked_at',np.unlocked_at,
          'content_configured',nc.content_configured,
          'task_requirements_configured',nc.task_requirements_configured,
          'goods_requirements_configured',nc.goods_requirements_configured,
          'reward_definition',nc.reward_definition
        ) ORDER BY nc.rank,nc.node_index),'[]'::jsonb)
        FROM private.crew_research_node_catalog nc
        JOIN private.crew_research_node_progress np
          ON np.crew_member_id=m.id AND np.class_code=nc.class_code
         AND np.rank=nc.rank AND np.node_index=nc.node_index
        WHERE nc.class_code=m.class_code
      )
    ) ORDER BY m.hired_at,m.personal_name
  ),'[]'::jsonb)
  INTO v_crew
  FROM public.crew_members m
  CROSS JOIN private.crew_research_settings st
  WHERE m.owner_player_id=v_uid AND st.singleton=true;

  SELECT private.get_crew_profession_synergy(v_ship_id) INTO v_synergy;
  SELECT to_jsonb(st) INTO v_settings
  FROM private.crew_research_settings st WHERE st.singleton=true;

  RETURN jsonb_build_object(
    'server_now',clock_timestamp(),
    'crew_members',COALESCE(v_crew,'[]'::jsonb),
    'profession_synergy',COALESCE(v_synergy,'[]'::jsonb),
    'settings',COALESCE(v_settings,'{}'::jsonb)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.start_crew_research_node(
  p_crew_member_id uuid,p_rank smallint,p_node_index smallint
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_uid uuid:=auth.uid();
  v_member public.crew_members%ROWTYPE;
  v_node private.crew_research_node_catalog%ROWTYPE;
  v_progress private.crew_research_node_progress%ROWTYPE;
  v_rank_progress private.crew_research_rank_progress%ROWTYPE;
  v_ship_id uuid;
  v_requirement jsonb;
  v_good_code text;
  v_quantity integer;
  v_available integer;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT s.id INTO v_ship_id FROM public.ships s
  WHERE s.player_id=v_uid ORDER BY s.created_at DESC LIMIT 1;

  SELECT m.* INTO v_member
  FROM public.crew_members m
  WHERE m.id=p_crew_member_id AND m.owner_player_id=v_uid
    AND m.status='onboard' AND m.assigned_ship_id=v_ship_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESEARCH_SPECIALIST_NOT_ONBOARD' USING ERRCODE='55000';
  END IF;

  PERFORM private.refresh_crew_research_progress(v_member.id);

  SELECT nc.* INTO v_node
  FROM private.crew_research_node_catalog nc
  WHERE nc.class_code=v_member.class_code AND nc.rank=p_rank AND nc.node_index=p_node_index
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RESEARCH_NODE_NOT_FOUND' USING ERRCODE='P0002';
  END IF;

  SELECT rp.* INTO v_rank_progress
  FROM private.crew_research_rank_progress rp
  WHERE rp.crew_member_id=v_member.id AND rp.rank=p_rank
  FOR UPDATE;
  IF NOT FOUND OR v_rank_progress.status<>'active' OR p_rank>v_member.level THEN
    RAISE EXCEPTION 'RESEARCH_RANK_NOT_ACTIVE' USING ERRCODE='55000';
  END IF;

  IF NOT v_node.content_configured OR NOT v_node.task_requirements_configured
     OR NOT v_node.goods_requirements_configured THEN
    RAISE EXCEPTION 'RESEARCH_NODE_NOT_CONFIGURED' USING ERRCODE='55000';
  END IF;

  SELECT np.* INTO v_progress
  FROM private.crew_research_node_progress np
  WHERE np.crew_member_id=v_member.id AND np.rank=p_rank AND np.node_index=p_node_index
  FOR UPDATE;
  IF NOT FOUND OR v_progress.status NOT IN ('available','locked') THEN
    RAISE EXCEPTION 'RESEARCH_NODE_NOT_AVAILABLE' USING ERRCODE='55000';
  END IF;

  IF p_node_index>1 AND NOT EXISTS(
    SELECT 1 FROM private.crew_research_node_progress prev
    WHERE prev.crew_member_id=v_member.id AND prev.rank=p_rank
      AND prev.node_index=p_node_index-1 AND prev.status='unlocked'
  ) THEN
    RAISE EXCEPTION 'PREVIOUS_RESEARCH_NODE_REQUIRED' USING ERRCODE='55000';
  END IF;

  IF v_progress.tasks_completed<v_node.tasks_required THEN
    RAISE EXCEPTION 'RESEARCH_TASKS_INCOMPLETE' USING ERRCODE='55000';
  END IF;

  FOR v_requirement IN SELECT value FROM jsonb_array_elements(v_node.goods_requirements)
  LOOP
    v_good_code:=v_requirement->>'good_code';
    v_quantity:=greatest(0,COALESCE((v_requirement->>'quantity')::integer,0));
    IF v_good_code IS NULL OR v_quantity<=0 THEN
      RAISE EXCEPTION 'INVALID_RESEARCH_GOODS_CONFIGURATION' USING ERRCODE='22023';
    END IF;

    SELECT i.quantity INTO v_available FROM public.ship_inventory i
    WHERE i.ship_id=v_ship_id AND i.good_code=v_good_code FOR UPDATE;
    IF COALESCE(v_available,0)<v_quantity THEN
      RAISE EXCEPTION 'INSUFFICIENT_RESEARCH_GOODS:%',v_good_code USING ERRCODE='22023';
    END IF;

    UPDATE public.ship_inventory i SET quantity=i.quantity-v_quantity,updated_at=clock_timestamp()
    WHERE i.ship_id=v_ship_id AND i.good_code=v_good_code;
    DELETE FROM public.ship_inventory i
    WHERE i.ship_id=v_ship_id AND i.good_code=v_good_code AND i.quantity<=0;
  END LOOP;

  UPDATE private.crew_research_node_progress np
  SET status='learning',learning_started_at=clock_timestamp(),
      learning_finishes_at=clock_timestamp()+make_interval(secs=>v_node.learning_seconds),
      updated_at=clock_timestamp()
  WHERE np.crew_member_id=v_member.id AND np.rank=p_rank AND np.node_index=p_node_index;

  RETURN jsonb_build_object('crew_member_id',v_member.id,'rank',p_rank,
    'node_index',p_node_index,'learning_seconds',v_node.learning_seconds);
END;
$function$;

CREATE OR REPLACE FUNCTION private.promote_crew_member(p_crew_member_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_uid uuid:=auth.uid();
  v_member public.crew_members%ROWTYPE;
  v_ship_id uuid;
  v_node_count integer;
  v_unlocked_count integer;
  v_salary_hour bigint;
  v_salary_hours numeric;
  v_cost bigint;
  v_new_balance bigint;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE='28000';
  END IF;

  SELECT s.id INTO v_ship_id FROM public.ships s
  WHERE s.player_id=v_uid ORDER BY s.created_at DESC LIMIT 1;

  SELECT m.* INTO v_member
  FROM public.crew_members m
  WHERE m.id=p_crew_member_id AND m.owner_player_id=v_uid
    AND m.status='onboard' AND m.assigned_ship_id=v_ship_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROMOTION_SPECIALIST_NOT_ONBOARD' USING ERRCODE='55000';
  END IF;

  IF v_member.level>=6 THEN
    RAISE EXCEPTION 'MAXIMUM_CREW_LEVEL_REACHED' USING ERRCODE='55000';
  END IF;

  PERFORM private.refresh_crew_research_progress(v_member.id);

  SELECT count(*),count(*) FILTER(WHERE np.status='unlocked')
  INTO v_node_count,v_unlocked_count
  FROM private.crew_research_node_catalog nc
  LEFT JOIN private.crew_research_node_progress np
    ON np.crew_member_id=v_member.id AND np.rank=nc.rank AND np.node_index=nc.node_index
  WHERE nc.class_code=v_member.class_code AND nc.rank=v_member.level;

  IF v_node_count=0 OR v_unlocked_count<>v_node_count THEN
    RAISE EXCEPTION 'CURRENT_RANK_NODES_INCOMPLETE' USING ERRCODE='55000';
  END IF;

  SELECT COALESCE(st.promotion_salary_hours,1.0) INTO v_salary_hours
  FROM private.crew_research_settings st WHERE st.singleton=true;
  v_salary_hour:=private.crew_salary_per_hour(v_member.level);
  v_cost:=greatest(1,round(v_salary_hour*v_salary_hours)::bigint);

  IF v_member.personal_credits<v_cost THEN
    RAISE EXCEPTION 'INSUFFICIENT_PERSONAL_CREDITS:%',v_cost USING ERRCODE='22023';
  END IF;

  UPDATE public.crew_members SET level=v_member.level+1,personal_credits=personal_credits-v_cost
  WHERE id=v_member.id RETURNING personal_credits INTO v_new_balance;

  UPDATE private.crew_research_rank_progress
  SET status='qualifying',qualifying_tasks_completed=0,updated_at=clock_timestamp()
  WHERE crew_member_id=v_member.id AND rank=v_member.level+1 AND status='locked';

  RETURN jsonb_build_object('crew_member_id',v_member.id,'previous_level',v_member.level,
    'new_level',v_member.level+1,'promotion_cost_credits',v_cost,'personal_credits',v_new_balance);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_crew_research()
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $function$
  SELECT private.get_crew_research();
$function$;

CREATE OR REPLACE FUNCTION public.start_crew_research_node(p_crew_member_id uuid,p_rank smallint,p_node_index smallint)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $function$
  SELECT private.start_crew_research_node(p_crew_member_id,p_rank,p_node_index);
$function$;

CREATE OR REPLACE FUNCTION public.promote_crew_member(p_crew_member_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=''
AS $function$
  SELECT private.promote_crew_member(p_crew_member_id);
$function$;

REVOKE ALL ON FUNCTION private.seed_crew_research_member() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.refresh_crew_research_progress(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_crew_profession_synergy(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.record_crew_fabrication(uuid,uuid,uuid,text,integer) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.get_crew_research() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.start_crew_research_node(uuid,smallint,smallint) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.promote_crew_member(uuid) FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.get_crew_research() FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.start_crew_research_node(uuid,smallint,smallint) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.promote_crew_member(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_crew_research() TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_crew_research_node(uuid,smallint,smallint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.promote_crew_member(uuid) TO authenticated;

NOTIFY pgrst,'reload schema';
