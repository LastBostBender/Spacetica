
CREATE TABLE private.ship_fabrication_liquid_reservations (
  job_id uuid NOT NULL REFERENCES private.ship_fabrication_jobs(id) ON DELETE CASCADE,
  ship_module_id uuid NOT NULL REFERENCES public.ship_modules(id) ON DELETE RESTRICT,
  good_code text NOT NULL REFERENCES public.goods(code) ON DELETE RESTRICT,
  reserved_quantity_l numeric(16,6) NOT NULL CHECK (reserved_quantity_l > 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (job_id,ship_module_id)
);
CREATE INDEX ship_fabrication_liquid_reservations_module_idx
  ON private.ship_fabrication_liquid_reservations(ship_module_id,good_code);
ALTER TABLE private.ship_fabrication_liquid_reservations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.ship_fabrication_liquid_reservations FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.reserve_ship_fabrication_liquid_output(
  p_job_id uuid,p_ship_id uuid,p_good_code text,p_quantity_l numeric
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_tank record; v_reserved numeric(16,6); v_existing numeric(16,6);
  v_free numeric(16,6); v_take numeric(16,6); v_remaining numeric(16,6):=p_quantity_l;
BEGIN
  IF p_quantity_l IS NULL OR p_quantity_l<=0 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_LIQUID_OUTPUT' USING ERRCODE='22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.goods g
    WHERE g.code=p_good_code AND g.physical_state='liquid' AND g.quantity_unit='L') THEN
    RAISE EXCEPTION 'FABRICATION_OUTPUT_IS_NOT_LIQUID' USING ERRCODE='22023';
  END IF;
  FOR v_tank IN
    SELECT m.id AS module_id,c.liquid_capacity_l,
      contents.good_code AS existing_good_code,COALESCE(contents.quantity_l,0) AS quantity_l
    FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code=m.module_code
    LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id=m.id
    WHERE m.ship_id=p_ship_id AND c.family='liquid_tank'
      AND (contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l)
        OR contents.good_code=p_good_code)
      AND NOT EXISTS (SELECT 1 FROM private.ship_fabrication_liquid_reservations other_reservation
        WHERE other_reservation.ship_module_id=m.id AND other_reservation.good_code<>p_good_code)
    ORDER BY m.installed_at,m.id FOR UPDATE OF m
  LOOP
    EXIT WHEN v_remaining<=0.000001;
    SELECT COALESCE(SUM(r.reserved_quantity_l),0) INTO v_reserved
    FROM private.ship_fabrication_liquid_reservations r WHERE r.ship_module_id=v_tank.module_id;
    v_existing:=CASE WHEN v_tank.existing_good_code IS NULL
      OR private.liquid_quantity_is_residual(v_tank.quantity_l) THEN 0 ELSE v_tank.quantity_l END;
    v_free:=GREATEST(0,v_tank.liquid_capacity_l-v_existing-v_reserved);
    v_take:=LEAST(v_remaining,v_free);
    IF v_take>0.000001 THEN
      INSERT INTO private.ship_fabrication_liquid_reservations(job_id,ship_module_id,good_code,reserved_quantity_l)
      VALUES(p_job_id,v_tank.module_id,p_good_code,v_take)
      ON CONFLICT(job_id,ship_module_id) DO UPDATE
      SET reserved_quantity_l=private.ship_fabrication_liquid_reservations.reserved_quantity_l+EXCLUDED.reserved_quantity_l;
      v_remaining:=v_remaining-v_take;
    END IF;
  END LOOP;
  IF v_remaining>0.000001 THEN
    RAISE EXCEPTION 'INSUFFICIENT_LIQUID_STORAGE_CAPACITY' USING ERRCODE='23514';
  END IF;
END;
$function$;
REVOKE ALL ON FUNCTION private.reserve_ship_fabrication_liquid_output(uuid,uuid,text,numeric)
  FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.ship_good_fabrication_capacity(p_ship_id uuid,p_good_code text)
RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_good public.goods%ROWTYPE; v_ship public.ships%ROWTYPE; v_capacity numeric(18,6);
BEGIN
  SELECT * INTO v_good FROM public.goods WHERE code=p_good_code;
  IF NOT FOUND THEN RETURN 0; END IF;
  SELECT * INTO v_ship FROM public.ships WHERE id=p_ship_id;
  IF NOT FOUND THEN RETURN 0; END IF;
  IF v_good.physical_state='liquid' AND v_good.quantity_unit='L' THEN
    SELECT COALESCE(SUM(GREATEST(0,c.liquid_capacity_l
      - CASE WHEN contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l)
        THEN 0 ELSE contents.quantity_l END
      - COALESCE(reservation_totals.reserved_quantity_l,0))),0)
    INTO v_capacity
    FROM public.ship_modules m
    JOIN public.ship_module_catalog c ON c.module_code=m.module_code
    LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id=m.id
    LEFT JOIN LATERAL (SELECT SUM(r.reserved_quantity_l) AS reserved_quantity_l
      FROM private.ship_fabrication_liquid_reservations r WHERE r.ship_module_id=m.id) reservation_totals ON true
    WHERE m.ship_id=p_ship_id AND c.family='liquid_tank'
      AND (contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l)
        OR contents.good_code=p_good_code)
      AND NOT EXISTS (SELECT 1 FROM private.ship_fabrication_liquid_reservations other_reservation
        WHERE other_reservation.ship_module_id=m.id AND other_reservation.good_code<>p_good_code);
    RETURN GREATEST(0,COALESCE(v_capacity,0));
  END IF;
  RETURN GREATEST(0,FLOOR((v_ship.cargo_capacity_m3-private.ship_used_cargo_volume(p_ship_id))
    / NULLIF(v_good.cargo_volume_m3,0)));
END;
$function$;
REVOKE ALL ON FUNCTION private.ship_good_fabrication_capacity(uuid,text) FROM PUBLIC,anon,authenticated;

DO $migration$
DECLARE v_definition text; v_replacement text;
BEGIN
  v_definition:=pg_get_functiondef('private.ship_good_purchase_capacity(uuid,text)'::regprocedure);
  v_replacement:=replace(v_definition,
$old$  SELECT COALESCE(SUM(c.liquid_capacity_l - CASE WHEN private.liquid_quantity_is_residual(contents.quantity_l) THEN 0 ELSE contents.quantity_l END), 0)
  INTO v_tank_capacity
  FROM public.ship_modules m
  JOIN public.ship_module_catalog c ON c.module_code = m.module_code
  LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id = m.id
  WHERE m.ship_id = v_ship.id AND c.family = 'liquid_tank'
    AND (contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) OR contents.good_code = v_good.code);$old$,
$new$  SELECT COALESCE(SUM(GREATEST(0,c.liquid_capacity_l
    - CASE WHEN contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) THEN 0 ELSE contents.quantity_l END
    - COALESCE(reservation_totals.reserved_quantity_l,0))),0)
  INTO v_tank_capacity
  FROM public.ship_modules m
  JOIN public.ship_module_catalog c ON c.module_code=m.module_code
  LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id=m.id
  LEFT JOIN LATERAL (SELECT SUM(r.reserved_quantity_l) AS reserved_quantity_l
    FROM private.ship_fabrication_liquid_reservations r WHERE r.ship_module_id=m.id) reservation_totals ON true
  WHERE m.ship_id=v_ship.id AND c.family='liquid_tank'
    AND (contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) OR contents.good_code=v_good.code)
    AND NOT EXISTS (SELECT 1 FROM private.ship_fabrication_liquid_reservations other_reservation
      WHERE other_reservation.ship_module_id=m.id AND other_reservation.good_code<>v_good.code);$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch ship_good_purchase_capacity'; END IF;
  EXECUTE v_replacement;

  v_definition:=pg_get_functiondef('private.route_purchased_liquid(uuid,text,numeric)'::regprocedure);
  v_replacement:=replace(v_definition,
$old$        AND (contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) OR contents.good_code = v_good.code)$old$,
$new$        AND (contents.good_code IS NULL OR private.liquid_quantity_is_residual(contents.quantity_l) OR contents.good_code = v_good.code)
        AND NOT EXISTS (SELECT 1 FROM private.ship_fabrication_liquid_reservations reservations
          WHERE reservations.ship_module_id=m.id AND reservations.good_code<>v_good.code)$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch route_purchased_liquid tank selection'; END IF;
  v_definition:=v_replacement;
  v_replacement:=replace(v_definition,
$old$v_free_tank := GREATEST(0, v_tank.capacity_l - CASE WHEN private.liquid_quantity_is_residual(v_tank.quantity_l) THEN 0 ELSE v_tank.quantity_l END);$old$,
$new$v_free_tank := GREATEST(0,v_tank.capacity_l
        - CASE WHEN private.liquid_quantity_is_residual(v_tank.quantity_l) THEN 0 ELSE v_tank.quantity_l END
        - COALESCE((SELECT SUM(reservations.reserved_quantity_l)
          FROM private.ship_fabrication_liquid_reservations reservations
          WHERE reservations.ship_module_id=v_tank.module_id),0));$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch route_purchased_liquid reserved capacity'; END IF;
  EXECUTE v_replacement;

  v_definition:=pg_get_functiondef('private.store_ship_liquid_tank(uuid,text,numeric)'::regprocedure);
  v_replacement:=replace(v_definition,
$old$  v_new_quantity := CASE WHEN FOUND AND NOT private.liquid_quantity_is_residual(v_existing.quantity_l) THEN v_existing.quantity_l ELSE 0 END + p_quantity;
  IF v_new_quantity > v_capacity THEN$old$,
$new$  IF EXISTS (SELECT 1 FROM private.ship_fabrication_liquid_reservations reservations
    WHERE reservations.ship_module_id=p_module_id AND reservations.good_code<>v_good.code) THEN
    RAISE EXCEPTION 'TANK_RESERVED_FOR_DIFFERENT_FABRICATION_OUTPUT' USING ERRCODE='23514';
  END IF;
  v_new_quantity := CASE WHEN FOUND AND NOT private.liquid_quantity_is_residual(v_existing.quantity_l) THEN v_existing.quantity_l ELSE 0 END + p_quantity;
  IF v_new_quantity + COALESCE((SELECT SUM(reservations.reserved_quantity_l)
    FROM private.ship_fabrication_liquid_reservations reservations
    WHERE reservations.ship_module_id=p_module_id),0) > v_capacity THEN$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch store_ship_liquid_tank reservation guard'; END IF;
  EXECUTE v_replacement;
END;
$migration$;

DO $migration$
DECLARE v_definition text; v_replacement text;
BEGIN
  v_definition:=pg_get_functiondef('private.fabricate_ship_good(text,integer)'::regprocedure);
  v_replacement:=replace(v_definition,
$old$  IF NOT FOUND
     OR v_output_good.physical_state = 'liquid'
     OR v_output_good.quantity_unit = 'L' THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_OUTPUT' USING ERRCODE = '22023';
  END IF;$old$,
$new$  IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_FABRICATION_OUTPUT' USING ERRCODE='22023'; END IF;
  IF (v_output_good.physical_state='liquid' AND v_output_good.quantity_unit<>'L')
     OR (v_output_good.physical_state<>'liquid' AND v_output_good.quantity_unit='L') THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_OUTPUT' USING ERRCODE='22023';
  END IF;$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch fabrication output validation'; END IF;
  v_definition:=v_replacement;
  v_replacement:=replace(v_definition,
$old$  v_free_cargo := v_ship.cargo_capacity_m3 - private.ship_used_cargo_volume(v_ship.id);

  IF v_free_cargo + 0.000000001 <
     v_recipe.output_quantity * p_quantity * v_output_good.cargo_volume_m3 THEN
    RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE = '23514';
  END IF;$old$,
$new$  IF v_output_good.physical_state='liquid' AND v_output_good.quantity_unit='L' THEN
    NULL;
  ELSE
    v_free_cargo:=v_ship.cargo_capacity_m3-private.ship_used_cargo_volume(v_ship.id);
    IF v_free_cargo+0.000000001 < v_recipe.output_quantity*p_quantity*v_output_good.cargo_volume_m3 THEN
      RAISE EXCEPTION 'INSUFFICIENT_CARGO_CAPACITY' USING ERRCODE='23514';
    END IF;
  END IF;$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch fabrication cargo reservation'; END IF;
  v_definition:=v_replacement;
  v_replacement:=replace(v_definition,
$old$  RETURNING * INTO v_job;

  INSERT INTO private.ship_fabrication_job_participants ($old$,
$new$  RETURNING * INTO v_job;
  IF v_output_good.physical_state='liquid' AND v_output_good.quantity_unit='L' THEN
    PERFORM private.reserve_ship_fabrication_liquid_output(
      v_job.id,v_ship.id,v_output_good.code,v_recipe.output_quantity::numeric*p_quantity
    );
  END IF;
  INSERT INTO private.ship_fabrication_job_participants ($new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not add liquid output reservation'; END IF;
  EXECUTE v_replacement;

  v_definition:=pg_get_functiondef('private.ship_used_cargo_volume(uuid)'::regprocedure);
  v_replacement:=replace(v_definition,
$old$      WHERE jobs.ship_id=p_ship_id AND jobs.status='processing'$old$,
$new$      WHERE jobs.ship_id=p_ship_id AND jobs.status='processing'
        AND output_good.physical_state<>'liquid' AND output_good.quantity_unit<>'L'$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not exclude liquid jobs from cargo usage'; END IF;
  EXECUTE v_replacement;

  v_definition:=pg_get_functiondef('private.get_ship_fabrication()'::regprocedure);
  v_replacement:=replace(v_definition,
$old$FLOOR(v_free_cargo / (output_good.cargo_volume_m3 * r.output_quantity))::integer$old$,
$new$FLOOR(private.ship_good_fabrication_capacity(v_ship.id,output_good.code)/r.output_quantity)::integer$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch fabrication max batches'; END IF;
  EXECUTE v_replacement;
END;
$migration$;

CREATE OR REPLACE FUNCTION private.process_due_ship_fabrication_jobs(p_limit integer DEFAULT 100)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_job private.ship_fabrication_jobs%ROWTYPE; v_good public.goods%ROWTYPE; v_reservation record;
  v_event_id uuid; v_participant record; v_participant_count integer;
  v_remaining numeric(16,6); v_take numeric(16,6); v_existing numeric(16,6); v_processed integer:=0;
BEGIN
  IF p_limit IS NULL OR p_limit<1 OR p_limit>1000 THEN
    RAISE EXCEPTION 'INVALID_FABRICATION_PROCESS_LIMIT' USING ERRCODE='22023';
  END IF;
  FOR v_job IN
    SELECT jobs.* FROM private.ship_fabrication_jobs jobs
    WHERE jobs.status='processing' AND jobs.paused_remaining_seconds IS NULL AND jobs.next_unit_at<=clock_timestamp()
    ORDER BY jobs.next_unit_at,jobs.started_at LIMIT p_limit FOR UPDATE SKIP LOCKED
  LOOP
    SELECT * INTO v_good FROM public.goods WHERE code=v_job.output_good_code;
    IF NOT FOUND THEN RAISE EXCEPTION 'FABRICATION_OUTPUT_GOOD_NOT_FOUND' USING ERRCODE='P0002'; END IF;
    UPDATE private.ship_fabrication_jobs jobs
    SET produced_units=jobs.produced_units+1,
      next_unit_at=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN jobs.next_unit_at
        ELSE clock_timestamp()+make_interval(secs=>jobs.seconds_per_unit::double precision) END,
      status=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN 'completed' ELSE 'processing' END,
      completed_at=CASE WHEN jobs.produced_units+1>=jobs.total_units THEN clock_timestamp() ELSE NULL END
    WHERE jobs.id=v_job.id RETURNING jobs.* INTO v_job;

    IF v_good.physical_state='liquid' AND v_good.quantity_unit='L' THEN
      v_remaining:=v_job.output_quantity;
      FOR v_reservation IN
        SELECT r.ship_module_id,r.reserved_quantity_l,COALESCE(contents.quantity_l,0) AS quantity_l,
          contents.good_code AS existing_good_code
        FROM private.ship_fabrication_liquid_reservations r
        JOIN public.ship_modules m ON m.id=r.ship_module_id
        LEFT JOIN private.ship_liquid_tank_contents contents ON contents.ship_module_id=r.ship_module_id
        WHERE r.job_id=v_job.id AND r.good_code=v_good.code
        ORDER BY m.installed_at,m.id FOR UPDATE OF r,m
      LOOP
        EXIT WHEN v_remaining<=0.000001;
        v_take:=LEAST(v_remaining,v_reservation.reserved_quantity_l);
        v_existing:=CASE WHEN v_reservation.existing_good_code IS NULL
          OR private.liquid_quantity_is_residual(v_reservation.quantity_l) THEN 0 ELSE v_reservation.quantity_l END;
        INSERT INTO private.ship_liquid_tank_contents(ship_module_id,good_code,quantity_l)
        VALUES(v_reservation.ship_module_id,v_good.code,v_existing+v_take)
        ON CONFLICT(ship_module_id) DO UPDATE
        SET good_code=EXCLUDED.good_code,quantity_l=EXCLUDED.quantity_l,updated_at=clock_timestamp();
        IF v_reservation.reserved_quantity_l-v_take<=0.000001 THEN
          DELETE FROM private.ship_fabrication_liquid_reservations
          WHERE job_id=v_job.id AND ship_module_id=v_reservation.ship_module_id;
        ELSE
          UPDATE private.ship_fabrication_liquid_reservations
          SET reserved_quantity_l=reserved_quantity_l-v_take
          WHERE job_id=v_job.id AND ship_module_id=v_reservation.ship_module_id;
        END IF;
        v_remaining:=v_remaining-v_take;
      END LOOP;
      IF v_remaining>0.000001 THEN
        RAISE EXCEPTION 'FABRICATION_LIQUID_RESERVATION_MISSING' USING ERRCODE='23514';
      END IF;
    ELSE
      INSERT INTO public.ship_inventory(ship_id,good_code,quantity,updated_at)
      VALUES(v_job.ship_id,v_job.output_good_code,v_job.output_quantity,clock_timestamp())
      ON CONFLICT(ship_id,good_code) DO UPDATE
      SET quantity=public.ship_inventory.quantity+EXCLUDED.quantity,updated_at=clock_timestamp();
    END IF;

    v_event_id:=gen_random_uuid(); v_participant_count:=0;
    FOR v_participant IN
      SELECT participants.crew_member_id FROM private.ship_fabrication_job_participants participants
      WHERE participants.job_id=v_job.id ORDER BY participants.team_position
    LOOP
      PERFORM private.record_crew_fabrication(v_event_id,v_participant.crew_member_id,
        v_job.ship_id,v_job.output_good_code,v_job.output_quantity);
      v_participant_count:=v_participant_count+1;
    END LOOP;
    IF v_participant_count=0 THEN
      PERFORM private.record_crew_fabrication(v_event_id,v_job.crew_member_id,
        v_job.ship_id,v_job.output_good_code,v_job.output_quantity);
    END IF;
    v_processed:=v_processed+1;
  END LOOP;
  RETURN v_processed;
END;
$function$;

DO $migration$
DECLARE v_definition text; v_replacement text;
BEGIN
  v_definition:=pg_get_functiondef('private.get_ship_module_removal_availability()'::regprocedure);
  v_replacement:=replace(v_definition,
$old$    IF v_module.family = 'liquid_tank' AND EXISTS (
      SELECT 1
      FROM private.ship_liquid_tank_contents AS contents
      WHERE contents.ship_module_id = v_module.id
    ) THEN$old$,
$new$    IF v_module.family = 'liquid_tank' AND (
      EXISTS (SELECT 1 FROM private.ship_liquid_tank_contents contents WHERE contents.ship_module_id=v_module.id)
      OR EXISTS (SELECT 1 FROM private.ship_fabrication_liquid_reservations reservations WHERE reservations.ship_module_id=v_module.id)
    ) THEN$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch module removal availability'; END IF;
  EXECUTE v_replacement;
  v_definition:=pg_get_functiondef('private.remove_ship_module(uuid)'::regprocedure);
  v_replacement:=replace(v_definition,
$old$  IF c.family = 'liquid_tank' AND EXISTS (
    SELECT 1
    FROM private.ship_liquid_tank_contents AS contents
    WHERE contents.ship_module_id = installed.id
  ) THEN$old$,
$new$  IF c.family = 'liquid_tank' AND (
    EXISTS (SELECT 1 FROM private.ship_liquid_tank_contents contents WHERE contents.ship_module_id=installed.id)
    OR EXISTS (SELECT 1 FROM private.ship_fabrication_liquid_reservations reservations WHERE reservations.ship_module_id=installed.id)
  ) THEN$new$);
  IF v_replacement=v_definition THEN RAISE EXCEPTION 'Could not patch module removal guard'; END IF;
  EXECUTE v_replacement;
END;
$migration$;

UPDATE public.goods SET name='Petrolongo',reference_price_credits=40,category='fuel',functional_type='fuel',
  fuel_type='petreoro',physical_state='liquid',quantity_unit='L',bulk_density_kg_m3=NULL,cargo_volume_m3=0.001,
  generation=1,discovery_class='raw',market_buyable=false,sales_channel='workshop'
WHERE code='petreoro';

INSERT INTO public.goods (
  code,name,branch,cargo_volume_m3,reference_price_credits,functional_type,fuel_type,sales_channel,
  category,generation,physical_state,quantity_unit,bulk_density_kg_m3,discovery_class,market_buyable
)
VALUES
 ('petrolongo_refined','Petrolongo refinado','science',0.001,44,'fuel','petrolongo_refined','workshop','fuel',1,'liquid','L',NULL,'refined',false),
 ('plasmatron','Plasmatrón','science',0.001,72,'fuel','plasmatron','workshop','fuel',2,'liquid','L',NULL,'refined',false),
 ('hidronon','Hidroñón','science',0.001111111,72,'fuel','hidronon','workshop','fuel',2,'solid','kg',900,'refined',false),
 ('nametano','Ñametano','science',0.001,72,'fuel','nametano','workshop','fuel',2,'liquid','L',NULL,'refined',false),
 ('azufronico','Azufrónico','science',0.001,130,'fuel','azufronico','workshop','fuel',3,'liquid','L',NULL,'refined',false),
 ('cuanturrio','Cuanturrio','science',0.001666667,130,'fuel','cuanturrio','workshop','fuel',3,'solid','kg',600,'refined',false),
 ('negruterio','Negruterio','science',0.001,130,'fuel','negruterio','workshop','fuel',3,'liquid','L',NULL,'refined',false),
 ('antracosmica','Antracósmica','science',0.001,233,'fuel','antracosmica','workshop','fuel',4,'liquid','L',NULL,'refined',false),
 ('ionococo','Ionococo','science',0.0025,233,'fuel','ionococo','workshop','fuel',4,'solid','kg',400,'refined',false),
 ('neutripio','Neutripio','science',0.001,233,'fuel','neutripio','workshop','fuel',4,'liquid','L',NULL,'refined',false),
 ('baritongo','Baritongo','science',0.001,420,'fuel','baritongo','workshop','fuel',5,'liquid','L',NULL,'refined',false),
 ('crionio','Crionio','science',0.001666667,420,'fuel','crionio','workshop','fuel',5,'solid','kg',600,'refined',false),
 ('fotonguete','Fotonguete','science',0.001,420,'fuel','fotonguete','workshop','fuel',5,'liquid','L',NULL,'refined',false),
 ('quarkoleo','Quarkóleo','science',0.001,756,'fuel','quarkoleo','workshop','fuel',6,'liquid','L',NULL,'refined',false),
 ('neutronix','Neutrónix','science',0.001111111,756,'fuel','neutronix','workshop','fuel',6,'solid','kg',900,'refined',false),
 ('voltrano','Voltrano','science',0.001,756,'fuel','voltrano','workshop','fuel',6,'liquid','L',NULL,'refined',false),
 ('magnetongo','Magnetongo','science',0.001,756,'fuel','magnetongo','workshop','fuel',6,'liquid','L',NULL,'refined',false),
 ('criovortice','Criovórtice','science',0.001111111,756,'fuel','criovortice','workshop','fuel',6,'solid','kg',900,'refined',false),
 ('namplasma','Ñamplasma','science',0.001,756,'fuel','namplasma','workshop','fuel',6,'liquid','L',NULL,'refined',false)
ON CONFLICT(code) DO UPDATE SET
 name=EXCLUDED.name,branch=EXCLUDED.branch,cargo_volume_m3=EXCLUDED.cargo_volume_m3,
 reference_price_credits=EXCLUDED.reference_price_credits,functional_type=EXCLUDED.functional_type,
 fuel_type=EXCLUDED.fuel_type,sales_channel=EXCLUDED.sales_channel,category=EXCLUDED.category,
 generation=EXCLUDED.generation,physical_state=EXCLUDED.physical_state,quantity_unit=EXCLUDED.quantity_unit,
 bulk_density_kg_m3=EXCLUDED.bulk_density_kg_m3,discovery_class=EXCLUDED.discovery_class,
 market_buyable=EXCLUDED.market_buyable;

UPDATE private.fuel_catalog SET catalog_state='existing_good',updated_at=clock_timestamp()
WHERE good_code IN (SELECT code FROM public.goods WHERE category='fuel');
COMMENT ON TABLE private.ship_fabrication_liquid_reservations IS
 'Liquid output capacity reserved in individual ship tanks for active fabrication jobs; protects capacity from purchases, manual storage and module removal.';
COMMENT ON FUNCTION private.ship_good_fabrication_capacity(uuid,text) IS
 'Returns native fabrication output capacity: compatible free tank litres for liquids, cargo units for solids.';
NOTIFY pgrst,'reload schema';
