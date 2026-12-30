-- Shared, per-system crew recruitment.
-- Five shared candidates per system: one for each crew class.
-- A hired candidate frees only its own slot for ten minutes.
-- Initial hiring price is configurable: 250 credits per candidate level.
-- Rare higher-level candidates use a configurable 10% probability.

CREATE TABLE private.crew_recruitment_config (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  base_hiring_cost_credits bigint NOT NULL DEFAULT 250 CHECK (base_hiring_cost_credits > 0),
  rare_level_probability numeric(5,4) NOT NULL DEFAULT 0.1000
    CHECK (rare_level_probability >= 0 AND rare_level_probability <= 1),
  restock_interval interval NOT NULL DEFAULT interval '10 minutes'
    CHECK (restock_interval > interval '0')
);

ALTER TABLE private.crew_recruitment_config ENABLE ROW LEVEL SECURITY;

INSERT INTO private.crew_recruitment_config (singleton)
VALUES (true)
ON CONFLICT (singleton) DO NOTHING;

CREATE TABLE public.crew_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_player_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  assigned_ship_id uuid REFERENCES public.ships(id) ON DELETE SET NULL,
  class_code text NOT NULL CHECK (
    class_code IN ('agriculture', 'engineering', 'science', 'warfare', 'defense')
  ),
  professional_title text NOT NULL CHECK (btrim(professional_title) <> ''),
  personal_name text NOT NULL CHECK (btrim(personal_name) <> ''),
  level smallint NOT NULL CHECK (level BETWEEN 1 AND 6),
  experience_points bigint NOT NULL DEFAULT 0 CHECK (experience_points >= 0),
  hiring_cost_credits bigint NOT NULL CHECK (hiring_cost_credits >= 0),
  status text NOT NULL DEFAULT 'reserve' CHECK (status IN ('reserve', 'onboard')),
  hired_system_x smallint NOT NULL,
  hired_system_y smallint NOT NULL,
  hired_system_z smallint NOT NULL,
  hired_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT crew_members_assignment_status_check CHECK (
    (status = 'onboard' AND assigned_ship_id IS NOT NULL)
    OR (status = 'reserve' AND assigned_ship_id IS NULL)
  ),
  CONSTRAINT crew_members_hired_system_fkey
    FOREIGN KEY (hired_system_x, hired_system_y, hired_system_z)
    REFERENCES public.systems (x, y, z)
    ON UPDATE RESTRICT ON DELETE RESTRICT
);

CREATE INDEX crew_members_owner_hired_idx
  ON public.crew_members (owner_player_id, hired_at DESC);
CREATE INDEX crew_members_assigned_ship_idx
  ON public.crew_members (assigned_ship_id)
  WHERE status = 'onboard';

ALTER TABLE public.crew_members ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.crew_members FROM anon, authenticated, PUBLIC;
GRANT SELECT ON TABLE public.crew_members TO authenticated;

CREATE POLICY "Players can read their own crew"
  ON public.crew_members
  FOR SELECT
  TO authenticated
  USING ((SELECT auth.uid()) = owner_player_id);

CREATE TABLE public.recruitment_agency_slots (
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  class_code text NOT NULL CHECK (
    class_code IN ('agriculture', 'engineering', 'science', 'warfare', 'defense')
  ),
  candidate_id uuid UNIQUE,
  professional_title text,
  personal_name text,
  level smallint CHECK (level BETWEEN 1 AND 5),
  hiring_cost_credits bigint CHECK (hiring_cost_credits >= 0),
  restock_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (system_x, system_y, system_z, class_code),
  CONSTRAINT recruitment_agency_slots_system_fkey
    FOREIGN KEY (system_x, system_y, system_z)
    REFERENCES public.systems (x, y, z)
    ON UPDATE RESTRICT ON DELETE RESTRICT,
  CONSTRAINT recruitment_agency_slots_candidate_state_check CHECK (
    (
      candidate_id IS NOT NULL
      AND professional_title IS NOT NULL
      AND personal_name IS NOT NULL
      AND level IS NOT NULL
      AND hiring_cost_credits IS NOT NULL
      AND restock_at IS NULL
    )
    OR
    (
      candidate_id IS NULL
      AND professional_title IS NULL
      AND personal_name IS NULL
      AND level IS NULL
      AND hiring_cost_credits IS NULL
      AND restock_at IS NOT NULL
    )
  )
);

CREATE INDEX recruitment_agency_slots_due_idx
  ON public.recruitment_agency_slots (restock_at)
  WHERE candidate_id IS NULL;

ALTER TABLE public.recruitment_agency_slots ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.recruitment_agency_slots FROM anon, authenticated, PUBLIC;
GRANT SELECT ON TABLE public.recruitment_agency_slots TO authenticated;

CREATE POLICY "Authenticated players can read shared recruitment offers"
  ON public.recruitment_agency_slots
  FOR SELECT
  TO authenticated
  USING (true);

COMMENT ON TABLE public.crew_members IS
  'Player-owned crew independent of ship capacity. Crew can remain in reserve or be assigned aboard a ship.';
COMMENT ON COLUMN public.crew_members.assigned_ship_id IS
  'Null while in reserve. Ship assignment is limited by installed accommodation modules, not by recruitment.';
COMMENT ON TABLE public.recruitment_agency_slots IS
  'Shared recruitment inventory: exactly one live candidate slot per crew class and solar system.';
COMMENT ON COLUMN public.recruitment_agency_slots.restock_at IS
  'Server timestamp at which this individual class slot becomes eligible to generate its next candidate.';

CREATE OR REPLACE FUNCTION private.generate_recruitment_candidate(
  p_ring integer,
  p_class_code text
)
RETURNS TABLE (
  candidate_id uuid,
  professional_title text,
  personal_name text,
  level smallint,
  hiring_cost_credits bigint
)
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_titles text[];
  v_prefixes text[] := ARRAY[
    'Bli','Zor','Nub','Kra','Vel','Mim','Pra','Tib','Orv','Gru','Plu','Quo',
    'Wom','Sni','Flu','Glo','Cra','Yub','Dru','Vra','Chu','Nab','Fro','Giz'
  ];
  v_middles text[] := ARRAY[
    'ma','me','mi','mo','mu','va','ve','vi','vo','vu','ba','be',
    'bi','bo','bu','ra','re','ri','ro','ru','la','le','li','lo'
  ];
  v_suffixes text[] := ARRAY[
    'ora','vex','lia','zum','rix','bor','xil','bul','ant','mel','dox','nix',
    'bop','flu','zor','wik','puf','muk','wum','glo','tuk','lop','som','bix'
  ];
  v_name_code integer;
  v_level smallint;
  v_base_cost bigint;
  v_rare_probability numeric;
  v_title_index integer;
BEGIN
  IF p_ring NOT BETWEEN 0 AND 5 THEN
    RAISE EXCEPTION 'INVALID_RECRUITMENT_RING' USING ERRCODE = '22023';
  END IF;

  v_titles := CASE p_class_code
    WHEN 'agriculture' THEN ARRAY[
      'Agrochef', 'Chef biosférico', 'Nutricionista orbital',
      'Fitobiólogo', 'Cultivador xenobotánico'
    ]
    WHEN 'engineering' THEN ARRAY[
      'Mecatrón', 'Tecnomecánico', 'Arquitecto de sistemas',
      'Tecnomántico', 'Tecnoarquitecto'
    ]
    WHEN 'science' THEN ARRAY[
      'Xenólogo', 'Exobiólogo', 'Investigador astrofísico',
      'Prospector', 'Geólogo espacial', 'Extractor de recursos'
    ]
    WHEN 'warfare' THEN ARRAY[
      'Oficial táctico', 'Estratega', 'Centinela'
    ]
    WHEN 'defense' THEN ARRAY[
      'Baluarte', 'Especialista en blindaje',
      'Guardián de casco', 'Operador de contramedidas'
    ]
    ELSE NULL
  END;

  IF v_titles IS NULL THEN
    RAISE EXCEPTION 'INVALID_CREW_CLASS' USING ERRCODE = '22023';
  END IF;

  SELECT c.base_hiring_cost_credits, c.rare_level_probability
  INTO v_base_cost, v_rare_probability
  FROM private.crew_recruitment_config AS c
  WHERE c.singleton = true;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_CONFIGURATION_MISSING';
  END IF;

  v_level := CASE p_ring
    WHEN 0 THEN 1
    WHEN 1 THEN CASE WHEN random() < v_rare_probability THEN 2 ELSE 1 END
    WHEN 2 THEN CASE WHEN random() < v_rare_probability THEN 3 ELSE 2 END
    WHEN 3 THEN CASE WHEN random() < v_rare_probability THEN 4 ELSE 3 END
    WHEN 4 THEN CASE WHEN random() < v_rare_probability THEN 5 ELSE 4 END
    WHEN 5 THEN 5
  END;

  v_title_index := 1 + floor(random() * cardinality(v_titles))::integer;
  v_name_code := floor(random() * 13824)::integer;

  RETURN QUERY
  SELECT
    gen_random_uuid(),
    v_titles[v_title_index],
    v_prefixes[(v_name_code % 24) + 1]
      || v_middles[((v_name_code / 24) % 24) + 1]
      || v_suffixes[(v_name_code / 576) + 1],
    v_level,
    v_base_cost * v_level::bigint;
END;
$function$;

CREATE OR REPLACE FUNCTION private.refresh_due_recruitment_slots(
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_ring integer;
  v_slot record;
  v_candidate record;
  v_updated integer := 0;
BEGIN
  SELECT greatest(abs(s.x), abs(s.y), abs(s.z))::integer
  INTO v_ring
  FROM public.systems AS s
  WHERE s.x = p_system_x AND s.y = p_system_y AND s.z = p_system_z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'RECRUITMENT_SYSTEM_NOT_FOUND';
  END IF;

  FOR v_slot IN
    SELECT a.class_code
    FROM public.recruitment_agency_slots AS a
    WHERE a.system_x = p_system_x
      AND a.system_y = p_system_y
      AND a.system_z = p_system_z
      AND a.candidate_id IS NULL
      AND a.restock_at <= clock_timestamp()
    ORDER BY a.class_code
    FOR UPDATE SKIP LOCKED
  LOOP
    SELECT *
    INTO v_candidate
    FROM private.generate_recruitment_candidate(v_ring, v_slot.class_code);

    UPDATE public.recruitment_agency_slots AS a
    SET candidate_id = v_candidate.candidate_id,
        professional_title = v_candidate.professional_title,
        personal_name = v_candidate.personal_name,
        level = v_candidate.level,
        hiring_cost_credits = v_candidate.hiring_cost_credits,
        restock_at = NULL,
        updated_at = clock_timestamp()
    WHERE a.system_x = p_system_x
      AND a.system_y = p_system_y
      AND a.system_z = p_system_z
      AND a.class_code = v_slot.class_code
      AND a.candidate_id IS NULL
      AND a.restock_at <= clock_timestamp();

    IF FOUND THEN
      v_updated := v_updated + 1;
    END IF;
  END LOOP;

  RETURN v_updated;
END;
$function$;

CREATE OR REPLACE FUNCTION private.get_recruitment_agency()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
          'experience_points', member.experience_points,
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
SET search_path = ''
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
      'experience_points', v_member.experience_points,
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

CREATE OR REPLACE FUNCTION public.get_recruitment_agency()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.get_recruitment_agency();
$function$;

CREATE OR REPLACE FUNCTION public.hire_recruitment_candidate(p_candidate_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.hire_recruitment_candidate(p_candidate_id);
$function$;

CREATE OR REPLACE FUNCTION private.get_active_ship_crew_count(p_ship_id uuid)
RETURNS smallint
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT (1 + count(*) FILTER (
    WHERE member.status = 'onboard'
      AND member.assigned_ship_id = p_ship_id
  ))::smallint
  FROM public.crew_members AS member
  WHERE member.assigned_ship_id = p_ship_id;
$function$;

REVOKE ALL ON FUNCTION private.generate_recruitment_candidate(integer, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.refresh_due_recruitment_slots(smallint, smallint, smallint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_recruitment_agency() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.hire_recruitment_candidate(uuid) FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_recruitment_agency() TO authenticated;
GRANT EXECUTE ON FUNCTION private.hire_recruitment_candidate(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_recruitment_agency() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.hire_recruitment_candidate(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_recruitment_agency() TO authenticated;
GRANT EXECUTE ON FUNCTION public.hire_recruitment_candidate(uuid) TO authenticated;

-- Populate one live candidate for each of the five classes in every solar system.
WITH crew_classes(class_code) AS (
  VALUES
    ('agriculture'::text),
    ('engineering'::text),
    ('science'::text),
    ('warfare'::text),
    ('defense'::text)
)
INSERT INTO public.recruitment_agency_slots (
  system_x,
  system_y,
  system_z,
  class_code,
  candidate_id,
  professional_title,
  personal_name,
  level,
  hiring_cost_credits
)
SELECT
  s.x,
  s.y,
  s.z,
  c.class_code,
  candidate.candidate_id,
  candidate.professional_title,
  candidate.personal_name,
  candidate.level,
  candidate.hiring_cost_credits
FROM public.systems AS s
CROSS JOIN crew_classes AS c
CROSS JOIN LATERAL private.generate_recruitment_candidate(
  greatest(abs(s.x), abs(s.y), abs(s.z))::integer,
  c.class_code
) AS candidate
ON CONFLICT (system_x, system_y, system_z, class_code) DO NOTHING;

-- Live updates for all players currently viewing the same system's agency.
DO $publication$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime'
  ) AND NOT EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'recruitment_agency_slots'
  ) THEN
    ALTER PUBLICATION supabase_realtime
      ADD TABLE public.recruitment_agency_slots;
  END IF;
END;
$publication$;
