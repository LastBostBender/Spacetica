CREATE OR REPLACE FUNCTION private.prepare_ship_food_for_local_flight()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_crew_count smallint;
  v_food_multiplier numeric(8,6);
  v_water_multiplier numeric(8,6);
  v_food_departure_charge numeric(14,8);
  v_water_departure_charge numeric(14,8);
BEGIN
  SELECT s.*
  INTO v_ship
  FROM public.ships AS s
  WHERE s.id = NEW.ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  v_crew_count := GREATEST(1, private.get_active_ship_crew_count(v_ship.id));
  v_food_multiplier := GREATEST(
    0, private.get_ship_food_consumption_multiplier(v_ship.id)
  )::numeric(8,6);
  v_water_multiplier := GREATEST(
    0, private.get_ship_water_consumption_multiplier(v_ship.id)
  )::numeric(8,6);

  v_food_departure_charge := LEAST(GREATEST(0, v_ship.food), v_food_multiplier);
  v_water_departure_charge := LEAST(GREATEST(0, v_ship.water), v_water_multiplier);

  UPDATE public.ships
  SET food = GREATEST(0, food - v_food_departure_charge),
      water = GREATEST(0, water - v_water_departure_charge)
  WHERE id = v_ship.id;

  NEW.food_consumed := v_food_departure_charge;
  NEW.food_accounted_until := NEW.departed_at;
  NEW.food_crew_count := v_crew_count;
  NEW.food_consumption_multiplier := v_food_multiplier;
  NEW.water_consumed := v_water_departure_charge;
  NEW.water_accounted_until := NEW.departed_at;
  NEW.water_consumption_multiplier := v_water_multiplier;

  RETURN NEW;
END;
$function$;
