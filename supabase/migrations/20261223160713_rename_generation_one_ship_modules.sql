UPDATE public.ship_module_catalog
SET name = CASE module_code
  WHEN 'cabin_basic' THEN 'Capitanía'
  WHEN 'engine_basic' THEN 'Empujatrón'
  WHEN 'room_basic' THEN 'Camarote'
  WHEN 'bathroom_basic' THEN 'Aguantadero'
  WHEN 'cleaning_basic' THEN 'Desastrex'
  WHEN 'vending_basic' THEN 'Chuchetrón'
  WHEN 'cargo_bay_basic' THEN 'Carguero'
  WHEN 'water_tank_basic' THEN 'Aguódromo'
  WHEN 'mdas_basic' THEN 'Ojeador'
  WHEN 'research_lab_basic' THEN 'Cientifícil'
  WHEN 'fabrication_workshop_basic' THEN 'Chapuzatorio'
  WHEN 'liquid_tank_basic' THEN 'Liquimático'
  ELSE name
END
WHERE module_code IN (
  'cabin_basic',
  'engine_basic',
  'room_basic',
  'bathroom_basic',
  'cleaning_basic',
  'vending_basic',
  'cargo_bay_basic',
  'water_tank_basic',
  'mdas_basic',
  'research_lab_basic',
  'fabrication_workshop_basic',
  'liquid_tank_basic'
);
