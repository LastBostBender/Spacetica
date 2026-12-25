-- Canonical fuel catalogue. This records agreed names, generation, profile,
-- physical state and research location without inventing prices, densities,
-- cargo volumes, recipe inputs or engine compatibility.
CREATE TABLE IF NOT EXISTS private.fuel_catalog (
  fuel_code text PRIMARY KEY,
  good_code text NOT NULL UNIQUE,
  display_name text NOT NULL,
  generation smallint NOT NULL CHECK (generation BETWEEN 1 AND 6),
  profile text NOT NULL CHECK (profile IN ('standard','refined','economic','efficient','booster')),
  physical_state text NOT NULL CHECK (physical_state IN ('liquid','solid')),
  unlock_class_code text NOT NULL DEFAULT 'science',
  unlock_rank smallint NOT NULL CHECK (unlock_rank BETWEEN 1 AND 6),
  unlock_node_index smallint NOT NULL CHECK (unlock_node_index > 0),
  consumption_factor numeric(8,6),
  catalog_state text NOT NULL CHECK (catalog_state IN ('existing_good','planned_good')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT fuel_catalog_consumption_factor_positive
    CHECK (consumption_factor IS NULL OR consumption_factor > 0)
);

COMMENT ON TABLE private.fuel_catalog IS
  'Canonical design catalogue for fuel goods. Values not yet defined by game design (price, density, cargo volume, recipe and engine compatibility) are intentionally stored elsewhere when specified.';
COMMENT ON COLUMN private.fuel_catalog.consumption_factor IS
  'Relative native fuel quantity consumed for the same engine work; 0.98 means 2% less than Petrolongo. NULL means not yet specified.';
COMMENT ON COLUMN private.fuel_catalog.good_code IS
  'Existing or planned public.goods.code. Planned goods are not yet purchasable, storable or usable by engines.';

REVOKE ALL ON TABLE private.fuel_catalog FROM PUBLIC, anon, authenticated;

INSERT INTO private.fuel_catalog
  (fuel_code,good_code,display_name,generation,profile,physical_state,
   unlock_rank,unlock_node_index,consumption_factor,catalog_state)
VALUES
  ('petreoro','petreoro','Petrolongo',1,'standard','liquid',1,1,1.000000,'existing_good'),
  ('petrolongo_refined','petrolongo_refined','Petrolongo refinado',1,'refined','liquid',1,3,0.980000,'planned_good'),
  ('plasmatron','plasmatron','Plasmatrón',2,'economic','liquid',2,1,NULL,'planned_good'),
  ('hidronon','hidronon','Hidroñón',2,'efficient','solid',2,1,NULL,'planned_good'),
  ('nametano','nametano','Ñametano',2,'booster','liquid',2,1,NULL,'planned_good'),
  ('azufronico','azufronico','Azufrónico',3,'economic','liquid',3,1,NULL,'planned_good'),
  ('cuanturrio','cuanturrio','Cuanturrio',3,'efficient','solid',3,1,NULL,'planned_good'),
  ('negruterio','negruterio','Negruterio',3,'booster','liquid',3,1,NULL,'planned_good'),
  ('antracosmica','antracosmica','Antracósmica',4,'economic','liquid',4,1,NULL,'planned_good'),
  ('ionococo','ionococo','Ionococo',4,'efficient','solid',4,1,NULL,'planned_good'),
  ('neutripio','neutripio','Neutripio',4,'booster','liquid',4,1,NULL,'planned_good'),
  ('baritongo','baritongo','Baritongo',5,'economic','liquid',5,1,NULL,'planned_good'),
  ('crionio','crionio','Crionio',5,'efficient','solid',5,1,NULL,'planned_good'),
  ('fotonguete','fotonguete','Fotonguete',5,'booster','liquid',5,1,NULL,'planned_good'),
  ('quarkoleo','quarkoleo','Quarkóleo',6,'economic','liquid',6,1,NULL,'planned_good'),
  ('neutronix','neutronix','Neutrónix',6,'efficient','solid',6,1,NULL,'planned_good'),
  ('voltrano','voltrano','Voltrano',6,'booster','liquid',6,1,NULL,'planned_good'),
  ('magnetongo','magnetongo','Magnetongo',6,'economic','liquid',6,14,NULL,'planned_good'),
  ('criovortice','criovortice','Criovórtice',6,'efficient','solid',6,14,NULL,'planned_good'),
  ('namplasma','namplasma','Ñamplasma',6,'booster','liquid',6,14,NULL,'planned_good')
ON CONFLICT (fuel_code) DO UPDATE SET
  good_code=EXCLUDED.good_code,
  display_name=EXCLUDED.display_name,
  generation=EXCLUDED.generation,
  profile=EXCLUDED.profile,
  physical_state=EXCLUDED.physical_state,
  unlock_class_code=EXCLUDED.unlock_class_code,
  unlock_rank=EXCLUDED.unlock_rank,
  unlock_node_index=EXCLUDED.unlock_node_index,
  consumption_factor=EXCLUDED.consumption_factor,
  catalog_state=EXCLUDED.catalog_state,
  updated_at=clock_timestamp();

-- Preserve the existing Petreoro good identity and all references to its code.
UPDATE public.goods
SET name='Petrolongo'
WHERE code='petreoro'
  AND name IS DISTINCT FROM 'Petrolongo';

NOTIFY pgrst,'reload schema';
