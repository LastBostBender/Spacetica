import { supabase } from "./supabase";

export async function getUserEntryRoute(userId: string): Promise<"/dashboard" | "/create-ship"> {
  const { data, error } = await supabase
    .from("ships")
    .select("id")
    .eq("player_id", userId)
    .maybeSingle();

  if (error) throw error;
  return data ? "/dashboard" : "/create-ship";
}
