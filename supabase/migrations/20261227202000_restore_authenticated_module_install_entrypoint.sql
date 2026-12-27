-- The public wrapper is invoker-security and delegates to this private entrypoint.
-- Keep authenticated access while the function itself remains SECURITY DEFINER.
GRANT EXECUTE ON FUNCTION private.install_ship_module(uuid) TO authenticated;