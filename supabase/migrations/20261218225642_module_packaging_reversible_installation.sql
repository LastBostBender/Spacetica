-- Adds packaged storage and reversible installation/removal of ship modules.
ALTER TABLE public.ship_module_catalog ADD COLUMN packaged_volume_m3 numeric(8,2);
UPDATE public.ship_module_catalog SET packaged_volume_m3=GREATEST(0.10,ROUND(physical_volume_m3*0.20,2));
ALTER TABLE public.ship_module_catalog ALTER COLUMN packaged_volume_m3 SET NOT NULL,
 ADD CONSTRAINT ship_module_catalog_packaged_volume_positive CHECK(packaged_volume_m3>0);
COMMENT ON COLUMN public.ship_module_catalog.packaged_volume_m3 IS
 'Cargo volume occupied by the module while packaged; separate from installed physical hull volume.';

CREATE TABLE public.ship_module_inventory(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 ship_id uuid NOT NULL REFERENCES public.ships(id) ON DELETE CASCADE,
 module_code text NOT NULL REFERENCES public.ship_module_catalog(module_code),
 packaged_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX ship_module_inventory_ship_id_idx ON public.ship_module_inventory(ship_id);
CREATE INDEX ship_module_inventory_module_code_idx ON public.ship_module_inventory(module_code);
ALTER TABLE public.ship_module_inventory ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Players can read their own packaged modules"
ON public.ship_module_inventory FOR SELECT TO authenticated
USING(EXISTS(SELECT 1 FROM public.ships s WHERE s.id=ship_module_inventory.ship_id AND s.player_id=(SELECT auth.uid())));
REVOKE ALL ON TABLE public.ship_module_inventory FROM PUBLIC,anon,authenticated;
GRANT SELECT ON TABLE public.ship_module_inventory TO authenticated;

-- See the committed function definitions in the Supabase project migration history for the
-- cargo accounting helper, market/workshop accounting, loadout payload and module lifecycle RPCs.
