
-- Replace raw item counts with recipe-specific work units.
ALTER TABLE private.crew_research_node_catalog
  RENAME COLUMN tasks_required TO work_units_required;
ALTER TABLE private.crew_research_node_progress
  RENAME COLUMN tasks_completed TO work_units_completed;
ALTER TABLE private.crew_research_rank_progress
  RENAME COLUMN qualifying_tasks_completed TO qualifying_work_units_completed;

CREATE TABLE IF NOT EXISTS private.crew_research_node_task_requirements (
  class_code text NOT NULL,
  rank smallint NOT NULL,
  node_index smallint NOT NULL,
  good_code text NOT NULL,
  work_units_per_item integer NOT NULL CHECK (work_units_per_item > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(class_code,rank,node_index,good_code),
  FOREIGN KEY(class_code,rank,node_index)
    REFERENCES private.crew_research_node_catalog(class_code,rank,node_index)
    ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS private.crew_research_profession_rank_requirements (
  class_code text NOT NULL CHECK (
    class_code = ANY(ARRAY['agriculture','engineering','science','warfare','defense'])
  ),
  rank smallint NOT NULL REFERENCES private.crew_research_rank_catalog(rank),
  work_units_required integer NOT NULL CHECK (work_units_required > 0),
  is_configured boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(class_code,rank),
  CHECK(rank BETWEEN 2 AND 6)
);

CREATE TABLE IF NOT EXISTS private.crew_research_rank_task_requirements (
  class_code text NOT NULL,
  rank smallint NOT NULL,
  good_code text NOT NULL,
  work_units_per_item integer NOT NULL CHECK (work_units_per_item > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(class_code,rank,good_code),
  FOREIGN KEY(class_code,rank)
    REFERENCES private.crew_research_profession_rank_requirements(class_code,rank)
    ON DELETE CASCADE
);

ALTER TABLE private.crew_research_node_catalog
  ADD COLUMN IF NOT EXISTS work_requirements_configured boolean NOT NULL DEFAULT false;
ALTER TABLE private.crew_research_rank_progress
  ADD COLUMN IF NOT EXISTS qualification_work_units_required integer;

-- Mark task requirements as configured only when explicit output weights exist.
UPDATE private.crew_research_node_catalog nc
SET work_requirements_configured = EXISTS (
  SELECT 1 FROM private.crew_research_node_task_requirements tr
  WHERE tr.class_code=nc.class_code AND tr.rank=nc.rank AND tr.node_index=nc.node_index
);

ALTER TABLE private.crew_research_node_task_requirements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.crew_research_profession_rank_requirements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.crew_research_rank_task_requirements ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON private.crew_research_node_task_requirements FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.crew_research_profession_rank_requirements FROM PUBLIC,anon,authenticated;
REVOKE ALL ON private.crew_research_rank_task_requirements FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.refresh_crew_research_progress(p_crew_member_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_class_code text;
BEGIN
  SELECT class_code INTO v_class_code
  FROM public.crew_members WHERE id=p_crew_member_id;

  UPDATE private.crew_research_node_progress p
  SET status='unlocked',
      unlocked_at=p.learning_finishes_at,
      learning_started_at=NULL,
      learning_finishes_at=NULL,
      updated_at=clock_timestamp()
  WHERE p.crew_member_id=p_crew_member_id
    AND p.status='learning'
    AND p.learning_finishes_at<=clock_timestamp();

  UPDATE private.crew_research_rank_progress rp
  SET status='mastered',
      mastered_at=clock_timestamp(),
      updated_at=clock_timestamp()
  WHERE rp.crew_member_id=p_crew_member_id
    AND rp.status='active'
    AND NOT EXISTS (
      SELECT 1
      FROM private.crew_research_node_catalog nc
      LEFT JOIN private.crew_research_node_progress np
        ON np.crew_member_id=rp.crew_member_id
       AND np.rank=nc.rank AND np.node_index=nc.node_index
      WHERE nc.rank=rp.rank
        AND nc.class_code=v_class_code
        AND COALESCE(np.status,'locked')<>'unlocked'
    );

  UPDATE private.crew_research_node_progress np
  SET status='available',updated_at=clock_timestamp()
  FROM private.crew_research_node_catalog nc,
       private.crew_research_rank_progress rp
  WHERE np.crew_member_id=p_crew_member_id
    AND nc.class_code=np.class_code
    AND nc.rank=np.rank
    AND nc.node_index=np.node_index
    AND rp.crew_member_id=np.crew_member_id
    AND rp.rank=np.rank
    AND rp.status='active'
    AND nc.content_configured
    AND nc.goods_requirements_configured
    AND nc.work_requirements_configured
    AND np.status='locked'
    AND (
      np.node_index=1
      OR EXISTS (
        SELECT 1 FROM private.crew_research_node_progress prev
        WHERE prev.crew_member_id=np.crew_member_id
          AND prev.rank=np.rank
          AND prev.node_index=np.node_index-1
          AND prev.status='unlocked'
      )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.record_crew_fabrication(
  p_production_event_id uuid,
  p_crew_member_id uuid,
  p_ship_id uuid,
  p_good_code text,
  p_quantity integer
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_member public.crew_members%ROWTYPE;
  v_inserted bigint;
  v_node_work_units integer:=0;
  v_rank_work_units integer:=0;
  v_experience_awarded bigint:=0;
BEGIN
  IF p_production_event_id IS NULL OR p_crew_member_id IS NULL OR p_ship_id IS NULL
     OR btrim(COALESCE(p_good_code,''))='' OR p_quantity IS NULL OR p_quantity<=0 THEN
    RAISE EXCEPTION 'INVALID_CREW_FABRICATION_EVENT' USING ERRCODE='22023';
  END IF;

  SELECT m.* INTO v_member
  FROM public.crew_members m
  JOIN public.ships s ON s.id=p_ship_id AND s.player_id=m.owner_player_id
  WHERE m.id=p_crew_member_id
    AND m.assigned_ship_id=p_ship_id
    AND m.status='onboard'
  FOR UPDATE OF m;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'CREW_FABRICATION_SPECIALIST_NOT_ONBOARD' USING ERRCODE='55000';
  END IF;

  INSERT INTO private.crew_research_fabrication_ledger(
    production_event_id,crew_member_id,owner_player_id,ship_id,
    class_code,good_code,quantity,experience_points_awarded
  )
  VALUES (
    p_production_event_id,v_member.id,v_member.owner_player_id,p_ship_id,
    v_member.class_code,p_good_code,p_quantity,0
  )
  ON CONFLICT(production_event_id,crew_member_id,good_code) DO NOTHING;

  GET DIAGNOSTICS v_inserted=ROW_COUNT;
  IF v_inserted=0 THEN
    RETURN jsonb_build_object('recorded',false,'reason','DUPLICATE_EVENT');
  END IF;

  -- A completed product only contributes to nodes that explicitly list it.
  UPDATE private.crew_research_node_progress np
  SET work_units_completed=least(
        nc.work_units_required,
        np.work_units_completed + (tr.work_units_per_item*p_quantity)
      ),
      updated_at=clock_timestamp()
  FROM private.crew_research_node_catalog nc,
       private.crew_research_node_task_requirements tr
  WHERE np.crew_member_id=v_member.id
    AND np.class_code=v_member.class_code
    AND np.rank=nc.rank AND np.node_index=nc.node_index
    AND nc.class_code=v_member.class_code
    AND tr.class_code=nc.class_code AND tr.rank=nc.rank AND tr.node_index=nc.node_index
    AND tr.good_code=p_good_code
    AND np.status='available'
    AND nc.content_configured
    AND nc.goods_requirements_configured
    AND np.work_units_completed<nc.work_units_required;
  GET DIAGNOSTICS v_node_work_units=ROW_COUNT;

  -- Range accreditation has a separate, profession-specific list of products.
  UPDATE private.crew_research_rank_progress rp
  SET qualifying_work_units_completed=least(
        rr.work_units_required,
        rp.qualifying_work_units_completed+(tr.work_units_per_item*p_quantity)
      ),
      qualification_work_units_required=rr.work_units_required,
      updated_at=clock_timestamp()
  FROM private.crew_research_profession_rank_requirements rr,
       private.crew_research_rank_task_requirements tr
  WHERE rp.crew_member_id=v_member.id
    AND rp.rank=rr.rank
    AND rr.class_code=v_member.class_code
    AND tr.class_code=rr.class_code AND tr.rank=rr.rank
    AND tr.good_code=p_good_code
    AND rr.is_configured
    AND rp.status='qualifying'
    AND rp.rank<=v_member.level
    AND rp.qualifying_work_units_completed<rr.work_units_required;

  UPDATE private.crew_research_rank_progress rp
  SET status='active',
      activated_at=clock_timestamp(),
      qualification_work_units_required=rr.work_units_required,
      updated_at=clock_timestamp()
  FROM private.crew_research_profession_rank_requirements rr
  WHERE rp.crew_member_id=v_member.id
    AND rp.rank=rr.rank
    AND rr.class_code=v_member.class_code
    AND rr.is_configured
    AND rp.status='qualifying'
    AND rp.qualifying_work_units_completed>=rr.work_units_required
    AND NOT EXISTS (
      SELECT 1 FROM private.crew_research_rank_progress prev
      WHERE prev.crew_member_id=rp.crew_member_id
        AND prev.rank=rp.rank-1
        AND prev.status NOT IN ('active','mastered')
    );

  SELECT COALESCE(
    (SELECT tr.work_units_per_item*p_quantity
     FROM private.crew_research_node_task_requirements tr
     JOIN private.crew_research_node_progress np
       ON np.crew_member_id=v_member.id
      AND np.class_code=tr.class_code
      AND np.rank=tr.rank
      AND np.node_index=tr.node_index
     WHERE tr.class_code=v_member.class_code
       AND tr.good_code=p_good_code
     ORDER BY tr.rank DESC,tr.node_index DESC LIMIT 1),0
  )
  INTO v_experience_awarded;

  UPDATE public.crew_members
  SET experience_points=experience_points+v_experience_awarded
  WHERE id=v_member.id;

  UPDATE private.crew_research_fabrication_ledger
  SET experience_points_awarded=v_experience_awarded
  WHERE production_event_id=p_production_event_id
    AND crew_member_id=v_member.id
    AND good_code=p_good_code;

  RETURN jsonb_build_object(
    'recorded',true,
    'node_work_units_rows_updated',v_node_work_units,
    'experience_points_awarded',v_experience_awarded
  );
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
      'id',m.id,
      'class_code',m.class_code,
      'professional_title',m.professional_title,
      'personal_name',m.personal_name,
      'level',m.level,
      'experience_points',m.experience_points,
      'status',m.status,
      'personal_credits',m.personal_credits,
      'promotion_cost_credits',CASE WHEN m.level<6
        THEN greatest(1,round(private.crew_salary_per_hour(m.level)*st.promotion_salary_hours)::bigint)
        ELSE NULL END,
      'is_active',m.status='onboard' AND m.assigned_ship_id=v_ship_id,
      'ranks',(
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
          'rank',rp.rank,
          'node_count',rc.node_count,
          'status',rp.status,
          'qualifying_work_units_completed',rp.qualifying_work_units_completed,
          'qualification_work_units_required',rr.work_units_required,
          'qualification_configured',COALESCE(rr.is_configured,false)
        ) ORDER BY rp.rank),'[]'::jsonb)
        FROM private.crew_research_rank_progress rp
        JOIN private.crew_research_rank_catalog rc ON rc.rank=rp.rank
        LEFT JOIN private.crew_research_profession_rank_requirements rr
          ON rr.class_code=m.class_code AND rr.rank=rp.rank
        WHERE rp.crew_member_id=m.id
      ),
      'nodes',(
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
          'rank',nc.rank,
          'node_index',nc.node_index,
          'node_code',nc.node_code,
          'display_name',nc.display_name,
          'summary',nc.summary,
          'status',np.status,
          'learning_seconds',nc.learning_seconds,
          'work_units_required',nc.work_units_required,
          'work_units_completed',np.work_units_completed,
          'learning_started_at',np.learning_started_at,
          'learning_finishes_at',np.learning_finishes_at,
          'unlocked_at',np.unlocked_at,
          'content_configured',nc.content_configured,
          'task_requirements_configured',nc.work_requirements_configured,
          'goods_requirements_configured',nc.goods_requirements_configured,
          'work_products',(
            SELECT COALESCE(jsonb_agg(jsonb_build_object(
              'good_code',tr.good_code,
              'work_units_per_item',tr.work_units_per_item
            ) ORDER BY tr.good_code),'[]'::jsonb)
            FROM private.crew_research_node_task_requirements tr
            WHERE tr.class_code=nc.class_code
              AND tr.rank=nc.rank AND tr.node_index=nc.node_index
          ),
          'goods_requirements',nc.goods_requirements,
          'reward_definition',nc.reward_definition
        ) ORDER BY nc.rank,nc.node_index),'[]'::jsonb)
        FROM private.crew_research_node_catalog nc
        JOIN private.crew_research_node_progress np
          ON np.crew_member_id=m.id
         AND np.class_code=nc.class_code
         AND np.rank=nc.rank
         AND np.node_index=nc.node_index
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

  IF NOT v_node.content_configured
     OR NOT v_node.work_requirements_configured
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

  IF v_progress.work_units_completed<v_node.work_units_required THEN
    RAISE EXCEPTION 'RESEARCH_WORK_INCOMPLETE' USING ERRCODE='55000';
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

    UPDATE public.ship_inventory i
    SET quantity=i.quantity-v_quantity,updated_at=clock_timestamp()
    WHERE i.ship_id=v_ship_id AND i.good_code=v_good_code;
    DELETE FROM public.ship_inventory i
    WHERE i.ship_id=v_ship_id AND i.good_code=v_good_code AND i.quantity<=0;
  END LOOP;

  UPDATE private.crew_research_node_progress np
  SET status='learning',
      learning_started_at=clock_timestamp(),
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

  UPDATE public.crew_members
  SET level=v_member.level+1,personal_credits=personal_credits-v_cost
  WHERE id=v_member.id RETURNING personal_credits INTO v_new_balance;

  UPDATE private.crew_research_rank_progress
  SET status='qualifying',
      qualifying_work_units_completed=0,
      qualification_work_units_required=NULL,
      updated_at=clock_timestamp()
  WHERE crew_member_id=v_member.id
    AND rank=v_member.level+1
    AND status='locked';

  RETURN jsonb_build_object(
    'crew_member_id',v_member.id,
    'previous_level',v_member.level,
    'new_level',v_member.level+1,
    'promotion_cost_credits',v_cost,
    'personal_credits',v_new_balance
  );
END;
$function$;

NOTIFY pgrst,'reload schema';
