
DO $migration$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition:=pg_get_functiondef('private.begin_ship_refueling(text,uuid,timestamptz)'::regprocedure);

  v_old:='  v_progress numeric(12,10);'||E'\n'||
         '  v_position_x numeric(20,12);';
  v_new:='  v_progress numeric(12,10);'||E'\n'||
         '  v_segment_progress numeric(12,10);'||E'\n'||
         '  v_position_x numeric(20,12);';
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'REFUELING_PROGRESS_DECLARATION_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);

  v_old:=$old$
    v_position_x:=v_trip.route_start_x
      +(v_trip.route_end_x-v_trip.route_start_x)*v_progress;
    v_position_y:=v_trip.route_start_y
      +(v_trip.route_end_y-v_trip.route_start_y)*v_progress;
$old$;
  v_new:=$new$
    IF v_trip.refueling_progress IS NOT NULL
       AND v_trip.refueling_position_x IS NOT NULL
       AND v_trip.refueling_position_y IS NOT NULL
       AND v_progress>=v_trip.refueling_progress
       AND v_trip.refueling_progress<1 THEN
      v_segment_progress:=LEAST(
        1,
        GREATEST(
          0,
          (v_progress-v_trip.refueling_progress)/(1-v_trip.refueling_progress)
        )
      );
      v_position_x:=v_trip.refueling_position_x
        +v_segment_progress*(v_trip.route_end_x-v_trip.refueling_position_x);
      v_position_y:=v_trip.refueling_position_y
        +v_segment_progress*(v_trip.route_end_y-v_trip.refueling_position_y);
    ELSE
      v_position_x:=v_trip.route_start_x
        +(v_trip.route_end_x-v_trip.route_start_x)*v_progress;
      v_position_y:=v_trip.route_start_y
        +(v_trip.route_end_y-v_trip.route_start_y)*v_progress;
    END IF;
$new$;
  IF position(v_old IN v_definition)=0 THEN
    RAISE EXCEPTION 'REFUELING_POSITION_MARKER_NOT_FOUND';
  END IF;
  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END
$migration$;
