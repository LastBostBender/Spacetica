REVOKE ALL PRIVILEGES ON TABLE public.goods, public.ship_inventory, public.market_transactions
  FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.goods, public.ship_inventory, public.market_transactions
  TO authenticated;

GRANT ALL PRIVILEGES ON TABLE public.goods, public.ship_inventory, public.market_transactions
  TO service_role;