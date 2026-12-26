
ALTER TABLE public.ship_planetary_travels
  ADD COLUMN IF NOT EXISTS refueling_reference_planet_number smallint;

ALTER TABLE public.ship_planetary_travels
  DROP CONSTRAINT IF EXISTS ship_planetary_travels_refueling_position_valid,
  ADD CONSTRAINT ship_planetary_travels_refueling_position_valid
  CHECK (
    (
      refueling_progress IS NULL
      AND refueling_position_x IS NULL
      AND refueling_position_y IS NULL
      AND refueling_reference_planet_number IS NULL
    )
    OR
    (
      refueling_progress BETWEEN 0 AND 1
      AND refueling_position_x IS NOT NULL
      AND refueling_position_y IS NOT NULL
      AND refueling_reference_planet_number IS NOT NULL
    )
  );

COMMENT ON COLUMN public.ship_planetary_travels.refueling_reference_planet_number IS
  'Orbital reference planet at the vessel inertial anchor; carried into later refueling stops and rescue-coordinate calculations.';

DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition:=pg_get_functiondef('private.begin_ship_refueling(text,uuid,timestamptz)'::regprocedure);

  v_old:='  v_segment_progress numeric(12,10);'||E'\n'||
         '  v_position_x numeric(20,12);';
  v_new:='  v_segment_progress numeric(12,10);'||E'\n'||
         '  v_reference_planet_number smallint;'||E'\n'||
         '  v_position_x numeric(20,12);';
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'REFUEL_REFERENCE_DECLARATION_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
      v_position_y:=v_trip.refueling_position_y
        +v_segment_progress*(v_trip.route_end_y-v_trip.refueling_position_y);
    ELSE
      v_position_x:=v_trip.route_start_x
        +(v_trip.route_end_x-v_trip.route_start_x)*v_progress;
      v_position_y:=v_trip.route_start_y
        +(v_trip.route_end_y-v_trip.route_start_y)*v_progress;
    END IF;
$old$;
  v_new:=$new$
      v_position_y:=v_trip.refueling_position_y
        +v_segment_progress*(v_trip.route_end_y-v_trip.refueling_position_y);

      SELECT c.reference_planet_number INTO v_reference_planet_number
      FROM private.get_planetary_rescue_coordinate(
        v_trip.system_x,v_trip.system_y,v_trip.system_z,
        COALESCE(v_trip.refueling_reference_planet_number,v_trip.origin_planet),
        v_trip.destination_planet,
        v_trip.refueling_position_x,v_trip.refueling_position_y,
        v_trip.route_end_x,v_trip.route_end_y,
        v_segment_progress,p_started_at,v_trip.orbital_time_unit_seconds
      ) AS c;
    ELSE
      v_position_x:=v_trip.route_start_x
        +(v_trip.route_end_x-v_trip.route_start_x)*v_progress;
      v_position_y:=v_trip.route_start_y
        +(v_trip.route_end_y-v_trip.route_start_y)*v_progress;

      SELECT c.reference_planet_number INTO v_reference_planet_number
      FROM private.get_planetary_rescue_coordinate(
        v_trip.system_x,v_trip.system_y,v_trip.system_z,
        v_trip.origin_planet,v_trip.destination_planet,
        v_trip.route_start_x,v_trip.route_start_y,
        v_trip.route_end_x,v_trip.route_end_y,
        v_progress,p_started_at,v_trip.orbital_time_unit_seconds
      ) AS c;
    END IF;
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'REFUEL_REFERENCE_CALCULATION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:='        refueling_position_y=v_position_y,'||E'\n'||
         '        route_end_x=v_new_end_x,';
  v_new:='        refueling_position_y=v_position_y,'||E'\n'||
         '        refueling_reference_planet_number=v_reference_planet_number,'||E'\n'||
         '        route_end_x=v_new_end_x,';
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'REFUEL_REFERENCE_UPDATE_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;

  v_definition:=pg_get_functiondef('private.process_planetary_travel_ticks(uuid)'::regprocedure);

  v_old:='  stopped_x numeric;'||E'\n'||
         '  stopped_y numeric;'||E'\n'||
         '  rescue_reference_planet smallint;';
  v_new:='  stopped_x numeric;'||E'\n'||
         '  stopped_y numeric;'||E'\n'||
         '  rescue_progress numeric;'||E'\n'||
         '  rescue_start_x numeric;'||E'\n'||
         '  rescue_start_y numeric;'||E'\n'||
         '  rescue_origin_planet smallint;'||E'\n'||
         '  segment_progress numeric;'||E'\n'||
         '  rescue_reference_planet smallint;';
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'RESCUE_ANCHOR_DECLARATION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
      stopped_x := active_trip.route_start_x
        + progress * (active_trip.route_end_x - active_trip.route_start_x);
      stopped_y := active_trip.route_start_y
        + progress * (active_trip.route_end_y - active_trip.route_start_y);

      SELECT c.reference_planet_number, c.side, c.coordinate
      INTO rescue_reference_planet, rescue_side, rescue_coordinate
      FROM private.get_planetary_rescue_coordinate(
        active_trip.system_x,
        active_trip.system_y,
        active_trip.system_z,
        active_trip.origin_planet,
        active_trip.destination_planet,
        active_trip.route_start_x,
        active_trip.route_start_y,
        active_trip.route_end_x,
        active_trip.route_end_y,
        progress,
        stopped_at,
        active_trip.orbital_time_unit_seconds
      ) AS c;
$old$;
  v_new:=$new$
      IF active_trip.refueling_progress IS NOT NULL
         AND active_trip.refueling_position_x IS NOT NULL
         AND active_trip.refueling_position_y IS NOT NULL
         AND active_trip.refueling_reference_planet_number IS NOT NULL
         AND progress>=active_trip.refueling_progress
         AND active_trip.refueling_progress<1 THEN
        segment_progress:=LEAST(
          1,
          GREATEST(
            0,
            (progress-active_trip.refueling_progress)/(1-active_trip.refueling_progress)
          )
        );
        rescue_progress:=segment_progress;
        rescue_start_x:=active_trip.refueling_position_x;
        rescue_start_y:=active_trip.refueling_position_y;
        rescue_origin_planet:=active_trip.refueling_reference_planet_number;
        stopped_x:=rescue_start_x
          +rescue_progress*(active_trip.route_end_x-rescue_start_x);
        stopped_y:=rescue_start_y
          +rescue_progress*(active_trip.route_end_y-rescue_start_y);
      ELSE
        rescue_progress:=progress;
        rescue_start_x:=active_trip.route_start_x;
        rescue_start_y:=active_trip.route_start_y;
        rescue_origin_planet:=active_trip.origin_planet;
        stopped_x:=rescue_start_x
          +rescue_progress*(active_trip.route_end_x-rescue_start_x);
        stopped_y:=rescue_start_y
          +rescue_progress*(active_trip.route_end_y-rescue_start_y);
      END IF;

      SELECT c.reference_planet_number, c.side, c.coordinate
      INTO rescue_reference_planet, rescue_side, rescue_coordinate
      FROM private.get_planetary_rescue_coordinate(
        active_trip.system_x,
        active_trip.system_y,
        active_trip.system_z,
        rescue_origin_planet,
        active_trip.destination_planet,
        rescue_start_x,
        rescue_start_y,
        active_trip.route_end_x,
        active_trip.route_end_y,
        rescue_progress,
        stopped_at,
        active_trip.orbital_time_unit_seconds
      ) AS c;
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'RESCUE_ANCHORED_DEPLETION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END
$migration$;
