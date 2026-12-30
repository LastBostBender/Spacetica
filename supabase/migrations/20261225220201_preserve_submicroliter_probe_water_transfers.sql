DO $fix_liquid_precision$
DECLARE
  v_definition text;
  v_scale_count integer;
  v_trunc_count integer;
BEGIN
  SELECT pg_get_functiondef(
    'private.route_purchased_liquid(uuid,text,numeric)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL THEN
    RAISE EXCEPTION 'ROUTE_PURCHASED_LIQUID_NOT_FOUND';
  END IF;

  v_scale_count := (
    length(v_definition) - length(replace(v_definition, 'numeric(18,6)', ''))
  ) / length('numeric(18,6)');

  v_trunc_count := (
    length(v_definition) - length(replace(v_definition, '), 6);', ''))
  ) / length('), 6);');

  IF v_scale_count <> 8 OR v_trunc_count <> 3 THEN
    RAISE EXCEPTION 'UNEXPECTED_LIQUID_ROUTER_SHAPE scales=% truncations=%',
      v_scale_count, v_trunc_count;
  END IF;

  v_definition := replace(v_definition, 'numeric(18,6)', 'numeric(18,8)');
  v_definition := replace(v_definition, '), 6);', '), 8);');

  EXECUTE v_definition;
END
$fix_liquid_precision$;

DO $verify_liquid_precision$
DECLARE
  v_definition text;
  v_remaining numeric;
  v_water_litres numeric;
BEGIN
  SELECT pg_get_functiondef(
    'private.route_purchased_liquid(uuid,text,numeric)'::regprocedure
  ) INTO v_definition;

  IF v_definition NOT LIKE '%v_remaining numeric(18,8)%'
     OR v_definition NOT LIKE '%v_water_litres numeric(18,8)%'
     OR v_definition NOT LIKE '%v_water_litres := TRUNC(LEAST(v_remaining,%'
     OR v_definition NOT LIKE '%), 8);%' THEN
    RAISE EXCEPTION 'LIQUID_ROUTER_PRECISION_VERIFICATION_FAILED';
  END IF;

  v_remaining := 14.6314179::numeric(18,8);
  v_water_litres := trunc(v_remaining, 8);
  IF v_remaining - v_water_litres > 0.0000005 THEN
    RAISE EXCEPTION 'FRACTIONAL_WATER_TRANSFER_STILL_LEAVES_UNROUTED_RESIDUE';
  END IF;
END
$verify_liquid_precision$;

NOTIFY pgrst, 'reload schema';
