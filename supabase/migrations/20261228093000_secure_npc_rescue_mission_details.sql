ALTER TABLE public.planetary_npc_rescue_details ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES ON TABLE public.planetary_npc_rescue_details
  FROM PUBLIC, anon, authenticated;

GRANT ALL PRIVILEGES ON TABLE public.planetary_npc_rescue_details
  TO service_role;
