import { supabase } from "./supabase";

/**
 * Keeps the newly authenticated session and revokes every other session
 * associated with the same user.
 */
export async function ensureSingleActiveSession(): Promise<void> {
  const { error } = await supabase.auth.signOut({ scope: "others" });
  if (error) {
    throw new Error(
      "No se pudieron cerrar las sesiones anteriores. Comprueba la conexión e inténtalo de nuevo.",
    );
  }
}
