CREATE OR REPLACE FUNCTION private.get_ship_water_consumption_multiplier(p_ship_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT
    COALESCE(
      (
        SELECT min((c.properties->>'water_consumption_factor')::numeric)
        FROM public.ship_modules AS m
        JOIN public.ship_module_catalog AS c ON c.module_code = m.module_code
        WHERE m.ship_id = p_ship_id
          AND c.family = 'water_tank'
          AND c.properties ? 'water_consumption_factor'
      ),
      0.75::numeric
    )
    * GREATEST(0, private.get_ship_food_consumption_multiplier(p_ship_id));
$function$;

REVOKE ALL ON FUNCTION private.get_ship_water_consumption_multiplier(uuid)
  FROM PUBLIC, anon, authenticated;

DO $water_efficiency_ratio$
DECLARE
  v_definition text;
  v_original text;
  v_replacement text;
  v_occurrences integer;
BEGIN
  v_definition := pg_get_functiondef(
    'private.prepare_ship_food_for_local_flight()'::regprocedure
  );
  v_original := 'v_water_departure_charge := LEAST(v_ship.water, 0.75 * v_water_multiplier);';
  v_replacement := 'v_water_departure_charge := LEAST(v_ship.water, v_water_multiplier);';

  IF position(v_original IN v_definition) = 0 THEN
    RAISE EXCEPTION 'WATER_DEPARTURE_RATIO_ANCHOR_NOT_FOUND';
  END IF;

  EXECUTE replace(v_definition, v_original, v_replacement);

  v_definition := pg_get_functiondef(
    'private.process_water_consumption_ticks(uuid)'::regprocedure
  );
  v_original := '* 1.5';
  v_replacement := '* 2';

  v_occurrences := (
    length(v_definition) - length(replace(v_definition, v_original, ''))
  ) / length(v_original);

  IF v_occurrences <> 2 THEN
    RAISE EXCEPTION 'WATER_TICK_RATIO_ANCHOR_COUNT_INVALID: %', v_occurrences;
  END IF;

  EXECUTE replace(v_definition, v_original, v_replacement);
END;
$water_efficiency_ratio$;