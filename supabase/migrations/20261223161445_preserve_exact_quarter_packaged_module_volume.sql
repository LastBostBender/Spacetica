ALTER TABLE public.ship_module_catalog
  ALTER COLUMN packaged_volume_m3 TYPE numeric(10,6)
    USING packaged_volume_m3::numeric(10,6);

UPDATE public.ship_module_catalog
SET packaged_volume_m3 = physical_volume_m3 * 0.25
WHERE generation = 1
  AND module_code IN (
    'bathroom_basic','cabin_basic','cargo_bay_basic','cleaning_basic',
    'engine_basic','fabrication_workshop_basic','liquid_tank_basic',
    'mdas_basic','research_lab_basic','room_basic','vending_basic',
    'water_tank_basic'
  );
