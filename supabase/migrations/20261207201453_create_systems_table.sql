CREATE TABLE public.systems (
  x smallint NOT NULL CHECK (x BETWEEN -5 AND 5),
  y smallint NOT NULL CHECK (y BETWEEN -5 AND 5),
  z smallint NOT NULL CHECK (z BETWEEN -5 AND 5),
  name text NOT NULL,
  planet_count smallint NOT NULL CHECK (planet_count BETWEEN 7 AND 13),
  jump_port_planet smallint NOT NULL CHECK (jump_port_planet BETWEEN 3 AND 5),
  CONSTRAINT systems_pkey PRIMARY KEY (x, y, z)
);

ALTER TABLE public.systems ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES ON TABLE public.systems
  FROM anon, authenticated, PUBLIC;

GRANT SELECT, INSERT ON TABLE public.systems TO authenticated;

CREATE POLICY "Authenticated users can read systems"
  ON public.systems
  FOR SELECT
  TO authenticated
  USING (true);
