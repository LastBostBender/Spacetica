
ALTER TABLE public.ship_planetary_travels
  ADD COLUMN IF NOT EXISTS refueling_progress numeric(12,10),
  ADD COLUMN IF NOT EXISTS refueling_position_x numeric(20,12),
  ADD COLUMN IF NOT EXISTS refueling_position_y numeric(20,12);

ALTER TABLE public.ship_planetary_travels
  ADD CONSTRAINT ship_planetary_travels_refueling_position_valid
  CHECK (
    (
      refueling_progress IS NULL
      AND refueling_position_x IS NULL
      AND refueling_position_y IS NULL
    )
    OR
    (
      refueling_progress BETWEEN 0 AND 1
      AND refueling_position_x IS NOT NULL
      AND refueling_position_y IS NOT NULL
    )
  );

COMMENT ON COLUMN public.ship_planetary_travels.refueling_progress IS
  'Movement progress fixed at the most recent technical refueling stop; used to resume the vessel from its inertial position while planets keep orbiting.';
COMMENT ON COLUMN public.ship_planetary_travels.refueling_position_x IS
  'Inertial X coordinate of the vessel at the most recent refueling stop; the universe clock and planetary orbits continue.';
COMMENT ON COLUMN public.ship_planetary_travels.refueling_position_y IS
  'Inertial Y coordinate of the vessel at the most recent refueling stop; the universe clock and planetary orbits continue.';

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
  v_trip record;
  v_system public.systems%ROWTYPE;
  v_destination public.planets%ROWTYPE;
  v_required_uf numeric(18,8);
  v_available_native numeric(18,6);
  v_native_to_add numeric(18,6);
  v_added_uf numeric(18,8);
  v_remaining_native numeric(18,6);
  v_taken_native numeric(18,6);
  v_compatible boolean;
  v_manifest jsonb := '[]'::jsonb;
  v_completes_at timestamptz := p_started_at + interval '1 minute';
  v_new_arrival_at timestamptz;
  v_progress numeric(12,10);
  v_position_x numeric(20,12);
  v_position_y numeric(20,12);
  v_elapsed_units double precision;
  v_arrival_phase double precision;
  v_new_end_x double precision;
  v_new_end_y double precision;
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

  IF p_travel_type='planetary' THEN
    SELECT * INTO v_trip
    FROM public.ship_planetary_travels
    WHERE id=p_trip_id AND completed_at IS NULL AND status='in_transit'
    FOR UPDATE;
  ELSE
    SELECT * INTO v_trip
    FROM public.ship_interplanetary_travels
    WHERE id=p_trip_id AND completed_at IS NULL AND status='in_transit'
    FOR UPDATE;
  END IF;
  IF NOT FOUND THEN
    RETURN false;
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id=v_trip.ship_id
  FOR UPDATE;
  IF NOT FOUND OR v_ship.fuel<=0 OR v_ship.fuel_type IS NULL THEN
    RETURN false;
  END IF;

  v_required_uf:=GREATEST(0,v_ship.max_fuel-v_ship.fuel);
  IF v_required_uf<=0 THEN
    RETURN false;
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE functional_type='fuel' AND fuel_type=v_ship.fuel_type;

  IF NOT FOUND
     OR v_good.quantity_unit<>'L'
     OR v_good.physical_state<>'liquid'
     OR v_good.fuel_units_per_unit IS NULL
     OR v_good.fuel_units_per_unit<=0
     OR v_ship.fuel_quantity_unit<>v_good.quantity_unit
     OR v_ship.fuel_units_per_unit<>v_good.fuel_units_per_unit THEN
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

  IF v_available_native<=0 THEN
    RETURN false;
  END IF;

  v_native_to_add:=LEAST(
    v_available_native,
    floor((v_required_uf/v_good.fuel_units_per_unit)*1000000)/1000000
  );
  v_added_uf:=LEAST(v_required_uf,v_native_to_add*v_good.fuel_units_per_unit);
  IF v_native_to_add<=0 OR v_added_uf<=0 THEN
    RETURN false;
  END IF;

  v_remaining_native:=v_native_to_add;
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
    EXIT WHEN v_remaining_native<=0;
    v_taken_native:=LEAST(v_remaining_native,v_source.quantity_l);
    IF v_source.quantity_l-v_taken_native<=0 THEN
      DELETE FROM private.ship_liquid_tank_contents
      WHERE ship_module_id=v_source.ship_module_id;
    ELSE
      UPDATE private.ship_liquid_tank_contents
      SET quantity_l=quantity_l-v_taken_native,updated_at=p_started_at
      WHERE ship_module_id=v_source.ship_module_id;
    END IF;
    v_manifest:=v_manifest||jsonb_build_array(jsonb_build_object(
      'module_id',v_source.ship_module_id,'quantity_l',v_taken_native
    ));
    v_remaining_native:=v_remaining_native-v_taken_native;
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
    v_progress:=CASE
      WHEN v_trip.fuel_cost>0
        THEN LEAST(1,GREATEST(0,v_trip.fuel_consumed/v_trip.fuel_cost))
      ELSE 0
    END;
    v_position_x:=v_trip.route_start_x
      +(v_trip.route_end_x-v_trip.route_start_x)*v_progress;
    v_position_y:=v_trip.route_start_y
      +(v_trip.route_end_y-v_trip.route_start_y)*v_progress;

    v_new_arrival_at:=v_trip.arrives_at+interval '1 minute';

    SELECT * INTO v_system
    FROM public.systems
    WHERE x=v_trip.system_x AND y=v_trip.system_y AND z=v_trip.system_z;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'REFUELING_SYSTEM_NOT_FOUND' USING ERRCODE='23503';
    END IF;

    SELECT * INTO v_destination
    FROM public.planets
    WHERE system_x=v_trip.system_x AND system_y=v_trip.system_y
      AND system_z=v_trip.system_z
      AND planet_number=v_trip.destination_planet;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'REFUELING_DESTINATION_NOT_FOUND' USING ERRCODE='23503';
    END IF;

    v_elapsed_units:=GREATEST(
      0,
      EXTRACT(EPOCH FROM (v_new_arrival_at-v_system.orbit_epoch))::double precision
        / v_trip.orbital_time_unit_seconds::double precision
    );
    v_arrival_phase:=v_destination.initial_phase::double precision
      + v_elapsed_units/power(v_destination.orbital_radius::double precision,1.5);
    v_arrival_phase:=v_arrival_phase-floor(v_arrival_phase);
    v_new_end_x:=v_destination.orbital_radius::double precision*cos(2*pi()*v_arrival_phase);
    v_new_end_y:=v_destination.orbital_radius::double precision*sin(2*pi()*v_arrival_phase);

    UPDATE public.ship_planetary_travels
    SET status='refueling',
        refueling_started_at=p_started_at,
        refueling_until=v_completes_at,
        fuel_paused_seconds=fuel_paused_seconds+60,
        arrives_at=v_new_arrival_at,
        fuel_accounted_until=v_completes_at,
        fuel_warning_at=p_started_at,
        refueling_progress=v_progress,
        refueling_position_x=v_position_x,
        refueling_position_y=v_position_y,
        route_end_x=v_new_end_x,
        route_end_y=v_new_end_y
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
