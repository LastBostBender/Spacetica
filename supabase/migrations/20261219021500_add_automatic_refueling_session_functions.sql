CREATE OR REPLACE FUNCTION private.begin_ship_refueling(
  p_travel_type text,
  p_trip_id uuid,
  p_started_at timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_source record;
  v_required_uf numeric(18,8);
  v_available_native numeric(18,6);
  v_native_to_add numeric(18,6);
  v_added_uf numeric(18,8);
  v_remaining_native numeric(18,6);
  v_taken_native numeric(18,6);
  v_compatible boolean;
  v_manifest jsonb := '[]'::jsonb;
  v_completes_at timestamptz := p_started_at + interval '1 minute';
BEGIN
  IF p_travel_type NOT IN ('planetary','interplanetary')
     OR p_trip_id IS NULL OR p_started_at IS NULL THEN
    RAISE EXCEPTION 'INVALID_REFUELING_TRIP' USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.ship_refueling_sessions
    WHERE travel_type = p_travel_type
      AND travel_id = p_trip_id
      AND completed_at IS NULL
  ) THEN
    RETURN false;
  END IF;

  IF p_travel_type = 'planetary' THEN
    SELECT s.* INTO v_ship
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = p_trip_id
      AND t.completed_at IS NULL
      AND t.status = 'in_transit'
    FOR UPDATE OF t,s;
  ELSE
    SELECT s.* INTO v_ship
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id = t.ship_id
    WHERE t.id = p_trip_id
      AND t.completed_at IS NULL
      AND t.status = 'in_transit'
    FOR UPDATE OF t,s;
  END IF;

  IF NOT FOUND OR v_ship.fuel <= 0 OR v_ship.fuel_type IS NULL THEN
    RETURN false;
  END IF;

  v_required_uf := GREATEST(0,v_ship.max_fuel-v_ship.fuel);
  IF v_required_uf <= 0 THEN
    RETURN false;
  END IF;

  SELECT g.* INTO v_good
  FROM public.goods AS g
  WHERE g.functional_type='fuel'
    AND g.fuel_type=v_ship.fuel_type;

  IF NOT FOUND
     OR v_good.quantity_unit <> 'L'
     OR v_good.physical_state <> 'liquid'
     OR v_good.fuel_units_per_unit IS NULL
     OR v_good.fuel_units_per_unit <= 0
     OR v_ship.fuel_quantity_unit <> v_good.quantity_unit
     OR v_ship.fuel_units_per_unit <> v_good.fuel_units_per_unit THEN
    RETURN false;
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.ship_modules AS m
    JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
    WHERE m.ship_id=v_ship.id
      AND c.family='engine'
      AND v_good.fuel_type=ANY(COALESCE(c.accepted_fuel_types,ARRAY[]::text[]))
  ) INTO v_compatible;

  IF NOT v_compatible THEN
    RETURN false;
  END IF;

  SELECT COALESCE(sum(contents.quantity_l),0)
  INTO v_available_native
  FROM private.ship_liquid_tank_contents AS contents
  JOIN public.ship_modules AS m ON m.id=contents.ship_module_id
  JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
  WHERE m.ship_id=v_ship.id
    AND c.family='liquid_tank'
    AND contents.good_code=v_good.code;

  IF v_available_native <= 0 THEN
    RETURN false;
  END IF;

  v_native_to_add := LEAST(
    v_available_native,
    floor((v_required_uf/v_good.fuel_units_per_unit)*1000000)/1000000
  );
  v_added_uf := LEAST(v_required_uf,v_native_to_add*v_good.fuel_units_per_unit);

  IF v_native_to_add <= 0 OR v_added_uf <= 0 THEN
    RETURN false;
  END IF;

  v_remaining_native := v_native_to_add;

  FOR v_source IN
    SELECT contents.ship_module_id,contents.quantity_l
    FROM private.ship_liquid_tank_contents AS contents
    JOIN public.ship_modules AS m ON m.id=contents.ship_module_id
    JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
    WHERE m.ship_id=v_ship.id
      AND c.family='liquid_tank'
      AND contents.good_code=v_good.code
      AND contents.quantity_l>0
    ORDER BY m.installed_at,m.id
    FOR UPDATE OF contents
  LOOP
    EXIT WHEN v_remaining_native <= 0;
    v_taken_native := LEAST(v_remaining_native,v_source.quantity_l);

    IF v_source.quantity_l-v_taken_native <= 0 THEN
      DELETE FROM private.ship_liquid_tank_contents
      WHERE ship_module_id=v_source.ship_module_id;
    ELSE
      UPDATE private.ship_liquid_tank_contents
      SET quantity_l=quantity_l-v_taken_native,
          updated_at=p_started_at
      WHERE ship_module_id=v_source.ship_module_id;
    END IF;

    v_manifest := v_manifest || jsonb_build_array(jsonb_build_object(
      'module_id',v_source.ship_module_id,
      'quantity_l',v_taken_native
    ));
    v_remaining_native := v_remaining_native-v_taken_native;
  END LOOP;

  INSERT INTO private.ship_refueling_sessions (
    ship_id,player_id,travel_type,travel_id,good_code,quantity_unit,
    quantity_native,fuel_units_added,source_tanks,started_at,completes_at
  )
  VALUES (
    v_ship.id,v_ship.player_id,p_travel_type,p_trip_id,v_good.code,
    v_good.quantity_unit,v_native_to_add,v_added_uf,v_manifest,
    p_started_at,v_completes_at
  );

  IF p_travel_type='planetary' THEN
    UPDATE public.ship_planetary_travels
    SET status='refueling',
        refueling_started_at=p_started_at,
        refueling_until=v_completes_at,
        fuel_paused_seconds=fuel_paused_seconds+60,
        arrives_at=arrives_at+interval '1 minute',
        fuel_accounted_until=v_completes_at,
        fuel_warning_at=p_started_at
    WHERE id=p_trip_id AND completed_at IS NULL AND status='in_transit';
  ELSE
    UPDATE public.ship_interplanetary_travels
    SET status='refueling',
        refueling_started_at=p_started_at,
        refueling_until=v_completes_at,
        fuel_paused_seconds=fuel_paused_seconds+60,
        arrives_at=arrives_at+interval '1 minute',
        fuel_accounted_until=v_completes_at,
        fuel_warning_at=p_started_at
    WHERE id=p_trip_id AND completed_at IS NULL AND status='in_transit';
  END IF;

  PERFORM private.reschedule_ship_travel_tick(p_trip_id,p_travel_type);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION private.complete_ship_refueling(
  p_travel_type text,
  p_trip_id uuid,
  p_completed_at timestamptz DEFAULT clock_timestamp()
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_session private.ship_refueling_sessions%ROWTYPE;
  v_trip_status text;
  v_trip_completed_at timestamptz;
BEGIN
  IF p_travel_type NOT IN ('planetary','interplanetary') OR p_trip_id IS NULL THEN
    RAISE EXCEPTION 'INVALID_REFUELING_TRIP' USING ERRCODE = '22023';
  END IF;

  IF p_travel_type='planetary' THEN
    SELECT s.* INTO v_ship
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id
    FOR UPDATE OF t,s;
    SELECT t.status,t.completed_at
    INTO v_trip_status,v_trip_completed_at
    FROM public.ship_planetary_travels AS t
    WHERE t.id=p_trip_id;
  ELSE
    SELECT s.* INTO v_ship
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id
    FOR UPDATE OF t,s;
    SELECT t.status,t.completed_at
    INTO v_trip_status,v_trip_completed_at
    FROM public.ship_interplanetary_travels AS t
    WHERE t.id=p_trip_id;
  END IF;

  IF NOT FOUND OR v_trip_completed_at IS NOT NULL OR v_trip_status <> 'refueling' THEN
    RETURN false;
  END IF;

  SELECT * INTO v_session
  FROM private.ship_refueling_sessions
  WHERE travel_type=p_travel_type
    AND travel_id=p_trip_id
    AND completed_at IS NULL
  ORDER BY started_at DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND OR v_session.completes_at>p_completed_at THEN
    RETURN false;
  END IF;

  UPDATE public.ships
  SET fuel=LEAST(max_fuel,fuel+v_session.fuel_units_added)
  WHERE id=v_ship.id;

  UPDATE private.ship_refueling_sessions
  SET completed_at=v_session.completes_at
  WHERE id=v_session.id;

  IF p_travel_type='planetary' THEN
    UPDATE public.ship_planetary_travels
    SET status='in_transit',
        refueling_started_at=NULL,
        refueling_until=NULL,
        fuel_accounted_until=GREATEST(fuel_accounted_until,v_session.completes_at),
        fuel_warning_at=NULL
    WHERE id=p_trip_id AND completed_at IS NULL;
  ELSE
    UPDATE public.ship_interplanetary_travels
    SET status='in_transit',
        refueling_started_at=NULL,
        refueling_until=NULL,
        fuel_accounted_until=GREATEST(fuel_accounted_until,v_session.completes_at),
        fuel_warning_at=NULL
    WHERE id=p_trip_id AND completed_at IS NULL;
  END IF;

  PERFORM private.reschedule_ship_travel_tick(p_trip_id,p_travel_type);
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reschedule_ship_travel_tick(
  p_trip_id uuid,
  p_travel_type text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_player_id uuid;
  v_ship_fuel numeric;
  v_max_fuel numeric;
  v_departed_at timestamptz;
  v_arrives_at timestamptz;
  v_fuel_cost numeric;
  v_fuel_accounted_until timestamptz;
  v_fuel_paused_seconds numeric;
  v_fuel_warning_at timestamptz;
  v_status text;
  v_refueling_until timestamptz;
  v_duration_seconds numeric;
  v_energy_until_event numeric;
  v_next_event_at timestamptz;
  v_event_type text;
BEGIN
  IF p_travel_type='planetary' THEN
    SELECT s.player_id,s.fuel,s.max_fuel,t.departed_at,t.arrives_at,
           t.fuel_cost,t.fuel_accounted_until,t.fuel_paused_seconds,
           t.fuel_warning_at,t.status,t.refueling_until
    INTO v_player_id,v_ship_fuel,v_max_fuel,v_departed_at,v_arrives_at,
         v_fuel_cost,v_fuel_accounted_until,v_fuel_paused_seconds,
         v_fuel_warning_at,v_status,v_refueling_until
    FROM public.ship_planetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id AND t.completed_at IS NULL;
    v_event_type:='planetary_travel_tick';
  ELSIF p_travel_type='interplanetary' THEN
    SELECT s.player_id,s.fuel,s.max_fuel,t.departed_at,t.arrives_at,
           t.fuel_cost,t.fuel_accounted_until,t.fuel_paused_seconds,
           t.fuel_warning_at,t.status,t.refueling_until
    INTO v_player_id,v_ship_fuel,v_max_fuel,v_departed_at,v_arrives_at,
         v_fuel_cost,v_fuel_accounted_until,v_fuel_paused_seconds,
         v_fuel_warning_at,v_status,v_refueling_until
    FROM public.ship_interplanetary_travels AS t
    JOIN public.ships AS s ON s.id=t.ship_id
    WHERE t.id=p_trip_id AND t.completed_at IS NULL;
    v_event_type:='interplanetary_travel_tick';
  ELSE
    RAISE EXCEPTION 'INVALID_LOCAL_TRAVEL_TYPE' USING ERRCODE='22023';
  END IF;

  IF NOT FOUND THEN
    RETURN;
  END IF;

  IF v_status='refueling' AND v_refueling_until IS NOT NULL THEN
    v_next_event_at:=v_refueling_until;
  ELSE
    v_duration_seconds:=GREATEST(
      0,
      EXTRACT(EPOCH FROM (v_arrives_at-v_departed_at))::numeric
        - COALESCE(v_fuel_paused_seconds,0)
    );

    IF v_fuel_cost>0 AND v_duration_seconds>0 THEN
      v_energy_until_event:=CASE
        WHEN v_fuel_warning_at IS NULL
          THEN GREATEST(0,v_ship_fuel-v_max_fuel*0.10)
        ELSE GREATEST(0,v_ship_fuel)
      END;

      v_next_event_at:=v_fuel_accounted_until
        + make_interval(secs => (
            v_energy_until_event*v_duration_seconds/v_fuel_cost
          )::double precision);
    ELSE
      v_next_event_at:=v_arrives_at;
    END IF;

    v_next_event_at:=LEAST(v_arrives_at,v_next_event_at);
  END IF;

  INSERT INTO private.scheduled_game_events (
    event_type,aggregate_id,player_id,scheduled_at,payload
  )
  VALUES (
    v_event_type,p_trip_id,v_player_id,v_next_event_at,
    jsonb_build_object('travel_type',p_travel_type)
  )
  ON CONFLICT (event_type,aggregate_id)
  DO UPDATE SET
    player_id=EXCLUDED.player_id,
    scheduled_at=EXCLUDED.scheduled_at,
    payload=EXCLUDED.payload,
    status='pending',
    attempt_count=0,
    failure_count=0,
    last_attempt_at=NULL,
    last_error=NULL,
    processed_at=NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION private.enqueue_planetary_travel_tick()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM private.reschedule_ship_travel_tick(NEW.id,'planetary');
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.enqueue_interplanetary_travel_tick()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  PERFORM private.reschedule_ship_travel_tick(NEW.id,'interplanetary');
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.begin_ship_refueling(text,uuid,timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.complete_ship_refueling(text,uuid,timestamptz) FROM PUBLIC,anon,authenticated;
