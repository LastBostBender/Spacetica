-- Reconcile all existing probe instances against the new 50-cycle lifetime.
-- Lifetime cycles already consumed are preserved; exhausted probes gain only the
-- difference between their previous completed cycles and the new 50-cycle limit.
update private.ship_probe_instances
set life_capacity_cycles = 50,
    remaining_life_cycles = greatest(0, 50 - cycles_completed),
    stop_reason = case
      when status = 'deployed'
       and deployment_cycles_planned is not null
       and deployment_cycles_completed >= deployment_cycles_planned
        then 'planned_cycles_complete'
      when status = 'deployed' and stop_reason = 'life_exhausted'
        then null
      else stop_reason
    end,
    updated_at = clock_timestamp()
where life_capacity_cycles < 50;
