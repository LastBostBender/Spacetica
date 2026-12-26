-- El catálogo de bienes es extensible: las misiones no dependen de ramas
-- habilitadas en el mercado ni de servicios ya implementados en el taller.
ALTER TABLE public.goods
  DROP CONSTRAINT goods_branch_check;

ALTER TABLE public.goods
  ADD CONSTRAINT goods_branch_check
  CHECK (branch <> '' AND branch = btrim(branch));

CREATE TABLE public.planetary_demand_missions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  system_x smallint NOT NULL,
  system_y smallint NOT NULL,
  system_z smallint NOT NULL,
  destination_planet smallint NOT NULL,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  mission_name text NOT NULL CHECK (btrim(mission_name) <> ''),
  description text NOT NULL CHECK (btrim(description) <> ''),
  quantity integer NOT NULL CHECK (quantity > 0),
  delivered_quantity integer NOT NULL DEFAULT 0,
  reward_credits bigint NOT NULL CHECK (reward_credits > 0),
  status text NOT NULL DEFAULT 'available'
    CHECK (status IN ('available', 'accepted')),
  player_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  accepted_at timestamptz,
  CONSTRAINT planetary_demand_missions_system_fkey
    FOREIGN KEY (system_x, system_y, system_z)
    REFERENCES public.systems(x, y, z) ON DELETE CASCADE,
  CONSTRAINT planetary_demand_missions_destination_fkey
    FOREIGN KEY (system_x, system_y, system_z, destination_planet)
    REFERENCES public.planets(system_x, system_y, system_z, planet_number)
    ON DELETE RESTRICT,
  CONSTRAINT planetary_demand_missions_delivery_check
    CHECK (delivered_quantity >= 0 AND delivered_quantity <= quantity),
  CONSTRAINT planetary_demand_missions_state_check
    CHECK (
      (
        status = 'available'
        AND player_id IS NULL
        AND accepted_at IS NULL
        AND delivered_quantity = 0
      )
      OR
      (
        status = 'accepted'
        AND player_id IS NOT NULL
        AND accepted_at IS NOT NULL
      )
    )
);

CREATE INDEX planetary_demand_missions_available_board_idx
  ON public.planetary_demand_missions(system_x, system_y, system_z, created_at, id)
  WHERE status = 'available';

CREATE INDEX planetary_demand_missions_player_active_idx
  ON public.planetary_demand_missions(player_id, accepted_at, id)
  WHERE status = 'accepted';

CREATE INDEX planetary_demand_missions_destination_idx
  ON public.planetary_demand_missions(
    system_x, system_y, system_z, destination_planet, player_id
  )
  WHERE status = 'accepted';

ALTER TABLE public.planetary_demand_missions ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES ON TABLE public.planetary_demand_missions
  FROM PUBLIC, anon, authenticated;
GRANT ALL PRIVILEGES ON TABLE public.planetary_demand_missions
  TO service_role;

CREATE OR REPLACE FUNCTION private.create_planetary_demand_mission(
  p_system_x smallint,
  p_system_y smallint,
  p_system_z smallint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_destination public.planets%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_scarcity_factor numeric(3,2);
  v_tier_roll double precision;
  v_min_quantity integer;
  v_max_quantity integer;
  v_quantity integer;
  v_reward_credits bigint;
  v_name_template integer;
  v_description_template integer;
  v_mission_name text;
  v_description text;
  v_mission_id uuid;
BEGIN
  SELECT p.*
  INTO v_destination
  FROM public.planets AS p
  WHERE p.system_x = p_system_x
    AND p.system_y = p_system_y
    AND p.system_z = p_system_z
    AND p.vocation <> 'neutral'
  ORDER BY random()
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_DESTINATION_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  -- Muestreo ponderado: las ramas no afines aparecen con mayor frecuencia.
  -- No existe una lista fija de códigos de bienes ni de ramas admitidas aquí.
  SELECT g.*
  INTO v_good
  FROM public.goods AS g
  ORDER BY
    -ln(GREATEST(random(), 0.0000000001)) /
    CASE
      WHEN g.branch = v_destination.vocation THEN 1.00::double precision
      WHEN g.branch = ANY(v_destination.secondary_vocations) THEN 1.20::double precision
      ELSE 1.50::double precision
    END
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_GOODS_CATALOG_EMPTY' USING ERRCODE = 'P0002';
  END IF;

  v_scarcity_factor := CASE
    WHEN v_good.branch = v_destination.vocation THEN 1.00
    WHEN v_good.branch = ANY(v_destination.secondary_vocations) THEN 1.20
    ELSE 1.50
  END;

  -- 50 % de contratos pequeños, 30 % intermedios y 20 % grandes.
  -- Los intervalos se calculan a partir del volumen unitario del catálogo.
  v_tier_roll := random();

  IF v_tier_roll < 0.50 THEN
    v_min_quantity := 1;
    v_max_quantity := GREATEST(
      1,
      floor(15 / v_good.cargo_volume_m3)::integer
    );
  ELSIF v_tier_roll < 0.80 THEN
    v_min_quantity := GREATEST(
      1,
      floor(15 / v_good.cargo_volume_m3)::integer + 1
    );
    v_max_quantity := GREATEST(
      1,
      floor(60 / v_good.cargo_volume_m3)::integer
    );
  ELSE
    v_min_quantity := GREATEST(
      1,
      floor(60 / v_good.cargo_volume_m3)::integer + 1
    );
    v_max_quantity := GREATEST(
      1,
      floor(150 / v_good.cargo_volume_m3)::integer
    );
  END IF;

  -- Si una futura mercancía ocupa más que el intervalo elegido, se ofrece
  -- una unidad en vez de excluirla de la generación.
  IF v_max_quantity < v_min_quantity THEN
    v_min_quantity := 1;
    v_max_quantity := 1;
  END IF;

  v_quantity := v_min_quantity
    + floor(random() * (v_max_quantity - v_min_quantity + 1))::integer;

  v_reward_credits := LEAST(
    9223372036854775807::numeric,
    round(
      v_good.reference_price_credits::numeric
      * v_quantity::numeric
      * v_scarcity_factor
    )
  )::bigint;

  v_name_template := floor(random() * 6)::integer;
  v_mission_name := CASE v_name_template
    WHEN 0 THEN 'Solicitud de ' || v_destination.name
    WHEN 1 THEN 'Suministros para ' || v_destination.name
    WHEN 2 THEN 'El pedido de ' || v_destination.name
    WHEN 3 THEN 'Carga para ' || v_destination.name
    WHEN 4 THEN 'Abastecimiento de ' || v_destination.name
    ELSE 'Encargo de ' || v_destination.name
  END;

  v_description_template := floor(random() * 5)::integer;
  v_description := CASE v_description_template
    WHEN 0 THEN
      'Los almacenes de ' || v_destination.name
      || ' necesitan reponer sus reservas. Entrega '
      || v_quantity || ' unidades de ' || v_good.name
      || ' para completar el pedido.'
    WHEN 1 THEN
      'Un operador local de ' || v_destination.name
      || ' ha solicitado ' || v_quantity || ' unidades de '
      || v_good.name || '. El pago se liberará al recibir la carga completa.'
    WHEN 2 THEN
      'La administración planetaria de ' || v_destination.name
      || ' busca ' || v_quantity || ' unidades de ' || v_good.name
      || ' para sus instalaciones. Transporta la mercancía hasta el destino.'
    WHEN 3 THEN
      'Una expedición asentada en ' || v_destination.name
      || ' requiere ' || v_quantity || ' unidades de ' || v_good.name
      || '. La última entrega saldará el contrato.'
    ELSE
      'Un distribuidor de ' || v_destination.name
      || ' necesita recuperar ' || v_quantity || ' unidades de '
      || v_good.name || '. La recompensa se abonará cuando la demanda esté cubierta.'
  END;

  INSERT INTO public.planetary_demand_missions (
    system_x,
    system_y,
    system_z,
    destination_planet,
    good_code,
    mission_name,
    description,
    quantity,
    reward_credits
  )
  VALUES (
    p_system_x,
    p_system_y,
    p_system_z,
    v_destination.planet_number,
    v_good.code,
    v_mission_name,
    v_description,
    v_quantity,
    v_reward_credits
  )
  RETURNING id INTO v_mission_id;

  RETURN v_mission_id;
END;
$function$;

CREATE OR REPLACE FUNCTION private.seed_planetary_demand_board_after_planet_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_expected_planets smallint;
  v_inserted_planets integer;
  v_available_count integer;
  v_missing_count integer;
  v_index integer;
BEGIN
  SELECT s.planet_count
  INTO v_expected_planets
  FROM public.systems AS s
  WHERE s.x = NEW.system_x
    AND s.y = NEW.system_y
    AND s.z = NEW.system_z;

  IF NOT FOUND THEN
    RETURN NEW;
  END IF;

  SELECT count(*)::integer
  INTO v_inserted_planets
  FROM public.planets AS p
  WHERE p.system_x = NEW.system_x
    AND p.system_y = NEW.system_y
    AND p.system_z = NEW.system_z;

  IF v_inserted_planets < v_expected_planets THEN
    RETURN NEW;
  END IF;

  SELECT count(*)::integer
  INTO v_available_count
  FROM public.planetary_demand_missions AS m
  WHERE m.system_x = NEW.system_x
    AND m.system_y = NEW.system_y
    AND m.system_z = NEW.system_z
    AND m.status = 'available';

  v_missing_count := GREATEST(0, 10 - v_available_count);

  FOR v_index IN 1..v_missing_count LOOP
    PERFORM private.create_planetary_demand_mission(
      NEW.system_x,
      NEW.system_y,
      NEW.system_z
    );
  END LOOP;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER planets_seed_planetary_demand_board
AFTER INSERT ON public.planets
FOR EACH ROW
EXECUTE FUNCTION private.seed_planetary_demand_board_after_planet_insert();

DO $seed$
DECLARE
  v_system record;
  v_index integer;
BEGIN
  FOR v_system IN
    SELECT s.x, s.y, s.z
    FROM public.systems AS s
    ORDER BY s.x, s.y, s.z
  LOOP
    FOR v_index IN 1..10 LOOP
      PERFORM private.create_planetary_demand_mission(
        v_system.x,
        v_system.y,
        v_system.z
      );
    END LOOP;
  END LOOP;
END;
$seed$;

CREATE OR REPLACE FUNCTION private.get_planetary_demand_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_is_at_jump_port boolean;
  v_available_missions jsonb;
  v_active_missions jsonb;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO v_system
  FROM public.systems AS s
  WHERE s.x = v_ship.x
    AND s.y = v_ship.y
    AND s.z = v_ship.z;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CURRENT_SYSTEM_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  v_is_at_jump_port :=
    v_ship.planet_number = v_system.jump_port_planet
    AND private.market_ship_is_docked(v_ship.id);

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', m.id,
        'mission_name', m.mission_name,
        'description', m.description,
        'good_code', g.code,
        'good_name', g.name,
        'good_branch', g.branch,
        'quantity', m.quantity,
        'delivered_quantity', m.delivered_quantity,
        'reward_credits', m.reward_credits,
        'destination_planet', m.destination_planet,
        'destination_name', p.name,
        'system_x', m.system_x,
        'system_y', m.system_y,
        'system_z', m.system_z,
        'system_name', v_system.name,
        'created_at', m.created_at
      )
      ORDER BY m.created_at, m.id
    ),
    '[]'::jsonb
  )
  INTO v_available_missions
  FROM public.planetary_demand_missions AS m
  JOIN public.goods AS g ON g.code = m.good_code
  JOIN public.planets AS p
    ON p.system_x = m.system_x
   AND p.system_y = m.system_y
   AND p.system_z = m.system_z
   AND p.planet_number = m.destination_planet
  WHERE m.status = 'available'
    AND m.system_x = v_ship.x
    AND m.system_y = v_ship.y
    AND m.system_z = v_ship.z
    AND v_is_at_jump_port;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', m.id,
        'mission_name', m.mission_name,
        'description', m.description,
        'good_code', g.code,
        'good_name', g.name,
        'good_branch', g.branch,
        'quantity', m.quantity,
        'delivered_quantity', m.delivered_quantity,
        'reward_credits', m.reward_credits,
        'destination_planet', m.destination_planet,
        'destination_name', p.name,
        'system_x', m.system_x,
        'system_y', m.system_y,
        'system_z', m.system_z,
        'system_name', origin_system.name,
        'created_at', m.created_at,
        'accepted_at', m.accepted_at
      )
      ORDER BY m.accepted_at, m.id
    ),
    '[]'::jsonb
  )
  INTO v_active_missions
  FROM public.planetary_demand_missions AS m
  JOIN public.goods AS g ON g.code = m.good_code
  JOIN public.planets AS p
    ON p.system_x = m.system_x
   AND p.system_y = m.system_y
   AND p.system_z = m.system_z
   AND p.planet_number = m.destination_planet
  JOIN public.systems AS origin_system
    ON origin_system.x = m.system_x
   AND origin_system.y = m.system_y
   AND origin_system.z = m.system_z
  WHERE m.status = 'accepted'
    AND m.player_id = v_user_id;

  RETURN jsonb_build_object(
    'system', jsonb_build_object(
      'name', v_system.name,
      'x', v_system.x,
      'y', v_system.y,
      'z', v_system.z,
      'jump_port_planet', v_system.jump_port_planet
    ),
    'is_at_jump_port', v_is_at_jump_port,
    'available_missions', v_available_missions,
    'active_missions', v_active_missions,
    'active_missions_count', jsonb_array_length(v_active_missions),
    'active_mission_limit', 5
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.accept_planetary_demand_mission(
  p_mission_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_system public.systems%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_active_count integer;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  IF p_mission_id IS NULL THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE' USING ERRCODE = '22023';
  END IF;

  -- Este bloqueo serializa las aceptaciones del mismo jugador y el límite de 5.
  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT s.*
  INTO v_system
  FROM public.systems AS s
  WHERE s.x = v_ship.x
    AND s.y = v_ship.y
    AND s.z = v_ship.z;

  IF NOT FOUND
    OR v_ship.planet_number <> v_system.jump_port_planet
    OR NOT private.market_ship_is_docked(v_ship.id)
  THEN
    RAISE EXCEPTION 'SHIP_NOT_AT_JUMP_PORT' USING ERRCODE = '55000';
  END IF;

  SELECT count(*)::integer
  INTO v_active_count
  FROM public.planetary_demand_missions AS m
  WHERE m.player_id = v_user_id
    AND m.status = 'accepted';

  IF v_active_count >= 5 THEN
    RAISE EXCEPTION 'MISSION_ACTIVE_LIMIT_REACHED' USING ERRCODE = '55000';
  END IF;

  -- El bloqueo de la oferta hace que dos jugadores no puedan aceptarla.
  SELECT m.*
  INTO v_mission
  FROM public.planetary_demand_missions AS m
  WHERE m.id = p_mission_id
    AND m.status = 'available'
    AND m.system_x = v_ship.x
    AND m.system_y = v_ship.y
    AND m.system_z = v_ship.z
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_AVAILABLE' USING ERRCODE = '55000';
  END IF;

  UPDATE public.planetary_demand_missions AS m
  SET status = 'accepted',
      player_id = v_user_id,
      accepted_at = clock_timestamp()
  WHERE m.id = v_mission.id
  RETURNING m.* INTO v_mission;

  -- La oferta sustituta se crea dentro de la misma transacción.
  PERFORM private.create_planetary_demand_mission(
    v_ship.x,
    v_ship.y,
    v_ship.z
  );

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'mission_name', v_mission.mission_name,
    'reward_credits', v_mission.reward_credits,
    'active_missions_count', v_active_count + 1
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.cancel_planetary_demand_mission(
  p_mission_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_ship public.ships%ROWTYPE;
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_cancellation_fee bigint;
  v_new_credits bigint;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.player_id = v_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT m.*
  INTO v_mission
  FROM public.planetary_demand_missions AS m
  WHERE m.id = p_mission_id
    AND m.player_id = v_user_id
    AND m.status = 'accepted'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'MISSION_NOT_FOUND_OR_NOT_OWNED' USING ERRCODE = 'P0002';
  END IF;

  v_cancellation_fee := ceil(v_mission.reward_credits::numeric * 0.20)::bigint;

  IF v_ship.credits < v_cancellation_fee THEN
    RAISE EXCEPTION 'INSUFFICIENT_CREDITS_FOR_CANCELLATION' USING ERRCODE = '23514';
  END IF;

  UPDATE public.ships AS s
  SET credits = s.credits - v_cancellation_fee
  WHERE s.id = v_ship.id
  RETURNING s.credits INTO v_new_credits;

  DELETE FROM public.planetary_demand_missions AS m
  WHERE m.id = v_mission.id;

  RETURN jsonb_build_object(
    'mission_id', v_mission.id,
    'mission_name', v_mission.mission_name,
    'fee_credits', v_cancellation_fee,
    'credits', v_new_credits
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.deliver_planetary_demand_missions_after_ship_dock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_mission public.planetary_demand_missions%ROWTYPE;
  v_inventory_quantity integer;
  v_delivery_quantity integer;
  v_delivered_total integer;
BEGIN
  IF NEW.player_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF OLD.x IS NOT DISTINCT FROM NEW.x
    AND OLD.y IS NOT DISTINCT FROM NEW.y
    AND OLD.z IS NOT DISTINCT FROM NEW.z
    AND OLD.planet_number IS NOT DISTINCT FROM NEW.planet_number
  THEN
    RETURN NEW;
  END IF;

  FOR v_mission IN
    SELECT m.*
    FROM public.planetary_demand_missions AS m
    WHERE m.player_id = NEW.player_id
      AND m.status = 'accepted'
      AND m.system_x = NEW.x
      AND m.system_y = NEW.y
      AND m.system_z = NEW.z
      AND m.destination_planet = NEW.planet_number
    ORDER BY m.accepted_at, m.id
    FOR UPDATE
  LOOP
    SELECT i.quantity
    INTO v_inventory_quantity
    FROM public.ship_inventory AS i
    WHERE i.ship_id = NEW.id
      AND i.good_code = v_mission.good_code
    FOR UPDATE;

    IF NOT FOUND OR v_inventory_quantity <= 0 THEN
      CONTINUE;
    END IF;

    v_delivery_quantity := LEAST(
      v_inventory_quantity,
      v_mission.quantity - v_mission.delivered_quantity
    );

    IF v_delivery_quantity <= 0 THEN
      CONTINUE;
    END IF;

    IF v_delivery_quantity = v_inventory_quantity THEN
      DELETE FROM public.ship_inventory AS i
      WHERE i.ship_id = NEW.id
        AND i.good_code = v_mission.good_code;
    ELSE
      UPDATE public.ship_inventory AS i
      SET quantity = i.quantity - v_delivery_quantity,
          updated_at = clock_timestamp()
      WHERE i.ship_id = NEW.id
        AND i.good_code = v_mission.good_code;
    END IF;

    v_delivered_total := v_mission.delivered_quantity + v_delivery_quantity;

    IF v_delivered_total >= v_mission.quantity THEN
      UPDATE public.ships AS s
      SET credits = s.credits + v_mission.reward_credits
      WHERE s.id = NEW.id;

      DELETE FROM public.planetary_demand_missions AS m
      WHERE m.id = v_mission.id;
    ELSE
      UPDATE public.planetary_demand_missions AS m
      SET delivered_quantity = v_delivered_total
      WHERE m.id = v_mission.id;
    END IF;
  END LOOP;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER ships_deliver_planetary_demand_missions
AFTER UPDATE OF x, y, z, planet_number ON public.ships
FOR EACH ROW
WHEN (
  OLD.x IS DISTINCT FROM NEW.x
  OR OLD.y IS DISTINCT FROM NEW.y
  OR OLD.z IS DISTINCT FROM NEW.z
  OR OLD.planet_number IS DISTINCT FROM NEW.planet_number
)
EXECUTE FUNCTION private.deliver_planetary_demand_missions_after_ship_dock();

CREATE OR REPLACE FUNCTION public.get_planetary_demand_board()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.get_planetary_demand_board();
$function$;

CREATE OR REPLACE FUNCTION public.accept_planetary_demand_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.accept_planetary_demand_mission(p_mission_id);
$function$;

CREATE OR REPLACE FUNCTION public.cancel_planetary_demand_mission(p_mission_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.cancel_planetary_demand_mission(p_mission_id);
$function$;

REVOKE ALL ON FUNCTION private.create_planetary_demand_mission(smallint, smallint, smallint)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.seed_planetary_demand_board_after_planet_insert()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.get_planetary_demand_board()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.accept_planetary_demand_mission(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.cancel_planetary_demand_mission(uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.deliver_planetary_demand_missions_after_ship_dock()
  FROM PUBLIC, anon, authenticated;

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_planetary_demand_board() TO authenticated;
GRANT EXECUTE ON FUNCTION private.accept_planetary_demand_mission(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.cancel_planetary_demand_mission(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.get_planetary_demand_board() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.accept_planetary_demand_mission(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.cancel_planetary_demand_mission(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_planetary_demand_board() TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_planetary_demand_mission(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_planetary_demand_mission(uuid) TO authenticated;
