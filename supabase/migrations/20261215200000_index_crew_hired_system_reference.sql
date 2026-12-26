CREATE INDEX IF NOT EXISTS crew_members_hired_system_idx
  ON public.crew_members (hired_system_x, hired_system_y, hired_system_z);