
CREATE OR REPLACE FUNCTION private.get_ship_liquid_tanks(p_ship_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_payload jsonb;
BEGIN
  IF v_user_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.ships
    WHERE id = p_ship_id AND player_id = v_user_id
  ) THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',m.id,
        'module_code',c.module_code,
        'name',c.name,
        'capacity_l',c.liquid_capacity_l,
        'good_code',contents.good_code,
        'good_name',g.name,
        'functional_type',g.functional_type,
        'fuel_type',g.fuel_type,
        'quantity_l',COALESCE(contents.quantity_l,0),
        'free_l',c.liquid_capacity_l-COALESCE(contents.quantity_l,0)
      )
      ORDER BY m.installed_at,m.id
    ),
    '[]'::jsonb
  )
  INTO v_payload
  FROM public.ship_modules AS m
  JOIN public.ship_module_catalog AS c ON c.module_code=m.module_code
  LEFT JOIN private.ship_liquid_tank_contents AS contents
    ON contents.ship_module_id=m.id
  LEFT JOIN public.goods AS g ON g.code=contents.good_code
  WHERE m.ship_id=p_ship_id AND c.family='liquid_tank';

  RETURN v_payload;
END;
$function$;

REVOKE ALL ON FUNCTION private.get_ship_liquid_tanks(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.get_ship_liquid_tanks(uuid) TO authenticated;

DO $loadout_payload$
DECLARE
  v_definition text;
  v_start integer;
  v_end integer;
  v_start_marker text := E'  SELECT COALESCE(\n    jsonb_agg(\n      jsonb_build_object(\n        ''id'',m.id,';
  v_end_marker text := '  WHERE m.ship_id=v_ship.id AND c.family=''liquid_tank'';';
BEGIN
  v_definition := pg_get_functiondef('public.get_ship_loadout()'::regprocedure);
  v_start := position(v_start_marker IN v_definition);
  v_end := position(v_end_marker IN v_definition);

  IF v_start = 0 OR v_end = 0 OR v_end <= v_start THEN
    RAISE EXCEPTION 'LIQUID_TANK_LOADOUT_QUERY_NOT_FOUND';
  END IF;

  v_end := v_end + length(v_end_marker);
  v_definition :=
    substring(v_definition FROM 1 FOR v_start - 1)
    || '  SELECT private.get_ship_liquid_tanks(v_ship.id) INTO v_liquid_tanks;'
    || E'\n\n'
    || substring(v_definition FROM v_end + 1);

  EXECUTE v_definition;
END;
$loadout_payload$;

NOTIFY pgrst, 'reload schema';
