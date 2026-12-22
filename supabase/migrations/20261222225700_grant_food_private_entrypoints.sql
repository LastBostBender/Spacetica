GRANT EXECUTE ON FUNCTION private.mount_ship_food(text,numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION private.unmount_ship_food() TO authenticated;
GRANT EXECUTE ON FUNCTION private.reload_ship_food() TO authenticated;
NOTIFY pgrst, 'reload schema';
