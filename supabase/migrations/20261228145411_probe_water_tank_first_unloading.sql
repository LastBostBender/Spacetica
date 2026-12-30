CREATE OR REPLACE FUNCTION private.plan_probe_water_distribution(p_quantity numeric, p_tank_free_l numeric[], p_water_free_l numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$
DECLARE
  v_remaining numeric := GREATEST(0, COALESCE(p_quantity, 0));
  v_allocations jsonb := '[]'::jsonb;
  v_free numeric;
  v_tank_amount numeric;
  v_water_amount numeric := 0;
BEGIN
  IF p_quantity IS NULL OR p_quantity < 0 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  FOREACH v_free IN ARRAY COALESCE(p_tank_free_l, ARRAY[]::numeric[]) LOOP
    v_tank_amount := TRUNC(LEAST(v_remaining, GREATEST(0, COALESCE(v_free, 0))), 3);
    v_allocations := v_allocations || jsonb_build_array(v_tank_amount);
    v_remaining := GREATEST(0, v_remaining - v_tank_amount);
  END LOOP;

  v_water_amount := TRUNC(
    LEAST(v_remaining, GREATEST(0, COALESCE(p_water_free_l, 0))),
    3
  );
  v_remaining := GREATEST(0, v_remaining - v_water_amount);

  -- Sub-millilitre residues are operationally empty throughout liquid storage.
  IF v_remaining < 0.001 THEN
    v_remaining := 0;
  END IF;

  RETURN jsonb_build_object(
    'tank_allocations', v_allocations,
    'water_reservoir_l', v_water_amount,
    'quantity_routed_l',
      COALESCE((SELECT SUM(value::text::numeric) FROM jsonb_array_elements(v_allocations)), 0)
      + v_water_amount,
    'remaining_l', v_remaining
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.route_probe_water(p_ship_id uuid, p_quantity numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_ship public.ships%ROWTYPE;
  v_good public.goods%ROWTYPE;
  v_tank_ids uuid[] := ARRAY[]::uuid[];
  v_tank_free_l numeric[] := ARRAY[]::numeric[];
  v_plan jsonb;
  v_allocation record;
  v_water_free_l numeric := 0;
  v_water_reservoir_l numeric := 0;
  v_water_added numeric := 0;
  v_tank_litres numeric := 0;
  v_remaining_l numeric := 0;
BEGIN
  IF p_quantity IS NULL OR p_quantity < 0 THEN
    RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_ship
  FROM public.ships
  WHERE id = p_ship_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_good
  FROM public.goods
  WHERE code = 'water'
    AND functional_type = 'water'
    AND physical_state = 'liquid'
    AND quantity_unit = 'L'
    AND water_units_per_item > 0;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'WATER_GOOD_NOT_CONFIGURED' USING ERRCODE = '22023';
  END IF;

  -- Serialize tank selection with every other operation on this ship.
  PERFORM m.id
  FROM public.ship_modules m
  JOIN public.ship_module_catalog c ON c.module_code = m.module_code
  WHERE m.ship_id = v_ship.id
    AND c.family = 'liquid_tank'
    AND (
      NOT EXISTS (
        SELECT 1
        FROM private.ship_liquid_tank_contents contents
        WHERE contents.ship_module_id = m.id
          AND NOT private.liquid_quantity_is_residual(contents.quantity_l)
          AND contents.good_code <> v_good.code
      )
    )
    AND NOT EXISTS (
      SELECT 1
      FROM private.ship_fabrication_liquid_reservations reservations
      WHERE reservations.ship_module_id = m.id
        AND reservations.good_code <> v_good.code
    )
  ORDER BY m.installed_at, m.id
  FOR UPDATE OF m;

  SELECT
    COALESCE(array_agg(candidate.module_id ORDER BY candidate.installed_at, candidate.module_id), ARRAY[]::uuid[]),
    COALESCE(array_agg(candidate.free_l ORDER BY candidate.installed_at, candidate.module_id), ARRAY[]::numeric[])
  INTO v_tank_ids, v_tank_free_l
  FROM (
    SELECT
      m.id AS module_id,
      m.installed_at,
      GREATEST(
        0,
        c.liquid_capacity_l
          - CASE
              WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN 0
              ELSE COALESCE(contents.quantity_l, 0)
            END
          - COALESCE(reservations.reserved_quantity_l, 0)
      ) AS free_l
    FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code = m.module_code
    LEFT JOIN private.ship_liquid_tank_contents contents
      ON contents.ship_module_id = m.id
    LEFT JOIN LATERAL (
      SELECT SUM(r.reserved_quantity_l) AS reserved_quantity_l
      FROM private.ship_fabrication_liquid_reservations r
      WHERE r.ship_module_id = m.id
    ) reservations ON true
    WHERE m.ship_id = v_ship.id
      AND c.family = 'liquid_tank'
      AND (
        contents.good_code IS NULL
        OR private.liquid_quantity_is_residual(contents.quantity_l)
        OR contents.good_code = v_good.code
      )
      AND NOT EXISTS (
        SELECT 1
        FROM private.ship_fabrication_liquid_reservations other_reservation
        WHERE other_reservation.ship_module_id = m.id
          AND other_reservation.good_code <> v_good.code
      )
  ) candidate;

  IF EXISTS (
    SELECT 1
    FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code = m.module_code
    WHERE m.ship_id = v_ship.id
      AND c.family = 'water_tank'
  ) THEN
    v_water_free_l := GREATEST(0, v_ship.max_water - v_ship.water)
      / v_good.water_units_per_item;
  END IF;

  v_plan := private.plan_probe_water_distribution(
    p_quantity,
    v_tank_free_l,
    v_water_free_l
  );

  FOR v_allocation IN
    SELECT value::text::numeric AS amount_l, ordinality
    FROM jsonb_array_elements(v_plan->'tank_allocations') WITH ORDINALITY
  LOOP
    IF v_allocation.amount_l <= 0 THEN
      CONTINUE;
    END IF;

    INSERT INTO private.ship_liquid_tank_contents(
      ship_module_id,
      good_code,
      quantity_l,
      updated_at
    )
    VALUES (
      v_tank_ids[v_allocation.ordinality::integer],
      v_good.code,
      v_allocation.amount_l,
      clock_timestamp()
    )
    ON CONFLICT (ship_module_id) DO UPDATE
    SET
      good_code = EXCLUDED.good_code,
      quantity_l = CASE
        WHEN private.liquid_quantity_is_residual(private.ship_liquid_tank_contents.quantity_l)
          THEN EXCLUDED.quantity_l
        ELSE private.ship_liquid_tank_contents.quantity_l + EXCLUDED.quantity_l
      END,
      updated_at = clock_timestamp();

    v_tank_litres := v_tank_litres + v_allocation.amount_l;
  END LOOP;

  v_water_reservoir_l := COALESCE((v_plan->>'water_reservoir_l')::numeric, 0);
  IF v_water_reservoir_l > 0 THEN
    v_water_added := v_water_reservoir_l * v_good.water_units_per_item;
    UPDATE public.ships
    SET water = LEAST(max_water, water + v_water_added)
    WHERE id = v_ship.id;
  END IF;

  v_remaining_l := COALESCE((v_plan->>'remaining_l')::numeric, 0);

  RETURN jsonb_build_object(
    'good_code', v_good.code,
    'quantity_routed_l', v_tank_litres + v_water_reservoir_l,
    'reserve_tanks_l', v_tank_litres,
    'water_reservoir_l', v_water_reservoir_l,
    'water_added', v_water_added,
    'remaining_l', v_remaining_l
  );
END;
$function$


CREATE OR REPLACE FUNCTION private.unload_probe(p_probe_instance_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  uid uuid := auth.uid();
  s public.ships%ROWTYPE;
  probe private.ship_probe_instances%ROWTYPE;
  contents record;
  available_quantity numeric;
  transfer_quantity numeric;
  remaining_quantity numeric;
  route_result jsonb;
  transferred jsonb := '[]'::jsonb;
  normalized_residuals jsonb := '[]'::jsonb;
  remaining_contents jsonb := '[]'::jsonb;
  total_transferred numeric := 0;
  total_volume_transferred_m3 numeric := 0;
  free_probe_capacity_m3 numeric := 0;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'AUTHENTICATION_REQUIRED' USING ERRCODE = '28000';
  END IF;

  SELECT * INTO s
  FROM public.ships
  WHERE player_id = uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'SHIP_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO probe
  FROM private.ship_probe_instances
  WHERE id = p_probe_instance_id
    AND ship_id = s.id
    AND status IN ('integrated', 'stored')
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'PROBE_MUST_BE_RECOVERED_BEFORE_UNLOADING'
      USING ERRCODE = '23514';
  END IF;

  FOR contents IN
    SELECT
      c.good_code,
      c.quantity,
      g.name,
      g.quantity_unit,
      g.physical_state,
      g.functional_type,
      g.cargo_volume_m3
    FROM private.ship_probe_contents c
    JOIN public.goods g ON g.code = c.good_code
    WHERE c.probe_instance_id = probe.id
    ORDER BY g.name
    FOR UPDATE OF c
  LOOP
    -- Values below 1 ml are an operationally empty liquid residue.
    IF contents.physical_state = 'liquid'
       AND contents.quantity_unit = 'L'
       AND private.liquid_quantity_is_residual(contents.quantity) THEN
      DELETE FROM private.ship_probe_contents
      WHERE probe_instance_id = probe.id
        AND good_code = contents.good_code;

      normalized_residuals := normalized_residuals || jsonb_build_array(
        jsonb_build_object(
          'good_code', contents.good_code,
          'good_name', contents.name,
          'quantity', contents.quantity,
          'quantity_unit', contents.quantity_unit
        )
      );
      CONTINUE;
    END IF;

    IF contents.physical_state = 'liquid' AND contents.quantity_unit = 'L' THEN
      IF contents.functional_type = 'water' AND contents.good_code = 'water' THEN
        route_result := private.route_probe_water(s.id, contents.quantity);
        transfer_quantity := COALESCE((route_result->>'quantity_routed_l')::numeric, 0);
      ELSE
        available_quantity := private.ship_good_purchase_capacity(s.id, contents.good_code);
        transfer_quantity := TRUNC(LEAST(contents.quantity, available_quantity), 3);

        IF transfer_quantity > 0 THEN
          route_result := private.route_purchased_liquid(
            s.id,
            contents.good_code,
            transfer_quantity
          );

          transfer_quantity :=
            COALESCE((route_result->>'engine_l')::numeric, 0)
            + COALESCE((route_result->>'water_reservoir_l')::numeric, 0)
            + COALESCE((route_result->>'reserve_tanks_l')::numeric, 0);
        END IF;
      END IF;
    ELSE
      available_quantity := private.ship_good_purchase_capacity(s.id, contents.good_code);
      transfer_quantity := LEAST(contents.quantity, available_quantity);

      IF transfer_quantity > 0 THEN
        INSERT INTO public.ship_inventory(ship_id, good_code, quantity, updated_at)
        VALUES(s.id, contents.good_code, transfer_quantity, clock_timestamp())
        ON CONFLICT(ship_id, good_code)
        DO UPDATE SET
          quantity = public.ship_inventory.quantity + EXCLUDED.quantity,
          updated_at = clock_timestamp();
      END IF;
    END IF;

    IF transfer_quantity IS NULL OR transfer_quantity <= 0 THEN
      CONTINUE;
    END IF;

    remaining_quantity := GREATEST(0, contents.quantity - transfer_quantity);

    IF (
      contents.physical_state = 'liquid'
      AND contents.quantity_unit = 'L'
      AND private.liquid_quantity_is_residual(remaining_quantity)
    ) OR (
      (contents.physical_state <> 'liquid' OR contents.quantity_unit <> 'L')
      AND remaining_quantity <= 0.000001
    ) THEN
      IF remaining_quantity > 0 THEN
        normalized_residuals := normalized_residuals || jsonb_build_array(
          jsonb_build_object(
            'good_code', contents.good_code,
            'good_name', contents.name,
            'quantity', remaining_quantity,
            'quantity_unit', contents.quantity_unit
          )
        );
      END IF;

      DELETE FROM private.ship_probe_contents
      WHERE probe_instance_id = probe.id
        AND good_code = contents.good_code;
      remaining_quantity := 0;
    ELSE
      UPDATE private.ship_probe_contents
      SET quantity = remaining_quantity,
          updated_at = clock_timestamp()
      WHERE probe_instance_id = probe.id
        AND good_code = contents.good_code;
    END IF;

    transferred := transferred || jsonb_build_array(
      jsonb_build_object(
        'good_code', contents.good_code,
        'good_name', contents.name,
        'quantity', transfer_quantity,
        'quantity_unit', contents.quantity_unit,
        'remaining_quantity', remaining_quantity
      )
    );
    total_transferred := total_transferred + transfer_quantity;
    total_volume_transferred_m3 := total_volume_transferred_m3
      + transfer_quantity * contents.cargo_volume_m3;
  END LOOP;

  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'good_code', c.good_code,
        'good_name', g.name,
        'quantity', c.quantity,
        'quantity_unit', g.quantity_unit
      )
      ORDER BY g.name
    ),
    '[]'::jsonb
  )
  INTO remaining_contents
  FROM private.ship_probe_contents c
  JOIN public.goods g ON g.code = c.good_code
  WHERE c.probe_instance_id = probe.id;

  free_probe_capacity_m3 := GREATEST(
    0,
    probe.capacity_m3 - private.probe_content_volume(probe.id)
  );

  RETURN jsonb_build_object(
    'probe_instance_id', probe.id,
    'transferred', transferred,
    'normalized_residuals', normalized_residuals,
    'remaining_contents', remaining_contents,
    'total_quantity_transferred', total_transferred,
    'total_volume_transferred_m3', total_volume_transferred_m3,
    'free_probe_capacity_m3', free_probe_capacity_m3,
    -- Retain the legacy key for existing clients.
    'remaining_probe_volume_m3', free_probe_capacity_m3
  );
END;
$function$


REVOKE ALL ON FUNCTION private.plan_probe_water_distribution(numeric, numeric[], numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.route_probe_water(uuid, numeric) FROM PUBLIC, anon, authenticated;

DO $verify_probe_water_distribution$
DECLARE
  v_plan jsonb;
BEGIN
  v_plan := private.plan_probe_water_distribution(100, ARRAY[25, 50]::numeric[], 100);
  IF v_plan->'tank_allocations' <> '[25, 50]'::jsonb
     OR (v_plan->>'water_reservoir_l')::numeric <> 25
     OR (v_plan->>'quantity_routed_l')::numeric <> 100
     OR (v_plan->>'remaining_l')::numeric <> 0 THEN
    RAISE EXCEPTION 'PROBE_WATER_TANKS_FIRST_DISTRIBUTION_FAILED';
  END IF;

  v_plan := private.plan_probe_water_distribution(100, ARRAY[]::numeric[], 40);
  IF v_plan->'tank_allocations' <> '[]'::jsonb
     OR (v_plan->>'water_reservoir_l')::numeric <> 40
     OR (v_plan->>'remaining_l')::numeric <> 60 THEN
    RAISE EXCEPTION 'PROBE_WATER_RESERVOIR_FALLBACK_FAILED';
  END IF;

  v_plan := private.plan_probe_water_distribution(100, ARRAY[30, 20]::numeric[], 10);
  IF v_plan->'tank_allocations' <> '[30, 20]'::jsonb
     OR (v_plan->>'water_reservoir_l')::numeric <> 10
     OR (v_plan->>'remaining_l')::numeric <> 40 THEN
    RAISE EXCEPTION 'PROBE_WATER_PARTIAL_DISTRIBUTION_FAILED';
  END IF;

  v_plan := private.plan_probe_water_distribution(25, ARRAY[0.0009, 0.0008]::numeric[], 0);
  IF (v_plan->>'quantity_routed_l')::numeric <> 0
     OR (v_plan->>'remaining_l')::numeric <> 25 THEN
    RAISE EXCEPTION 'PROBE_WATER_SUBMILLILITRE_CAPACITY_FAILED';
  END IF;
END;
$verify_probe_water_distribution$;

NOTIFY pgrst, 'reload schema';
