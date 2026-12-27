-- The rescue probe is a workshop-only item, not a general market listing.
UPDATE public.goods
SET sales_channel = 'workshop'
WHERE code = 'rescue_probe';