CREATE POLICY "Demand missions are managed through RPCs"
ON public.planetary_demand_missions
FOR ALL
TO anon, authenticated
USING (false)
WITH CHECK (false);
