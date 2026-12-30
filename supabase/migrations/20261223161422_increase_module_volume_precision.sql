ALTER TABLE public.ship_module_catalog
  ALTER COLUMN physical_volume_m3 TYPE numeric(10,4)
    USING physical_volume_m3::numeric(10,4),
  ALTER COLUMN packaged_volume_m3 TYPE numeric(10,4)
    USING packaged_volume_m3::numeric(10,4);

UPDATE public.ship_module_catalog
SET physical_volume_m3 = CASE module_code
  WHEN 'bathroom_basic' THEN 1.1806
  WHEN 'cabin_basic' THEN 7.0838
  WHEN 'cargo_bay_basic' THEN 5.9032
  WHEN 'cleaning_basic' THEN 1.1806
  WHEN 'engine_basic' THEN 9.4451
  WHEN 'fabrication_workshop_basic' THEN 4.7226
  WHEN 'liquid_tank_basic' THEN 0.4132
  WHEN 'mdas_basic' THEN 2.3613
  WHEN 'research_lab_basic' THEN 5.9032
  WHEN 'room_basic' THEN 3.5419
  WHEN 'vending_basic' THEN 2.3613
  WHEN 'water_tank_basic' THEN 2.3613
  ELSE physical_volume_m3
END
WHERE generation = 1
  AND module_code IN (
    'bathroom_basic','cabin_basic','cargo_bay_basic','cleaning_basic',
    'engine_basic','fabrication_workshop_basic','liquid_tank_basic',
    'mdas_basic','research_lab_basic','room_basic','vending_basic',
    'water_tank_basic'
  );

UPDATE public.ship_module_catalog
SET packaged_volume_m3 = physical_volume_m3 * 0.25
WHERE generation = 1
  AND module_code IN (
    'bathroom_basic','cabin_basic','cargo_bay_basic','cleaning_basic',
    'engine_basic','fabrication_workshop_basic','liquid_tank_basic',
    'mdas_basic','research_lab_basic','room_basic','vending_basic',
    'water_tank_basic'
  );
