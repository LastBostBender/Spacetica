
UPDATE public.planetary_demand_missions AS m
SET description = regexp_replace(
  m.description,
  '[0-9]+ unidades de ' || g.name,
  m.quantity::text || ' ' ||
    CASE g.quantity_unit
      WHEN 'kg' THEN 'kg'
      WHEN 'L' THEN 'L'
      WHEN 'unit' THEN CASE WHEN m.quantity = 1 THEN 'unidad' ELSE 'unidades' END
      WHEN 'package' THEN CASE WHEN m.quantity = 1 THEN 'paquete' ELSE 'paquetes' END
      ELSE 'unidades'
    END
    || ' de ' || g.name
)
FROM public.goods AS g
WHERE g.code = m.good_code
  AND m.status IN ('available', 'accepted')
  AND m.description ~ ('[0-9]+ unidades de ' || g.name);

NOTIFY pgrst, 'reload schema';
