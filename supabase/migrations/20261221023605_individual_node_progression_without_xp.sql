-- Range progression opens after the crew member reaches the range level and masters every node in the preceding range.

-- Fabrication grants work only to each participant's own available nodes that explicitly require the produced good.

-- XP columns remain as inert legacy fields; XP is no longer awarded or exposed by crew APIs.

CREATE OR REPLACE FUNCTION private.get_crew_research()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_ship_id uuid;
  v_member_id uuid;
  v_crew jsonb;
  v_synergy jsonb;
  v_settings jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.id INTO v_ship_id
  FROM public.ships s
  WHERE s.player_id = v_uid
  ORDER BY s.created_at DESC
  LIMIT 1;

  IF v_ship_id IS NULL THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  FOR v_member_id IN
    SELECT m.id FROM public.crew_members m WHERE m.owner_player_id = v_uid
  LOOP
    PERFORM private.refresh_crew_research_progress(v_member_id);
  END LOOP;

  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', m.id,
      'class_code', m.class_code,
      'professional_title', m.professional_title,
      'personal_name', m.personal_name,
      'level', m.level,
      'status', m.status,
      'personal_credits', m.personal_credits,
      'promotion_cost_credits', CASE WHEN m.level < 6
        THEN greatest(1, round(private.crew_salary_per_hour(m.level) * st.promotion_salary_hours)::bigint)
        ELSE NULL END,
      'is_active', m.status = 'onboard' AND m.assigned_ship_id = v_ship_id,
      'knowledge', (
        SELECT COALESCE(jsonb_agg(
          jsonb_build_object(
            'knowledge_type', k.knowledge_type,
            'knowledge_code', k.knowledge_code,
            'knowledge_definition', k.knowledge_definition,
            'source_rank', k.source_rank,
            'source_node_index', k.source_node_index,
            'learned_at', k.learned_at
          )
          ORDER BY k.knowledge_type, k.knowledge_code, k.source_rank, k.source_node_index
        ), '[]'::jsonb)
        FROM private.crew_member_knowledge k
        WHERE k.crew_member_id = m.id
      ),
      'ranks', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
          'rank', rp.rank,
          'node_count', rc.node_count,
          'status', rp.status
        ) ORDER BY rp.rank), '[]'::jsonb)
        FROM private.crew_research_rank_progress rp
        JOIN private.crew_research_rank_catalog rc ON rc.rank = rp.rank
        WHERE rp.crew_member_id = m.id
      ),
      'nodes', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
          'rank', nc.rank,
          'node_index', nc.node_index,
          'node_code', nc.node_code,
          'display_name', nc.display_name,
          'summary', nc.summary,
          'status', np.status,
          'learning_seconds', nc.learning_seconds,
          'work_units_required', nc.work_units_required,
          'work_units_completed', np.work_units_completed,
          'learning_started_at', np.learning_started_at,
          'learning_finishes_at', np.learning_finishes_at,
          'unlocked_at', np.unlocked_at,
          'content_configured', nc.content_configured,
          'task_requirements_configured', nc.work_requirements_configured,
          'goods_requirements_configured', nc.goods_requirements_configured,
          'work_products', (
            SELECT COALESCE(jsonb_agg(jsonb_build_object(
              'good_code', tr.good_code,
              'work_units_per_item', tr.work_units_per_item
            ) ORDER BY tr.good_code), '[]'::jsonb)
            FROM private.crew_research_node_task_requirements tr
            WHERE tr.class_code = nc.class_code
              AND tr.rank = nc.rank AND tr.node_index = nc.node_index
          ),
          'goods_requirements', nc.goods_requirements,
          'reward_definition', nc.reward_definition
        ) ORDER BY nc.rank, nc.node_index), '[]'::jsonb)
        FROM private.crew_research_node_catalog nc
        JOIN private.crew_research_node_progress np
          ON np.crew_member_id = m.id
         AND np.class_code = nc.class_code
         AND np.rank = nc.rank
         AND np.node_index = nc.node_index
        WHERE nc.class_code = m.class_code
      )
    ) ORDER BY m.hired_at, m.personal_name
  ), '[]'::jsonb)
  INTO v_crew
  FROM public.crew_members m
  CROSS JOIN private.crew_research_settings st
  WHERE m.owner_player_id = v_uid AND st.singleton = true;

  SELECT private.get_crew_profession_synergy(v_ship_id) INTO v_synergy;
  SELECT to_jsonb(st) INTO v_settings
  FROM private.crew_research_settings st
  WHERE st.singleton = true;

  RETURN jsonb_build_object(
    'server_now', clock_timestamp(),
    'crew_members', COALESCE(v_crew, '[]'::jsonb),
    'profession_synergy', COALESCE(v_synergy, '[]'::jsonb),
    'settings', COALESCE(v_settings, '{}'::jsonb)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_recruitment_agency()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_player_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_port_planet_name text;
  v_at_port boolean := false;
  v_capacity integer := 0;
  v_onboard_count smallint := 1;
  v_slots jsonb := '[]'::jsonb;
  v_members jsonb := '[]'::jsonb;
  v_owned_count integer := 0;
BEGIN
  IF v_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_player_id
  ORDER BY s.created_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT sys.*
  INTO v_system
  FROM public.systems AS sys
  WHERE sys.x = v_ship.x AND sys.y = v_ship.y AND sys.z = v_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_SYSTEM_NOT_FOUND';
  END IF;

  SELECT p.name
  INTO v_port_planet_name
  FROM public.planets AS p
  WHERE p.system_x = v_system.x
    AND p.system_y = v_system.y
    AND p.system_z = v_system.z
    AND p.planet_number = v_system.jump_port_planet;

  v_at_port := v_ship.planet_number = v_system.jump_port_planet
    AND v_ship.space_x IS NULL
    AND v_ship.space_y IS NULL
    AND v_ship.local_zone_side IS NULL
    AND v_ship.local_zone_coordinate IS NULL
    AND v_ship.local_zone_trip_id IS NULL
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_planetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_interplanetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.interstellar_carrier_reservations AS r
      WHERE r.ship_id = v_ship.id
        AND r.status IN ('reserved', 'boarded', 'in_transit')
    );

  IF v_at_port THEN
    PERFORM private.refresh_due_recruitment_slots(v_ship.x, v_ship.y, v_ship.z);

    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'class_code', a.class_code,
          'candidate_id', a.candidate_id,
          'professional_title', a.professional_title,
          'personal_name', a.personal_name,
          'level', a.level,
          'hiring_cost_credits', a.hiring_cost_credits,
          'restock_at', a.restock_at
        )
        ORDER BY CASE a.class_code
          WHEN 'agriculture' THEN 1
          WHEN 'engineering' THEN 2
          WHEN 'science' THEN 3
          WHEN 'warfare' THEN 4
          WHEN 'defense' THEN 5
          ELSE 6
        END
      ),
      '[]'::jsonb
    )
    INTO v_slots
    FROM public.recruitment_agency_slots AS a
    WHERE a.system_x = v_ship.x
      AND a.system_y = v_ship.y
      AND a.system_z = v_ship.z;
  END IF;

  SELECT COALESCE(sum(c.crew_capacity), 0)::integer
  INTO v_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  v_onboard_count := private.get_active_ship_crew_count(v_ship.id);

  SELECT
    count(*)::integer,
    COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'id', member.id,
          'class_code', member.class_code,
          'professional_title', member.professional_title,
          'personal_name', member.personal_name,
          'level', member.level,
          'status', member.status,
          'assigned_ship_id', member.assigned_ship_id,
          'hiring_cost_credits', member.hiring_cost_credits,
          'hired_at', member.hired_at
        )
        ORDER BY member.hired_at DESC
      ),
      '[]'::jsonb
    )
  INTO v_owned_count, v_members
  FROM public.crew_members AS member
  WHERE member.owner_player_id = v_player_id;

  RETURN jsonb_build_object(
    'system', jsonb_build_object(
      'x', v_system.x,
      'y', v_system.y,
      'z', v_system.z,
      'name', v_system.name,
      'jump_port_planet', v_system.jump_port_planet,
      'port_planet_name', v_port_planet_name
    ),
    'is_at_port', v_at_port,
    'credits', v_ship.credits,
    'berth_capacity', v_capacity,
    'onboard_count', v_onboard_count,
    'owned_count', v_owned_count,
    'slots', v_slots,
    'crew_members', v_members,
    'server_now', clock_timestamp()
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.hire_recruitment_candidate(p_candidate_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_player_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_slot public.recruitment_agency_slots%ROWTYPE;
  v_member public.crew_members%ROWTYPE;
  v_port_planet_name text;
  v_at_port boolean := false;
  v_capacity integer := 0;
  v_onboard_count smallint := 1;
  v_new_status text;
  v_restock_interval interval;
  v_hired_at timestamptz := clock_timestamp();
  v_new_credits bigint;
BEGIN
  IF v_player_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_player_id
  ORDER BY s.created_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT sys.*
  INTO v_system
  FROM public.systems AS sys
  WHERE sys.x = v_ship.x AND sys.y = v_ship.y AND sys.z = v_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_SYSTEM_NOT_FOUND';
  END IF;

  v_at_port := v_ship.planet_number = v_system.jump_port_planet
    AND v_ship.space_x IS NULL
    AND v_ship.space_y IS NULL
    AND v_ship.local_zone_side IS NULL
    AND v_ship.local_zone_coordinate IS NULL
    AND v_ship.local_zone_trip_id IS NULL
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_planetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.ship_interplanetary_travels AS t
      WHERE t.ship_id = v_ship.id AND t.completed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.interstellar_carrier_reservations AS r
      WHERE r.ship_id = v_ship.id
        AND r.status IN ('reserved', 'boarded', 'in_transit')
    );

  IF NOT v_at_port THEN
    RAISE EXCEPTION 'RECRUITMENT_ONLY_AT_JUMP_PORT' USING ERRCODE = '22023';
  END IF;

  SELECT a.*
  INTO v_slot
  FROM public.recruitment_agency_slots AS a
  WHERE a.system_x = v_ship.x
    AND a.system_y = v_ship.y
    AND a.system_z = v_ship.z
    AND a.candidate_id = p_candidate_id
    AND a.restock_at IS NULL
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_CANDIDATE_UNAVAILABLE' USING ERRCODE = 'P0002';
  END IF;

  IF v_ship.credits < v_slot.hiring_cost_credits THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(sum(c.crew_capacity), 0)::integer
  INTO v_capacity
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id;

  v_onboard_count := private.get_active_ship_crew_count(v_ship.id);
  v_new_status := CASE WHEN v_onboard_count < v_capacity THEN 'onboard' ELSE 'reserve' END;

  UPDATE public.ships AS s
  SET credits = s.credits - v_slot.hiring_cost_credits
  WHERE s.id = v_ship.id
    AND s.credits >= v_slot.hiring_cost_credits
  RETURNING s.credits INTO v_new_credits;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.crew_members (
    owner_player_id,
    assigned_ship_id,
    class_code,
    professional_title,
    personal_name,
    level,
    experience_points,
    hiring_cost_credits,
    status,
    hired_system_x,
    hired_system_y,
    hired_system_z,
    hired_at
  )
  VALUES (
    v_player_id,
    CASE WHEN v_new_status = 'onboard' THEN v_ship.id ELSE NULL END,
    v_slot.class_code,
    v_slot.professional_title,
    v_slot.personal_name,
    v_slot.level,
    0,
    v_slot.hiring_cost_credits,
    v_new_status,
    v_ship.x,
    v_ship.y,
    v_ship.z,
    v_hired_at
  )
  RETURNING * INTO v_member;

  SELECT c.restock_interval
  INTO v_restock_interval
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton = true;

  UPDATE public.recruitment_agency_slots AS a
  SET candidate_id = NULL,
      professional_title = NULL,
      personal_name = NULL,
      level = NULL,
      hiring_cost_credits = NULL,
      restock_at = v_hired_at + v_restock_interval,
      updated_at = v_hired_at
  WHERE a.system_x = v_ship.x
    AND a.system_y = v_ship.y
    AND a.system_z = v_ship.z
    AND a.class_code = v_slot.class_code
    AND a.candidate_id = p_candidate_id;

  RETURN jsonb_build_object(
    'crew_member', jsonb_build_object(
      'id', v_member.id,
      'class_code', v_member.class_code,
      'professional_title', v_member.professional_title,
      'personal_name', v_member.personal_name,
      'level', v_member.level,
      'status', v_member.status,
      'assigned_ship_id', v_member.assigned_ship_id,
      'hiring_cost_credits', v_member.hiring_cost_credits,
      'hired_at', v_member.hired_at
    ),
    'credits', v_new_credits,
    'restock_at', v_hired_at + v_restock_interval,
    'berth_capacity', v_capacity,
    'onboard_count', v_onboard_count + CASE WHEN v_new_status = 'onboard' THEN 1 ELSE 0 END
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.promote_crew_member(p_crew_member_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
 SELECT m.* INTO v_member FROM public.crew_members m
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
   ON np.crew_member_id=v_member.id AND np.class_code=nc.class_code
  AND np.rank=nc.rank AND np.node_index=nc.node_index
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

 UPDATE public.crew_members SET level=v_member.level+1,
   personal_credits=personal_credits-v_cost
 WHERE id=v_member.id RETURNING personal_credits INTO v_new_balance;

 PERFORM private.refresh_crew_research_progress(v_member.id);
 RETURN jsonb_build_object(
   'crew_member_id',v_member.id,
   'previous_level',v_member.level,
   'new_level',v_member.level+1,
   'promotion_cost_credits',v_cost,
   'personal_credits',v_new_balance
 );
END;
$function$;

CREATE OR REPLACE FUNCTION private.record_crew_fabrication(p_production_event_id uuid, p_crew_member_id uuid, p_ship_id uuid, p_good_code text, p_quantity integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_member public.crew_members%ROWTYPE;
 v_inserted bigint;
 v_node_work_units integer:=0;
BEGIN
 IF p_production_event_id IS NULL OR p_crew_member_id IS NULL OR p_ship_id IS NULL
    OR btrim(COALESCE(p_good_code,''))='' OR p_quantity IS NULL OR p_quantity<=0 THEN
   RAISE EXCEPTION 'INVALID_CREW_FABRICATION_EVENT' USING ERRCODE='22023';
 END IF;
 SELECT m.* INTO v_member
 FROM public.crew_members m
 JOIN public.ships s ON s.id=p_ship_id AND s.player_id=m.owner_player_id
 WHERE m.id=p_crew_member_id AND m.assigned_ship_id=p_ship_id AND m.status='onboard'
 FOR UPDATE OF m;
 IF NOT FOUND THEN
   RAISE EXCEPTION 'CREW_FABRICATION_SPECIALIST_NOT_ONBOARD' USING ERRCODE='55000';
 END IF;

 INSERT INTO private.crew_research_fabrication_ledger(
   production_event_id,crew_member_id,owner_player_id,ship_id,class_code,good_code,quantity
 )
 VALUES(p_production_event_id,v_member.id,v_member.owner_player_id,p_ship_id,
        v_member.class_code,p_good_code,p_quantity)
 ON CONFLICT(production_event_id,crew_member_id,good_code) DO NOTHING;
 GET DIAGNOSTICS v_inserted=ROW_COUNT;
 IF v_inserted=0 THEN
   RETURN jsonb_build_object('recorded',false,'reason','DUPLICATE_EVENT');
 END IF;

 -- Only this member's available nodes that explicitly require the completed product receive work credit.
 UPDATE private.crew_research_node_progress np
 SET work_units_completed=least(nc.work_units_required,
        np.work_units_completed+(tr.work_units_per_item*p_quantity)),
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
   AND nc.content_configured AND nc.work_requirements_configured AND nc.goods_requirements_configured
   AND np.work_units_completed<nc.work_units_required;
 GET DIAGNOSTICS v_node_work_units=ROW_COUNT;

 PERFORM private.refresh_crew_research_progress(v_member.id);
 RETURN jsonb_build_object('recorded',true,'node_work_units_rows_updated',v_node_work_units);
END;
$function$;

CREATE OR REPLACE FUNCTION private.refresh_crew_research_progress(p_crew_member_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_class_code text;
  v_level smallint;
BEGIN
  SELECT m.class_code,m.level INTO v_class_code,v_level
  FROM public.crew_members m WHERE m.id=p_crew_member_id;
  IF NOT FOUND THEN RETURN; END IF;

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
        AND nc.class_code=v_class_code
        AND COALESCE(np.status,'locked')<>'unlocked'
    );

  -- Range activation depends only on the member's level and mastery of the preceding range.
  UPDATE private.crew_research_rank_progress rp
  SET status='active',
      activated_at=COALESCE(rp.activated_at,clock_timestamp()),
      updated_at=clock_timestamp()
  WHERE rp.crew_member_id=p_crew_member_id
    AND rp.rank>1
    AND rp.rank<=v_level
    AND rp.status IN ('locked','qualifying')
    AND EXISTS (
      SELECT 1 FROM private.crew_research_rank_progress previous
      WHERE previous.crew_member_id=rp.crew_member_id
        AND previous.rank=rp.rank-1
        AND previous.status='mastered'
    );

  UPDATE private.crew_research_node_progress np
  SET status='available',updated_at=clock_timestamp()
  FROM private.crew_research_node_catalog nc,
       private.crew_research_rank_progress rp
  WHERE np.crew_member_id=p_crew_member_id
    AND nc.class_code=np.class_code AND nc.rank=np.rank AND nc.node_index=np.node_index
    AND rp.crew_member_id=np.crew_member_id AND rp.rank=np.rank AND rp.status='active'
    AND nc.content_configured AND nc.goods_requirements_configured AND nc.work_requirements_configured
    AND np.status='locked'
    AND (
      np.node_index=1
      OR EXISTS (
        SELECT 1 FROM private.crew_research_node_progress prev
        WHERE prev.crew_member_id=np.crew_member_id AND prev.rank=np.rank
          AND prev.node_index=np.node_index-1 AND prev.status='unlocked'
      )
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.seed_crew_research_member()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  INSERT INTO private.crew_research_rank_progress(crew_member_id,rank,status,activated_at)
  SELECT NEW.id,r.rank,
    CASE WHEN r.rank=1 THEN 'active' ELSE 'locked' END,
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

UPDATE private.crew_research_rank_progress
  SET status='locked',activated_at=NULL,updated_at=clock_timestamp()
  WHERE status='qualifying';

UPDATE public.crew_members SET experience_points=0 WHERE experience_points<>0;

UPDATE private.crew_research_fabrication_ledger
  SET experience_points_awarded=0 WHERE experience_points_awarded<>0;

DO $block$ DECLARE v_member_id uuid; BEGIN
    FOR v_member_id IN SELECT id FROM public.crew_members LOOP
      PERFORM private.refresh_crew_research_progress(v_member_id);
    END LOOP;
  END; $block$;

COMMENT ON COLUMN public.crew_members.experience_points IS 'Deprecated legacy field. Crew progression uses individual research nodes and credits, not XP.';

COMMENT ON COLUMN private.crew_research_fabrication_ledger.experience_points_awarded IS 'Deprecated legacy field. Fabrication records do not award XP.';
